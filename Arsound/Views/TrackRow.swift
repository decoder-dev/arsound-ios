import ArsoundCore
import AVFoundation
import CoreMedia
import Foundation
import SwiftUI

/// Audio and menu are separate controls so a listener can inspect a song without playing it.
struct TrackRow: View {
    let track: Track
    let play: () -> Void
    let removeFromPlaylist: (() -> Void)?

    init(track: Track, play: @escaping () -> Void, removeFromPlaylist: (() -> Void)? = nil) {
        self.track = track
        self.play = play
        self.removeFromPlaylist = removeFromPlaylist
    }

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlaybackController
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var panel: Panel?
    @State private var confirmDelete = false

    private enum Panel: Int, Identifiable {
        case metadata, playlists
        var id: Int { rawValue }
    }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: play) {
                HStack(spacing: 12) {
                    if !textSize.isAccessibilitySize { PlayerArtwork(track: track, side: 42) }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(verbatim: track.title).font(.body.weight(.medium))
                            if track.isFavorite {
                                Image(systemName: "heart.fill").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        if !track.artist.isEmpty {
                            Text(verbatim: track.artist).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    if !textSize.isAccessibilitySize, let length = Self.length(track.duration) {
                        Text(verbatim: length).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: track.title))
            .accessibilityValue(Text(verbatim: [track.artist, track.isFavorite ? String(localized: "Favorite") : ""].filter { !$0.isEmpty }.joined(separator: ", ")))
            .accessibilityHint("Plays this track.")
            .accessibilityIdentifier("track.play.\(track.id.uuidString)")

            Menu {
                Button { player.playNext(trackID: track.id) } label: { Label("Play Next", systemImage: "text.insert") }
                Button { player.append(trackID: track.id) } label: { Label("Add to End of Queue", systemImage: "text.append") }
                Divider()
                Button { library.toggleFavorite(track.id) } label: {
                    if track.isFavorite { Label("Remove from Favorites", systemImage: "heart.slash") }
                    else { Label("Add to Favorites", systemImage: "heart") }
                }
                if !library.wave.excluded.contains(track.id) {
                    Button { player.startWave(seed: track.id) } label: {
                        Label("My Wave by This Track", systemImage: "waveform")
                    }
                    Button { Task { await player.markNotForMe(track.id) } } label: {
                        Label("Not for Me", systemImage: "hand.thumbsdown")
                    }
                } else {
                    Button {
                        Task {
                            do { try await library.setExcluded(track.id, excluded: false) }
                            catch { library.error = error.localizedDescription }
                        }
                    } label: { Label("Restore to My Wave", systemImage: "arrow.uturn.backward") }
                }
                Button { panel = .playlists } label: { Label("Add to Playlist", systemImage: "text.badge.plus") }
                Button { panel = .metadata } label: { Label("Edit Track Info", systemImage: "pencil") }
                Divider()
                if let removeFromPlaylist {
                    Button(role: .destructive, action: removeFromPlaylist) {
                        Label("Remove from Playlist", systemImage: "minus.circle")
                    }
                } else {
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete from Library", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("More actions for \(track.title)"))
            .accessibilityIdentifier("track.more.\(track.id.uuidString)")
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .leading) {
            Button { library.toggleFavorite(track.id) } label: {
                if track.isFavorite { Label("Remove from Favorites", systemImage: "heart.slash") }
                else { Label("Add to Favorites", systemImage: "heart") }
            }
            .tint(.pink)
        }
        .sheet(item: $panel) { panel in
            switch panel {
            case .metadata: TrackMetadataEditor(track: track)
            case .playlists: AddTrackToPlaylistView(track: track)
            }
        }
        .confirmationDialog("Delete “\(track.title)” from your library?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Track", role: .destructive) { Task { await library.deleteTrack(track.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes the imported copy from Crossound, your playlists, and your queue. The original file stays in Files.") }
    }

    private static func length(_ duration: Double) -> String? {
        guard duration.isFinite, duration > 0, duration < 31_536_000 else { return nil }
        let seconds = Int(duration.rounded(.down))
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Source properties only. A container extension or an audio route cannot identify the encoding.
struct LocalAudioQuality: Sendable {
    let codec: String
    let sampleRate: Double?
    let channels: UInt32?
    let pcmBitDepth: UInt32?
    let estimatedBitsPerSecond: Double?

    enum InspectionError: Error { case nonLocalURL, unavailable }

    static func inspect(_ url: URL) async throws -> Self {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else {
            throw InspectionError.nonLocalURL
        }
        try Task.checkCancellation()
        // Use the importer's own reference policy: a local container cannot point us at a server.
        let asset = LocalImporter.asset(for: url)
        guard !(try await asset.load(.hasProtectedContent)) else { throw InspectionError.unavailable }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw InspectionError.unavailable }
        let rate = try? await track.load(.estimatedDataRate)
        let descriptions = try await track.load(.formatDescriptions)
        try Task.checkCancellation()
        guard let description = descriptions.first else { throw InspectionError.unavailable }
        let subType = CMFormatDescriptionGetMediaSubType(description)
        let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
        let hz = stream?.mSampleRate
        let channels = stream?.mChannelsPerFrame
        let bits = stream?.mBitsPerChannel
        let fourCC = (0..<4).map { UInt8(truncatingIfNeeded: subType >> ((3 - $0) * 8)) }
        let code = String(decoding: fourCC, as: UTF8.self)
        let name: String
        switch code {
        case "lpcm": name = "PCM"
        case "alac": name = "ALAC"
        case "flac": name = "FLAC"
        case "aac ": name = "AAC"
        case "aach": name = "HE-AAC"
        case "aacp": name = "HE-AAC v2"
        case ".mp3": name = "MP3"
        case "opus": name = "Opus"
        case "ac-3": name = "AC-3"
        case "ec-3": name = "E-AC-3"
        default:
            // Some subtype identifiers aren't printable ASCII. Keep the actual value, not a guess.
            name = fourCC.allSatisfy { (0x20...0x7e).contains($0) } && !code.trimmingCharacters(in: .whitespaces).isEmpty
                ? code.trimmingCharacters(in: .whitespaces) : String(format: "0x%08X", subType)
        }
        return Self(
            codec: name,
            sampleRate: hz.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
            channels: channels.flatMap { $0 > 0 ? $0 : nil },
            pcmBitDepth: bits.flatMap { code == "lpcm" && $0 > 0 ? $0 : nil },
            estimatedBitsPerSecond: rate.flatMap { $0.isFinite && $0 > 0 ? Double($0) : nil }
        )
    }
}

private struct AudioFormatSection: View {
    let trackID: UUID
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.locale) private var locale
    @State private var state: LoadState = .loading

    private enum LoadState { case loading, available(LocalAudioQuality), unavailable }

    init(trackID: UUID) { self.trackID = trackID }

    var body: some View {
        Section {
            switch state {
            case .loading:
                ProgressView("Reading audio details…")
            case .unavailable:
                Text("Audio details are unavailable for this file.").foregroundStyle(.secondary)
            case .available(let quality):
                LabeledContent("Codec") { Text(verbatim: quality.codec) }
                if let hz = quality.sampleRate {
                    LabeledContent("Sample Rate") {
                        Text("\((hz / 1_000).formatted(.number.locale(locale).precision(.fractionLength(0...3)))) kHz")
                    }
                }
                if let channels = quality.channels {
                    LabeledContent("Channels") { Text(channels, format: .number) }
                }
                if let bits = quality.pcmBitDepth {
                    LabeledContent("Bit Depth (bits)") { Text(bits, format: .number) }
                }
                if let rate = quality.estimatedBitsPerSecond {
                    LabeledContent("Estimated Bitrate") {
                        Text("\((rate / 1_000).formatted(.number.locale(locale).precision(.fractionLength(0...1)))) kbit/s")
                    }
                }
            }
        } header: {
            Text("Audio Format")
        } footer: {
            if case .available = state {
                Text("These values describe the file’s first audio stream, not the signal reaching your headphones.")
            }
        }
        .task(id: trackID) {
            state = .loading
            do {
                guard let track = library.track(id: trackID) else { throw LocalAudioQuality.InspectionError.unavailable }
                let url = try await library.mediaURL(for: track)
                let quality = try await LocalAudioQuality.inspect(url)
                try Task.checkCancellation()
                state = .available(quality)
            } catch {
                guard !Task.isCancelled else { return }
                // A missing file must not block editing the library entry or reveal its private path.
                state = .unavailable
            }
        }
    }
}

private struct TrackMetadataEditor: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var album: String
    @State private var confirmDiscard = false
    @State private var isSaving = false
    @State private var saveError: String?
    private let trackID: UUID
    private let originalTitle: String
    private let originalArtist: String
    private let originalAlbum: String

    init(track: Track) {
        trackID = track.id
        originalTitle = track.title
        originalArtist = track.artist
        originalAlbum = track.album ?? ""
        _title = State(initialValue: track.title)
        _artist = State(initialValue: track.artist)
        _album = State(initialValue: track.album ?? "")
    }

    private var isDirty: Bool { title != originalTitle || artist != originalArtist || album != originalAlbum }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Title") { TextField("Title", text: $title).accessibilityIdentifier("track.title") }
                    LabeledContent("Artist") { TextField("Artist", text: $artist).accessibilityIdentifier("track.artist") }
                    LabeledContent("Album") { TextField("Album", text: $album).accessibilityIdentifier("track.album") }
                } header: { Text("Track Info") } footer: { Text("Changes affect the copy in your library, not the original file.") }
                AudioFormatSection(trackID: trackID)
            }
            .disabled(isSaving)
            .navigationTitle("Edit Track Info").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if isDirty { confirmDiscard = true } else { dismiss() } }.disabled(isSaving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let albumValue = album.trimmingCharacters(in: .whitespacesAndNewlines)
                        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let performer = artist.trimmingCharacters(in: .whitespacesAndNewlines)
                        isSaving = true
                        Task { @MainActor in
                            defer { isSaving = false }
                            do {
                                try await library.updateMetadata(trackID: trackID, title: name, artist: performer,
                                                                 album: albumValue.isEmpty ? nil : albumValue)
                                dismiss()
                            } catch { saveError = error.localizedDescription }
                        }
                    }
                    .disabled(isSaving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("track.save")
                }
            }
            .confirmationDialog("Discard Changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(isDirty || isSaving)
        .alert("Library Notice", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(verbatim: saveError ?? "") }
    }
}
