import ArsoundCore
import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Imports only a file explicitly selected with the system document picker. The actor keeps
/// file coordination, bounded copying and artwork decoding off the UI executor.
actor LocalImporter {
    static let defaultByteLimit = 512 * 1_024 * 1_024
    private static let supported: Set<String> = [
        "mp3", "m4a", "m4b", "mp4", "aac", "wav", "wave", "aif", "aiff", "aifc", "caf", "flac", "ogg", "opus"
    ]
    private let repository: LibraryRepository
    private let byteLimit: Int
    private let files = FileManager.default

    init(repository: LibraryRepository, byteLimit: Int = LocalImporter.defaultByteLimit) {
        self.repository = repository
        self.byteLimit = max(1, byteLimit)
    }

    /// The same local-only reference policy is used when inspecting and playing a file.
    nonisolated static func asset(for url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
    }

    enum ImportError: LocalizedError {
        case localFileOnly, unsupportedFormat, tooLarge(Int), invalidAudio, protectedAudio, copyFailed

        var errorDescription: String? {
            switch self {
            case .localFileOnly: return String(localized: "Choose an audio file in Files, not a link or folder.")
            case .unsupportedFormat: return String(localized: "This file is not a supported audio recording.")
            case .tooLarge(let bytes):
                let limit = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                return String(localized: "Choose an audio file smaller than \(limit).")
            case .invalidAudio: return String(localized: "This recording is empty, damaged, or cannot be played.")
            case .protectedAudio: return String(localized: "Protected audio cannot be imported.")
            case .copyFailed: return String(localized: "The file could not be copied from Files.")
            }
        }
    }

    /// Moves a validated copy into private storage, never the original. The caller must commit
    /// the returned track or discard its copies; unexpected copies are preserved after interruption.
    func importFile(_ source: URL) async throws -> Track {
        guard source.isFileURL, (source.host ?? "").isEmpty || source.host == "localhost" else {
            throw ImportError.localFileOnly
        }
        let ext = source.pathExtension.lowercased()
        guard Self.supported.contains(ext) else { throw ImportError.unsupportedFormat }
        try Task.checkCancellation()

        let id = UUID()
        let stem = "arsound-" + id.uuidString.lowercased()
        let mediaName = stem + "." + ext
        let staging = files.temporaryDirectory.appendingPathComponent(stem, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let local = staging.appendingPathComponent(mediaName)
        let size = try copySelectedFile(source, to: local, fileExtension: ext)
        try Task.checkCancellation()

        let asset = Self.asset(for: local)
        let duration: Double
        do {
            guard !(try await asset.load(.hasProtectedContent)) else { throw ImportError.protectedAudio }
            guard try await asset.load(.isPlayable) else { throw ImportError.invalidAudio }
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard !audioTracks.isEmpty else { throw ImportError.invalidAudio }
            duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0 else { throw ImportError.invalidAudio }
        } catch let error as ImportError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw ImportError.invalidAudio
        }

        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        let taggedTitle = await Self.text(.commonIdentifierTitle, in: metadata)
        let fallback = Self.displayText(source.deletingPathExtension().lastPathComponent)
        let title = taggedTitle ?? fallback ?? String(localized: "Untitled track")
        let artist = await Self.text(.commonIdentifierArtist, in: metadata) ?? ""
        let album = await Self.text(.commonIdentifierAlbumName, in: metadata)
        let coverName = stem + "-artwork.jpg"
        let stagedCover = staging.appendingPathComponent(coverName)
        // Do not materialize an arbitrarily large embedded metadata item just to display a cover.
        let hasCover: Bool
        if size <= 64 * 1_024 * 1_024 {
            hasCover = await Self.makeCover(from: metadata, at: stagedCover)
        } else {
            hasCover = false
        }
        let output = try await repository.mediaURL(for: mediaName)
        try Task.checkCancellation()
        // moveItem refuses to overwrite an existing destination, even in a UUID collision.
        try files.moveItem(at: local, to: output)
        var publishedCover: String?
        if hasCover, let cover = try? await repository.mediaURL(for: coverName) {
            do {
                try files.moveItem(at: stagedCover, to: cover)
                publishedCover = coverName
            } catch {
                // Optional art can fail independently of an otherwise valid recording.
            }
        }
        return Track(id: id, title: title, artist: artist, album: album,
                     duration: duration, fileName: mediaName, artworkFileName: publishedCover)
    }

    /// False from startAccessingSecurityScopedResource is normal for files already in our sandbox.
    /// Always attempt the coordinated read, and only release a scope that was acquired.
    private func copySelectedFile(_ source: URL, to destination: URL, fileExtension ext: String) throws -> Int {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<Int, Error> = .failure(ImportError.copyFailed)
        let limit = byteLimit
        coordinator.coordinate(readingItemAt: source, options: [.withoutChanges], error: &coordinationError) { url in
            result = Result { try Self.copyBytes(from: url, to: destination, ext: ext, limit: limit) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    private static func copyBytes(from source: URL, to destination: URL, ext: String, limit: Int) throws -> Int {
        let properties = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else { throw ImportError.localFileOnly }
        if let size = properties.fileSize, size > limit { throw ImportError.tooLarge(limit) }

        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var chunk = try input.read(upToCount: 128 * 1_024) ?? Data()
        guard matchesContainer(chunk, ext: ext) else { throw ImportError.invalidAudio }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ]) else { throw ImportError.copyFailed }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var count = 0
        while !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= limit - count else { throw ImportError.tooLarge(limit) }
            try output.write(contentsOf: chunk)
            count += chunk.count
            chunk = try input.read(upToCount: 128 * 1_024) ?? Data()
        }
        try output.synchronize()
        return count
    }

    /// Audio containers, not URLs or renamed streaming playlists. AVFoundation performs the
    /// actual parse/playability check; magic numbers alone are never treated as sufficient.
    private static func matchesContainer(_ data: Data, ext: String) -> Bool {
        let b = Array(data.prefix(16))
        func tag(_ s: String, at i: Int = 0) -> Bool {
            let bytes = Array(s.utf8)
            return b.count >= i + bytes.count && b[i..<(i + bytes.count)].elementsEqual(bytes)
        }
        switch ext {
        case "mp3": return tag("ID3") || (b.count >= 4 && b[0] == 0xff && b[1] & 0xe0 == 0xe0 && b[1] & 0x06 != 0)
        case "aac": return tag("ID3") || tag("ADIF") || (b.count >= 4 && b[0] == 0xff && b[1] & 0xf6 == 0xf0)
        case "m4a", "m4b", "mp4": return ["ftyp", "moov", "mdat", "free", "wide", "skip"].contains { tag($0, at: 4) }
        case "wav", "wave": return ["RIFF", "RIFX", "RF64", "BW64"].contains { tag($0) } && tag("WAVE", at: 8)
        case "aif", "aiff", "aifc": return tag("FORM") && (tag("AIFF", at: 8) || tag("AIFC", at: 8))
        case "caf": return tag("caff")
        case "flac": return tag("fLaC") || tag("ID3")
        case "ogg", "opus": return tag("OggS")
        default: return false
        }
    }

    private static func displayText(_ string: String) -> String? {
        let text = string.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(512))
    }

    private static func text(_ key: AVMetadataIdentifier, in metadata: [AVMetadataItem]) async -> String? {
        guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: key).first,
              let value = try? await item.load(.stringValue) else { return nil }
        return displayText(value)
    }

    /// Only small embedded JPEG/PNG sources qualify. ImageIO decodes a bounded thumbnail
    /// with the correct orientation and re-encodes it without copying EXIF or other metadata.
    private static func makeCover(from metadata: [AVMetadataItem], at url: URL) async -> Bool {
        guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork).first,
              let data = try? await item.load(.dataValue), !data.isEmpty, data.count <= 8 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let imageType = CGImageSourceGetType(source) as String?,
              [UTType.jpeg.identifier, UTType.png.identifier].contains(imageType),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? NSNumber, let h = props[kCGImagePropertyPixelHeight] as? NSNumber,
              (1...12_000).contains(w.intValue), (1...12_000).contains(h.intValue),
              w.doubleValue * h.doubleValue <= 40_000_000 else { return false }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 640
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.80] as CFDictionary)
        return CGImageDestinationFinalize(output)
    }

    /// Avoid unbounded reads even if a private thumbnail was damaged or replaced.
    func artworkData(named name: String) async throws -> Data? {
        let url = try await repository.mediaURL(for: name)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 1_048_576
        guard let data = try handle.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let imageType = CGImageSourceGetType(source) as String?, imageType == UTType.jpeg.identifier,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? NSNumber, let h = props[kCGImagePropertyPixelHeight] as? NSNumber,
              (1...640).contains(w.intValue), (1...640).contains(h.intValue) else { return nil }
        return data
    }

    /// Called only with names from the private library, never the source URL selected in Files.
    func discard(names: Set<String>) async throws {
        for name in names {
            let url = try await repository.mediaURL(for: name)
            do { try files.removeItem(at: url) }
            catch let e as NSError where e.domain == NSCocoaErrorDomain
                && (e.code == NSFileNoSuchFileError || e.code == NSFileReadNoSuchFileError) { continue }
        }
    }

    // Unidentified (e.g. crash-left) copies are deliberately preserved on launch.
    // Only the explicit operation's rollback or a confirmed deletion may discard media.
}
