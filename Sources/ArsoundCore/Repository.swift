import Foundation

/// Filesystem errors stay distinct from format errors; a failing read is never treated as a new library.
public enum LibraryRepositoryError: Error, Equatable, LocalizedError, Sendable {
    case invalidRoot
    case invalidMediaName
    case unexpectedFileType
    case unreadableSnapshot
    case unsupportedVersion(Int)
    case inconsistentSnapshot

    public var errorDescription: String? {
        switch self {
        case .invalidRoot: return NSLocalizedString("The library must be stored in a local directory.", comment: "Library storage error")
        case .invalidMediaName: return NSLocalizedString("The media filename is not a single, safe filename.", comment: "Library storage error")
        case .unexpectedFileType: return NSLocalizedString("The library contains an unexpected file or symbolic link. Nothing was replaced.", comment: "Library storage error")
        case .unreadableSnapshot: return NSLocalizedString("The saved library could not be read. The original file has been preserved.", comment: "Library storage error")
        case let .unsupportedVersion(version): return String.localizedStringWithFormat(NSLocalizedString("Library version %lld is not supported. The original file has been preserved.", comment: "Unsupported library schema"), Int64(version))
        case .inconsistentSnapshot: return NSLocalizedString("The library contains inconsistent metadata. Nothing was replaced.", comment: "Library storage error")
        }
    }
}

/// Serializes access to one Application Support library. No network or user-selected paths are persisted.
public actor LibraryRepository {
    public nonisolated let root: URL
    public nonisolated let mediaDirectory: URL
    private let stateFile: URL
    private let files = FileManager.default

    public init(root: URL) {
        // Keep the actual caller-supplied path, rather than silently resolving a symlink at root.
        self.root = root
        self.mediaDirectory = root.appendingPathComponent("Media", isDirectory: true)
        self.stateFile = root.appendingPathComponent("library.json", isDirectory: false)
    }

    public func ensureDirectories() throws {
        guard root.isFileURL, root.path.hasPrefix("/"), root.path != "/",
              root.host == nil || root.host == "" || root.host == "localhost" else {
            throw LibraryRepositoryError.invalidRoot
        }
        try ensureDirectory(root, createParents: true)
        try ensureDirectory(mediaDirectory, createParents: false)
    }

    /// Returns a path for a new file, or an existing regular file, but never a directory or link.
    public func mediaURL(for fileName: String) throws -> URL {
        try Self.validateName(fileName)
        try ensureDirectories()
        let destination = mediaDirectory.appendingPathComponent(fileName, isDirectory: false)
        switch try fileType(at: destination) {
        case nil, .some(.typeRegular): return destination
        default: throw LibraryRepositoryError.unexpectedFileType
        }
    }

    public func load() throws -> LibrarySnapshot {
        try ensureDirectories()
        return try readExisting() ?? LibrarySnapshot()
    }

    public func save(_ snapshot: LibrarySnapshot) throws {
        try ensureDirectories()
        try validate(snapshot)
        // Inspect even when save() precedes load(), or another process changed the file after load().
        // A corrupt or newer format must never be replaced with a well-formed but empty library.
        _ = try readExisting()
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: stateFile, options: .atomic)
    }

    private struct Header: Decodable { let schemaVersion: Int }

    private func readExisting() throws -> LibrarySnapshot? {
        switch try fileType(at: stateFile) {
        case nil: return nil
        case .some(.typeRegular): break
        default: throw LibraryRepositoryError.unexpectedFileType
        }
        let data = try Data(contentsOf: stateFile)
        let decoder = JSONDecoder()
        let library: LibrarySnapshot
        do { library = try decoder.decode(LibrarySnapshot.self, from: data) }
        catch {
            // Avoid parsing an ordinary library twice. Only inspect the envelope separately
            // when the body cannot decode, so newer layouts are still reported correctly.
            if let header = try? decoder.decode(Header.self, from: data),
               header.schemaVersion != LibrarySnapshot.currentSchemaVersion {
                throw LibraryRepositoryError.unsupportedVersion(header.schemaVersion)
            }
            throw LibraryRepositoryError.unreadableSnapshot
        }
        try validate(library)
        return library
    }

    private func validate(_ library: LibrarySnapshot) throws {
        guard library.schemaVersion == LibrarySnapshot.currentSchemaVersion else {
            throw LibraryRepositoryError.unsupportedVersion(library.schemaVersion)
        }
        guard library.position.isFinite, library.position >= 0,
              Set(library.tracks.map(\.id)).count == library.tracks.count,
              Set(library.playlists.map(\.id)).count == library.playlists.count,
              Set(library.bookmarks.map(\.id)).count == library.bookmarks.count,
              Set(library.queue.entries.map(\.id)).count == library.queue.entries.count else {
            throw LibraryRepositoryError.inconsistentSnapshot
        }
        if let references = library.yandexReferences {
            guard Set(references.map(\.id)).count == references.count,
                  Set(references.map { $0.url.absoluteString }).count == references.count,
                  references.allSatisfy(YandexPlaylistImport.isCanonicalReference) else {
                throw LibraryRepositoryError.inconsistentSnapshot
            }
        }
        if let mappings = library.yandexProviderMappings {
            let references = Dictionary((library.yandexReferences ?? []).map { ($0.id, $0) },
                                        uniquingKeysWith: { first, _ in first })
            guard Set(mappings.map(\.referenceID)).count == mappings.count,
                  mappings.allSatisfy({ mapping in
                      guard let reference = references[mapping.referenceID] else { return false }
                      return mapping.isValid(for: reference)
                  }) else { throw LibraryRepositoryError.inconsistentSnapshot }
        }
        for track in library.tracks {
            guard track.duration.isFinite, track.duration >= 0 else {
                throw LibraryRepositoryError.inconsistentSnapshot
            }
            try Self.validateName(track.fileName)
            if let artwork = track.artworkFileName { try Self.validateName(artwork) }
        }
    }

    private static func validateName(_ name: String) throws {
        func validComponent(_ component: String) -> Bool {
            !component.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && component != "." && component != ".."
                && !component.contains("/") && !component.contains("\\") && !component.contains(":")
                && component.rangeOfCharacter(from: .controlCharacters) == nil
        }
        guard name.utf8.count <= 255, validComponent(name),
              name.removingPercentEncoding.map(validComponent) != false else {
            throw LibraryRepositoryError.invalidMediaName
        }
    }

    private func ensureDirectory(_ directory: URL, createParents: Bool) throws {
        if try fileType(at: directory) == nil {
            try files.createDirectory(at: directory, withIntermediateDirectories: createParents)
        }
        guard try fileType(at: directory) == .typeDirectory else {
            throw LibraryRepositoryError.unexpectedFileType
        }
    }

    /// Unlike `fileExists`, lstat-backed attributes also identify a dangling symbolic link.
    private func fileType(at url: URL) throws -> FileAttributeType? {
        do {
            // lstat on a path ending in a slash follows a final directory symlink on POSIX.
            var path = url.path
            while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
            let attributes = try files.attributesOfItem(atPath: path)
            guard let type = attributes[.type] as? FileAttributeType else {
                throw LibraryRepositoryError.unexpectedFileType
            }
            return type
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain,
               (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                return nil
            }
            if error.domain == NSPOSIXErrorDomain, error.code == Int(POSIXError.Code.ENOENT.rawValue) {
                return nil
            }
            throw error
        }
    }
}
