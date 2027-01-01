import ArsoundCore
import Combine
import Foundation

/// One store per library. A view action schedules an ordered transaction, not a save of the
/// snapshot the view happened to see. Only successfully committed state is published.
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var snapshot = LibrarySnapshot()
    @Published private(set) var isLoading = false
    @Published private(set) var isImporting = false
    @Published private(set) var hasLoaded = false
    @Published var error: String?

    let repository: LibraryRepository
    private let importer: LocalImporter
    private var tail: Task<Void, Never>?
    private var initialLoadError: Error?

    init(repository: LibraryRepository) {
        self.repository = repository
        self.importer = LocalImporter(repository: repository)
    }

    var tracks: [Track] { snapshot.tracks }
    var playlists: [Playlist] { snapshot.playlists }
    var bookmarks: [SoundCloudBookmark] { snapshot.bookmarks }
    var yandexReferences: [YandexPlaylistReference] { snapshot.yandexReferences ?? [] }
    var yandexProviderMappings: [YandexProviderPlaylistMapping] { snapshot.yandexProviderMappings ?? [] }
    var wave: WaveState { snapshot.wave ?? WaveState() }

    func setExcluded(_ id: UUID, excluded: Bool) async throws {
        try await mutateAwait { state in
            guard state.tracks.contains(where: { $0.id == id }) else { return }
            var wave = state.wave ?? WaveState()
            if excluded { wave.excluded.insert(id) } else { wave.excluded.remove(id) }
            state.wave = wave
        }
    }

    func recordHeard(_ id: UUID, at date: Date = Date()) {
        mutate { state in
            guard state.tracks.contains(where: { $0.id == id }) else { return }
            var wave = state.wave ?? WaveState()
            wave.recordHeard(id, at: date)
            state.wave = wave
        }
    }

    func recordEarlySkip(_ id: UUID, at date: Date = Date()) {
        mutate { state in
            guard state.tracks.contains(where: { $0.id == id }) else { return }
            var wave = state.wave ?? WaveState()
            wave.recordEarlySkip(id, at: date)
            state.wave = wave
        }
    }

    func setImportedLikesLearning(_ enabled: Bool) async throws {
        try await mutateAwait { state in
            var wave = state.wave ?? WaveState()
            wave.includesImportedLikes = enabled
            state.wave = wave
        }
    }

    func setWaveLearning(_ enabled: Bool) async throws {
        try await mutateAwait { state in
            var wave = state.wave ?? WaveState()
            wave.learnsFromListening = enabled
            state.wave = wave
        }
    }

    func clearWaveHistory() async throws {
        try await mutateAwait { state in
            var wave = state.wave ?? WaveState()
            wave.records.removeAll()
            state.wave = wave
        }
    }

    func track(id: UUID) -> Track? { tracks.first { $0.id == id } }
    func mediaURL(for track: Track) async throws -> URL { try await repository.mediaURL(for: track.fileName) }
    func artworkURL(for track: Track) async throws -> URL? {
        guard let file = track.artworkFileName else { return nil }
        return try await repository.mediaURL(for: file)
    }
    func artworkData(for track: Track) async throws -> Data? {
        guard let file = track.artworkFileName else { return nil }
        return try await importer.artworkData(named: file)
    }

    /// This queue guards the *whole* read/transform/await-save/publish cycle. Merely putting
    /// save() on an actor isn't enough: two tasks on the main actor can reenter at an await.
    @discardableResult
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let predecessor = tail
        let work = Task { @MainActor in
            await predecessor?.value
            await operation()
        }
        tail = work
        return work
    }

    func flushPendingWrites() async { await tail?.value }

    func load() async {
        await enqueue {
            do {
                try await self.ensureLoaded(retry: true)
            } catch {
                self.error = error.localizedDescription
            }
        }.value
    }

    /// Called only from the ordered queue. A parse/permission/format error is not an empty
    /// library: edits remain blocked until an explicit load succeeds.
    private func ensureLoaded(retry: Bool = false) async throws {
        if hasLoaded { return }
        if let initialLoadError, !retry { throw initialLoadError }
        let previousError = initialLoadError?.localizedDescription
        isLoading = true
        defer { isLoading = false }
        do {
            let restored = try await repository.load()
            // Never purge unidentified copies when a catalog is missing or incomplete.
            // A file can be the listener's only remaining copy after an interrupted import.
            snapshot = restored
            hasLoaded = true
            initialLoadError = nil
            if previousError != nil, error == previousError { error = nil }
        } catch {
            initialLoadError = error
            throw error
        }
    }

    private typealias Change = @MainActor (inout LibrarySnapshot) throws -> Void

    /// Must be invoked inside enqueue. On failure neither the published snapshot nor media
    /// referenced by the previous commit is touched; the next transaction starts from it.
    private func commit(_ change: Change) async throws {
        try await ensureLoaded()
        var next = snapshot
        try change(&next)
        guard next != snapshot else { return }
        try await repository.save(next)
        snapshot = next
    }

    private func mutate(_ change: @escaping Change) {
        enqueue {
            do { try await self.commit(change) }
            catch { self.error = error.localizedDescription }
        }
    }

    /// Text editors keep their draft until the ordered durable write succeeds.
    private func mutateAwait(_ change: @escaping Change) async throws {
        var failure: Error?
        await enqueue {
            do { try await self.commit(change) }
            catch { failure = error }
        }.value
        if let failure { throw failure }
    }


    private static func mediaNames(in state: LibrarySnapshot) -> Set<String> {
        var names = Set(state.tracks.map(\.fileName))
        names.formUnion(state.tracks.compactMap(\.artworkFileName))
        return names
    }

    /// Files are prepared off the UI/write queue, then committed one at a time. One bad file
    /// does not undo the rest of the batch. Simultaneous editor/playback changes aren't lost.
    func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        guard !isImporting else {
            error = String(localized: "An import is already in progress. Try again when it finishes.")
            return
        }
        isImporting = true
        defer { isImporting = false }
        if !hasLoaded {
            await load()
            guard hasLoaded else { return }
        }

        var count = 0
        var failed = 0
        var details = [String]()
        var cancelled = false
        for url in urls {
            do {
                try Task.checkCancellation()
                let track = try await importer.importFile(url)
                var commitError: Error?
                await enqueue {
                    do { try await self.commit { $0.tracks.append(track) } }
                    catch { commitError = error }
                }.value
                if let commitError {
                    var names: Set<String> = [track.fileName]
                    if let art = track.artworkFileName { names.insert(art) }
                    try await importer.discard(names: names)
                    throw commitError
                }
                count += 1
            } catch is CancellationError {
                cancelled = true
                break
            } catch {
                failed += 1
                if details.count < 3 {
                    details.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
        if cancelled || failed > 0 {
            var summary = String(localized: "Imported: \(count) of \(urls.count).")
            if cancelled { summary += " " + String(localized: "Import stopped.") }
            if failed > 0 {
                summary += " " + String(localized: "Could not import: \(failed).")
                summary += "\n" + details.joined(separator: "\n")
            }
            error = summary
        }
    }

    func favoriteAll(_ ids: Set<UUID>) async throws {
        try await mutateAwait { state in
            for index in state.tracks.indices where ids.contains(state.tracks[index].id) {
                state.tracks[index].isFavorite = true
            }
        }
    }

    /// Show only bytes of known managed files. Missing entries aren't counted as zero-size
    /// valid media; callers can present the unavailable count separately.
    func managedStorageSize() async -> (bytes: Int64, unavailable: Int) {
        let names = Self.mediaNames(in: snapshot)
        var bytes: Int64 = 0, unavailable = 0
        for name in names {
            do {
                let url = try await repository.mediaURL(for: name)
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size >= 0 else {
                    unavailable += 1
                    continue
                }
                let (next, overflow) = bytes.addingReportingOverflow(Int64(size))
                bytes = overflow ? Int64.max : next
            } catch { unavailable += 1 }
        }
        return (bytes, unavailable)
    }

    func toggleFavorite(_ id: UUID) {
        mutate { state in
            guard let index = state.tracks.firstIndex(where: { $0.id == id }) else { return }
            state.tracks[index].isFavorite.toggle()
        }
    }

    /// Updates both metadata and lyrics when a caller owns the complete edit. Most views
    /// should use one of the narrower methods so a different open sheet keeps its changes.
    func updateTrack(_ track: Track) {
        mutate { state in
            guard let index = state.tracks.firstIndex(where: { $0.id == track.id }) else { return }
            try Self.applyMetadata(to: &state.tracks[index], title: track.title, artist: track.artist, album: track.album)
            state.tracks[index].lyrics = try Self.checkedLyrics(track.lyrics)
        }
    }

    /// Does not replace the favourite, lyrics, sandbox filenames, duration or added date.
    func updateMetadata(trackID: UUID, title: String, artist: String, album: String?) async throws {
        try await mutateAwait { state in
            guard let index = state.tracks.firstIndex(where: { $0.id == trackID }) else {
                throw EditError.trackUnavailable
            }
            try Self.applyMetadata(to: &state.tracks[index], title: title, artist: artist, album: album)
        }
    }

    /// The editor awaits the durable commit before discarding its user's draft.
    func updateLyrics(trackID: UUID, lyrics: String?) async throws {
        try await mutateAwait { state in
            guard let index = state.tracks.firstIndex(where: { $0.id == trackID }) else {
                throw EditError.trackUnavailable
            }
            state.tracks[index].lyrics = try Self.checkedLyrics(lyrics)
        }
    }

    private static func applyMetadata(to track: inout Track, title: String, artist: String, album: String?) throws {
        track.title = try name(title)
        track.artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = album?.trimmingCharacters(in: .whitespacesAndNewlines)
        track.album = cleanAlbum?.isEmpty == false ? cleanAlbum : nil
    }

    private static func checkedLyrics(_ lyrics: String?) throws -> String? {
        guard (lyrics?.utf8.count ?? 0) <= 1_048_576 else { throw EditError.lyricsTooLarge }
        return lyrics?.isEmpty == true ? nil : lyrics
    }

    /// Deletes catalog references first. Disk cleanup never precedes a successful commit;
    /// neither the original Files item nor a media filename still in use is removed.
    func deleteTrack(_ id: UUID) async {
        await enqueue {
            do {
                try await self.ensureLoaded()
                guard let track = self.track(id: id) else { return }
                try await self.commit { state in
                    state.tracks.removeAll { $0.id == id }
                    state.wave?.forget(id)
                    for i in state.playlists.indices { state.playlists[i].trackIDs.removeAll { $0 == id } }
                    let prior = state.queue.current?.id
                    state.queue.removeTracks([id])
                    if prior != state.queue.current?.id || state.queue.current == nil { state.position = 0 }
                }
                var names: Set<String> = [track.fileName]
                if let cover = track.artworkFileName { names.insert(cover) }
                do {
                    try await self.importer.discard(names: names.subtracting(Self.mediaNames(in: self.snapshot)))
                } catch {
                    self.error = String(localized: "Removed from the library, but a private file could not be deleted.")
                }
            } catch {
                self.error = error.localizedDescription
            }
        }.value
    }

    func createPlaylist(name: String, trackIDs: [UUID] = []) {
        mutate { state in
            let available = Set(state.tracks.map(\.id))
            var seen = Set<UUID>()
            let ids = trackIDs.filter { available.contains($0) && seen.insert($0).inserted }
            state.playlists.append(Playlist(name: try Self.name(name), trackIDs: ids))
        }
    }

    func renamePlaylist(id: UUID, name: String) {
        mutate { state in
            guard let i = state.playlists.firstIndex(where: { $0.id == id }) else { return }
            state.playlists[i].name = try Self.name(name)
        }
    }

    func saveNewPlaylist(name: String, trackIDs: [UUID] = []) async throws {
        try await mutateAwait { state in
            let available = Set(state.tracks.map(\.id))
            var seen = Set<UUID>()
            let ids = trackIDs.filter { available.contains($0) && seen.insert($0).inserted }
            state.playlists.append(Playlist(name: try Self.name(name), trackIDs: ids))
        }
    }

    /// Saving a URL or pasted metadata never registers local tracks or downloads any files.
    func saveYandexReference(_ reference: YandexPlaylistReference) async throws {
        try await mutateAwait { state in
            try Self.upsertYandexReference(reference, in: &state)
        }
    }

    /// Reuse reviewed bookmarks only for exact rows still present in the new source.
    /// The caller can be editing a freshly constructed reference to the same canonical URL.
    func yandexProviderMapping(for reference: YandexPlaylistReference) -> YandexProviderPlaylistMapping? {
        guard let saved = yandexReferences.first(where: { $0.url == reference.url }),
              let mapping = yandexProviderMappings.first(where: { $0.referenceID == saved.id }) else { return nil }
        return Self.carryForward(mapping, to: reference)
    }

    /// The user's confirmation atomically saves metadata and canonical provider page bookmarks.
    /// Never inserts into the owned audio library or downloads anything.
    func saveYandexProviderMatches(reference: YandexPlaylistReference,
                                  mapping: YandexProviderPlaylistMapping) async throws {
        try await mutateAwait { state in
            guard YandexPlaylistImport.isCanonicalReference(reference),
                  mapping.isValid(for: reference) else { throw YandexImportError.invalidReference }
            try Self.upsertYandexReference(reference, in: &state)
            guard let stored = state.yandexReferences?.first(where: { $0.url == reference.url }) else {
                throw YandexImportError.invalidReference
            }
            let committed = mapping.withReferenceID(stored.id)
            guard committed.isValid(for: stored) else { throw YandexImportError.invalidReference }
            var mappings = state.yandexProviderMappings ?? []
            mappings.removeAll { $0.referenceID == stored.id }
            mappings.append(committed)
            state.yandexProviderMappings = mappings
        }
    }

    private static func carryForward(_ mapping: YandexProviderPlaylistMapping,
                                     to reference: YandexPlaylistReference) -> YandexProviderPlaylistMapping? {
        let selections = Dictionary(mapping.selections.map { ($0.input, $0) },
                                    uniquingKeysWith: { first, _ in first })
        let kept = reference.tracks.compactMap { selections[$0] }
        guard !kept.isEmpty else { return nil }
        let next = YandexProviderPlaylistMapping(referenceID: reference.id, selections: kept)
        return next.isValid(for: reference) ? next : nil
    }

    /// Discard the saved reference only. Other playlists and the listener's audio stay intact.
    func removeYandexReference(id: UUID) async throws {
        try await mutateAwait { state in
            state.yandexReferences?.removeAll { $0.id == id }
            if state.yandexReferences?.isEmpty == true { state.yandexReferences = nil }
            state.yandexProviderMappings?.removeAll { $0.referenceID == id }
            if state.yandexProviderMappings?.isEmpty == true { state.yandexProviderMappings = nil }
        }
    }

    /// Invoke only on explicit confirmation. Match against the committed library at write time.
    /// Check the exact preview when supplied rather than silently accepting changed matches.
    func createLocalPlaylist(from reference: YandexPlaylistReference, expectedTrackIDs: [UUID]? = nil) async throws {
        try await mutateAwait { state in
            guard YandexPlaylistImport.isCanonicalReference(reference) else { throw YandexImportError.invalidReference }
            let ids = YandexPlaylistImport.match(reference.tracks, library: state.tracks).matchedTrackIDs
            if let expectedTrackIDs, ids != expectedTrackIDs { throw YandexImportError.libraryChanged }
            guard !ids.isEmpty else { throw YandexImportError.noMatches }
            try Self.upsertYandexReference(reference, in: &state)
            // Confirming the same import twice should not duplicate it. Never overwrite an
            // independently edited playlist that happens to have the same title.
            if !state.playlists.contains(where: { $0.name == reference.title && $0.trackIDs == ids }) {
                state.playlists.append(Playlist(name: reference.title, trackIDs: ids))
            }
        }
    }

    private static func upsertYandexReference(_ item: YandexPlaylistReference, in state: inout LibrarySnapshot) throws {
        guard YandexPlaylistImport.isCanonicalReference(item) else { throw YandexImportError.invalidReference }
        var references = state.yandexReferences ?? []
        if let old = references.first(where: { $0.id == item.id }), old.url != item.url {
            throw YandexImportError.invalidReference
        }
        if let i = references.firstIndex(where: { $0.url == item.url }) {
            // A second link-only share should not erase track names saved with an earlier paste.
            let tracks = item.tracks.isEmpty ? references[i].tracks : item.tracks
            references[i] = YandexPlaylistReference(id: references[i].id, title: item.title,
                                                     url: item.url, tracks: tracks)
        } else {
            references.append(item)
        }
        state.yandexReferences = references
        // Editing/reimporting a source must never retain obsolete mappings. A link-only
        // resave retains earlier metadata and therefore preserves already confirmed bookmarks.
        if let current = references.first(where: { $0.url == item.url }),
           let old = state.yandexProviderMappings?.first(where: { $0.referenceID == current.id }) {
            var mappings = state.yandexProviderMappings ?? []
            mappings.removeAll { $0.referenceID == current.id }
            if let next = carryForward(old, to: current) { mappings.append(next) }
            state.yandexProviderMappings = mappings.isEmpty ? nil : mappings
        }
    }

    func savePlaylistName(id: UUID, name: String) async throws {
        try await mutateAwait { state in
            guard let i = state.playlists.firstIndex(where: { $0.id == id }) else {
                throw EditError.playlistUnavailable
            }
            state.playlists[i].name = try Self.name(name)
        }
    }

    func deletePlaylist(id: UUID) { mutate { $0.playlists.removeAll { $0.id == id } } }

    func addTracks(_ ids: [UUID], to playlistID: UUID) {
        mutate { state in
            guard let i = state.playlists.firstIndex(where: { $0.id == playlistID }) else { return }
            let available = Set(state.tracks.map(\.id))
            var seen = Set(state.playlists[i].trackIDs)
            state.playlists[i].trackIDs.append(contentsOf: ids.filter { available.contains($0) && seen.insert($0).inserted })
        }
    }

    func removeTracks(from playlistID: UUID, at offsets: IndexSet) {
        // Resolve indices against what the user actually saw, not a later revision.
        guard let displayed = playlists.first(where: { $0.id == playlistID })?.trackIDs,
              offsets.allSatisfy({ displayed.indices.contains($0) }) else { return }
        let removed = Set(offsets.map { displayed[$0] })
        mutate { state in
            guard let i = state.playlists.firstIndex(where: { $0.id == playlistID }) else { return }
            state.playlists[i].trackIDs.removeAll { removed.contains($0) }
        }
    }

    func moveTracks(in playlistID: UUID, from offsets: IndexSet, to destination: Int) {
        guard let displayed = playlists.first(where: { $0.id == playlistID })?.trackIDs,
              !offsets.isEmpty, (0...displayed.count).contains(destination),
              offsets.allSatisfy({ displayed.indices.contains($0) }) else { return }
        let moved = offsets.map { displayed[$0] }
        let movedSet = Set(moved)
        let anchor = displayed.dropFirst(destination).first { !movedSet.contains($0) }
        mutate { state in
            guard let i = state.playlists.firstIndex(where: { $0.id == playlistID }) else { return }
            var entries = state.playlists[i].trackIDs
            let surviving = Set(entries)
            entries.removeAll { movedSet.contains($0) }
            let insertion = anchor.flatMap { entries.firstIndex(of: $0) } ?? entries.endIndex
            entries.insert(contentsOf: moved.filter { surviving.contains($0) }, at: insertion)
            state.playlists[i].trackIDs = entries
        }
    }

    func savePlayback(queue: PlaybackQueue, position: Double, isWaveQueue: Bool = false) {
        mutate { state in
            var sanitized = queue
            let knownIDs = Set(state.tracks.map(\.id))
            sanitized.removeTracks(Set(queue.entries.map(\.trackID)).subtracting(knownIDs))
            state.queue = sanitized
            state.isWaveQueue = isWaveQueue && sanitized.current != nil
            guard let id = sanitized.current?.trackID, sanitized.current?.id == queue.current?.id,
                  let duration = state.tracks.first(where: { $0.id == id })?.duration,
                  position.isFinite, position >= 0 else {
                state.position = 0
                return
            }
            state.position = duration > 0 ? min(position, duration) : position
        }
    }

    /// Apply changes relative to the displayed revision; a second fast edit cannot erase an
    /// earlier queued addition. Validation is repeated before a URL is ever opened.
    func updateBookmarks(_ revised: [SoundCloudBookmark]) {
        let displayed = bookmarks
        mutate { state in
            guard Set(revised.map(\.id)).count == revised.count else { throw EditError.invalidBookmark }
            for item in revised {
                guard SoundCloudBookmark.isValidURL(item.url) else { throw EditError.invalidBookmark }
            }
            let incomingIDs = Set(revised.map(\.id))
            let removed = Set(displayed.map(\.id)).subtracting(incomingIDs)
            let before = Dictionary(uniqueKeysWithValues: displayed.map { ($0.id, $0) })
            state.bookmarks.removeAll { removed.contains($0.id) }
            for item in revised where before[item.id] != item {
                if let i = state.bookmarks.firstIndex(where: { $0.id == item.id }) {
                    state.bookmarks[i] = item
                } else if before[item.id] == nil {
                    state.bookmarks.append(item)
                }
            }
        }
    }

    private static func name(_ string: String) throws -> String {
        let value = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw EditError.emptyName }
        return value
    }

    private enum EditError: LocalizedError {
        case emptyName, lyricsTooLarge, invalidBookmark, trackUnavailable, playlistUnavailable
        var errorDescription: String? {
            switch self {
            case .emptyName: return String(localized: "Enter a name before saving.")
            case .trackUnavailable: return String(localized: "This track is no longer in your library.")
            case .playlistUnavailable: return String(localized: "This playlist is no longer in your library.")
            case .lyricsTooLarge: return String(localized: "The lyrics are too long. Use less than 1 MB of text.")
            case .invalidBookmark: return String(localized: "Use a public HTTPS SoundCloud link.")
            }
        }
    }
}
