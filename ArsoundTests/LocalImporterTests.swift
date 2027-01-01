import ArsoundCore
import Foundation
import XCTest
@testable import Arsound

final class LocalImporterTests: XCTestCase {
    private struct Fixture {
        let directory: URL
        let library: URL
        let recording: URL

        init() throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            self.directory = directory
            library = directory.appendingPathComponent("Library", isDirectory: true)
            recording = directory.appendingPathComponent("A quiet afternoon.wav")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try Self.silence().write(to: recording)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }

        /// 250 ms, mono, signed 16-bit PCM. The samples are all zero, not a recording or melody.
        private static func silence() -> Data {
            var wav = Data()
            func tag(_ s: String) { wav.append(contentsOf: s.utf8) }
            func number<T: FixedWidthInteger>(_ x: T) {
                var value = x.littleEndian
                Swift.withUnsafeBytes(of: &value) { wav.append(contentsOf: $0) }
            }
            let byteCount: UInt32 = 4_000
            tag("RIFF"); number(36 + byteCount); tag("WAVE"); tag("fmt "); number(UInt32(16))
            number(UInt16(1)); number(UInt16(1)); number(UInt32(8_000)); number(UInt32(16_000))
            number(UInt16(2)); number(UInt16(16)); tag("data"); number(byteCount)
            wav.append(Data(repeating: 0, count: Int(byteCount)))
            return wav
        }
    }

    @MainActor
    func testPartialBatchSurvivesRelaunchAndNeverMovesTheSource() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let bad = fixture.directory.appendingPathComponent("Not audio.mp3")
        try Data("plain text".utf8).write(to: bad)
        let repo = LibraryRepository(root: fixture.library)
        let store = LibraryStore(repository: repo)
        await store.importFiles([bad, fixture.recording])
        XCTAssertTrue(store.hasLoaded)
        XCTAssertFalse(store.isImporting)
        XCTAssertNotNil(store.error)
        XCTAssertEqual(store.tracks.count, 1)
        let track = try XCTUnwrap(store.tracks.first)
        XCTAssertEqual(track.title, "A quiet afternoon")
        XCTAssertEqual(track.duration, 0.25, accuracy: 0.01)
        XCTAssertNil(track.artworkFileName)
        let media = try await store.mediaURL(for: track)
        XCTAssertNotEqual(media.path, fixture.recording.path)
        XCTAssertEqual(try Data(contentsOf: fixture.recording), try Data(contentsOf: media))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: repo.mediaDirectory.path), [track.fileName])

        let restored = LibraryStore(repository: LibraryRepository(root: fixture.library))
        await restored.load()
        XCTAssertEqual(restored.tracks, [track])
        await restored.deleteTrack(track.id)
        XCTAssertTrue(restored.tracks.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.recording.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.path))
    }

    @MainActor
    func testYandexSaveAndConfirmedMatchAreIndependentDurableActions() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let repo = LibraryRepository(root: fixture.library)
        let store = LibraryStore(repository: repo)
        let url = "https://music.yandex.ru/users/test-listener/playlists/1031"
        let bookmark = try YandexPlaylistImport.makeReference(title: "Test links", urlText: url)
        try await store.saveYandexReference(bookmark)
        XCTAssertTrue(store.tracks.isEmpty)
        XCTAssertTrue(store.playlists.isEmpty)
        XCTAssertEqual(store.yandexReferences, [bookmark])

        let source = try YandexPlaylistImport.makeReference(title: "Test links", urlText: url,
            trackText: "Маркер — Тихий тест\nOther Artist - Missing title")
        do {
            try await store.createLocalPlaylist(from: source)
            XCTFail("Unmatched text is not playable media.")
        } catch YandexImportError.noMatches {}
        XCTAssertEqual(store.yandexReferences, [bookmark])

        // Use an actual file imported through the local-file pipeline, not a catalog URL.
        await store.importFiles([fixture.recording])
        let local = try XCTUnwrap(store.tracks.first)
        try await store.updateMetadata(trackID: local.id, title: "Тихий тест", artist: "Маркер", album: nil)
        let files = try FileManager.default.contentsOfDirectory(atPath: repo.mediaDirectory.path)
        do {
            try await store.createLocalPlaylist(from: source, expectedTrackIDs: [])
            XCTFail("A changed preview must be confirmed again.")
        } catch YandexImportError.libraryChanged {}
        XCTAssertTrue(store.playlists.isEmpty)
        try await store.createLocalPlaylist(from: source, expectedTrackIDs: [local.id])
        try await store.createLocalPlaylist(from: source, expectedTrackIDs: [local.id])
        try await store.saveYandexReference(bookmark) // Re-saving a bare link must not erase text.
        XCTAssertEqual(store.playlists.count, 1)
        XCTAssertEqual(store.playlists.first?.trackIDs, [local.id])
        XCTAssertEqual(store.yandexReferences.count, 1)
        XCTAssertEqual(store.yandexReferences.first?.id, bookmark.id)
        XCTAssertEqual(store.yandexReferences.first?.tracks, source.tracks) // keeps the unmatched title
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: repo.mediaDirectory.path), files)

        let liked = try YandexPlaylistImport.makeReference(title: "Liked",
            urlText: "https://music.yandex.ru/playlists/lk.11111111-2222-4333-8444-555555555555",
            trackText: "Маркер — Тихий тест")
        try await store.saveYandexReference(liked)
        XCTAssertFalse(store.wave.includesImportedLikes)
        try await store.setImportedLikesLearning(true)
        XCTAssertTrue(store.wave.includesImportedLikes)
        XCTAssertEqual(store.wave.likedSeeds(from: store.yandexReferences), liked.tracks)
        XCTAssertFalse(try XCTUnwrap(store.tracks.first).isFavorite)
        try await store.removeYandexReference(id: liked.id)

        let restored = LibraryStore(repository: LibraryRepository(root: fixture.library))
        await restored.load()
        XCTAssertEqual(restored.snapshot, store.snapshot)
        XCTAssertTrue(restored.wave.includesImportedLikes)
        try await restored.removeYandexReference(id: bookmark.id)
        XCTAssertTrue(restored.yandexReferences.isEmpty)
        XCTAssertEqual(restored.playlists.first?.trackIDs, [local.id])
        XCTAssertEqual(restored.tracks.map(\.id), [local.id])
    }

    func testActualMetadataFileReaderBoundsAndPreservesSource() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let csv = fixture.directory.appendingPathComponent("Metadata.csv")
        let bytes = Data("title,artist,url\nQuiet title,Lab — One,https://never-access.invalid/private\n".utf8)
        try bytes.write(to: csv)
        XCTAssertEqual(try YandexTrackListFileReader.read(csv), [.init(artist: "Lab — One", title: "Quiet title")])
        XCTAssertEqual(try Data(contentsOf: csv), bytes)
        let huge = fixture.directory.appendingPathComponent("Oversize.csv")
        try Data(repeating: 0x20, count: YandexTrackListFileImport.maxFileBytes + 1).write(to: huge)
        XCTAssertThrowsError(try YandexTrackListFileReader.read(huge)) {
            XCTAssertEqual($0 as? YandexTrackListFileError, .fileTooLarge)
        }
        let remote = try XCTUnwrap(URL(string: "https://never-access.invalid/metadata.csv"))
        XCTAssertThrowsError(try YandexTrackListFileReader.read(remote))
    }

    @MainActor
    func testConfirmedProviderLinksAreDurableWithoutOwnedAudioAndPrunedOnEdit() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let repo = LibraryRepository(root: fixture.library)
        let library = LibraryStore(repository: repo)
        let url = "https://music.yandex.ru/playlists/lk.11111111-2222-4333-8444-555555555555"
        let ref = try YandexPlaylistImport.makeReference(title: "Liked", urlText: url,
            trackText: "Maker — Quiet title\nAnother — Unknown")
        let page = try XCTUnwrap(URL(string: "https://audius.co/fixture/quiet-title"))
        let live = YandexProviderBookmark(source: .audius, remoteID: "PrivateFixtureID", title: "QUIET TITLE",
                                         artist: "MAKER", pageURL: page)
        let choice = YandexProviderSelection(input: ref.tracks[0], bookmark: live)
        let mapping = YandexProviderPlaylistMapping(referenceID: ref.id, selections: [choice])
        XCTAssertTrue(mapping.isValid(for: ref))
        try await library.saveYandexProviderMatches(reference: ref, mapping: mapping)
        XCTAssertTrue(library.tracks.isEmpty)
        XCTAssertTrue(library.playlists.isEmpty)
        XCTAssertTrue(library.yandexProviderMappings[0].selections[0].bookmark.isSavedPageOnly)
        XCTAssertEqual(library.yandexProviderMappings[0].selections[0].bookmark.remoteID, "")
        let data = String(decoding: try JSONEncoder().encode(library.snapshot), as: UTF8.self)
        XCTAssertFalse(data.contains("PrivateFixtureID"))
        XCTAssertFalse(data.contains("QUIET TITLE"))
        XCTAssertTrue(data.contains("Quiet title"))
        let restored = LibraryStore(repository: LibraryRepository(root: fixture.library))
        await restored.load()
        XCTAssertEqual(restored.snapshot, library.snapshot)
        XCTAssertEqual(restored.yandexProviderMapping(for: ref)?.selections.first?.bookmark.pageURL, page)

        // Reopening with only the link cannot erase earlier track metadata or reviewed links.
        let link = try YandexPlaylistImport.makeReference(title: "Renamed", urlText: url)
        try await restored.saveYandexReference(link)
        XCTAssertEqual(restored.yandexReferences.first?.id, ref.id)
        XCTAssertEqual(restored.yandexProviderMappings.first?.referenceID, ref.id)
        // Replacing the list with a different input prunes the stale mapping.
        let changed = try YandexPlaylistImport.makeReference(title: "Renamed", urlText: url,
                                                              trackText: "Another — Unknown")
        try await restored.saveYandexReference(changed)
        XCTAssertTrue(restored.yandexProviderMappings.isEmpty)
        XCTAssertTrue(restored.tracks.isEmpty)
        XCTAssertTrue(restored.playlists.isEmpty)
        XCTAssertEqual(restored.yandexReferences.first?.tracks, changed.tracks)
        let again = LibraryStore(repository: LibraryRepository(root: fixture.library))
        await again.load()
        XCTAssertEqual(again.snapshot, restored.snapshot)
    }

    func testSizeLimitAndLocalFilesOnly() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let repo = LibraryRepository(root: fixture.library)
        let importer = LocalImporter(repository: repo, byteLimit: 256)
        do {
            _ = try await importer.importFile(fixture.recording)
            XCTFail("Size limit must be enforced before publication.")
        } catch LocalImporter.ImportError.tooLarge(let limit) {
            XCTAssertEqual(limit, 256)
        }

        let link = try XCTUnwrap(URL(string: "https://example.invalid/not-a-file.wav"))
        do {
            _ = try await importer.importFile(link)
            XCTFail("Only a local file URL can be imported.")
        } catch LocalImporter.ImportError.localFileOnly {}
        try await repo.ensureDirectories()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: repo.mediaDirectory.path), [])
    }

    @MainActor
    func testQueuedEditsAndDeletionPreserveOtherChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let repo = LibraryRepository(root: fixture.library)
        let store = LibraryStore(repository: repo)
        await store.importFiles([fixture.recording, fixture.recording])
        XCTAssertEqual(store.tracks.count, 2)
        guard store.tracks.count == 2 else { return }
        let a = store.tracks[0], b = store.tracks[1]
        XCTAssertNotEqual(a.fileName, b.fileName)
        store.toggleFavorite(a.id)
        store.createPlaylist(name: "  Quiet  ")
        await store.flushPendingWrites()
        let playlistID = try XCTUnwrap(store.playlists.first?.id)
        store.addTracks([a.id, a.id, b.id], to: playlistID)
        store.renamePlaylist(id: playlistID, name: "Evening")
        var queue = PlaybackQueue()
        queue.setTracks([a.id, a.id, b.id], startingAt: 1)
        store.savePlayback(queue: queue, position: 0.2)
        await store.flushPendingWrites()
        XCTAssertTrue(store.track(id: a.id)?.isFavorite == true)
        XCTAssertEqual(store.playlists.first?.trackIDs, [a.id, b.id])
        store.moveTracks(in: playlistID, from: IndexSet(integer: 1), to: 0)
        await store.flushPendingWrites()
        XCTAssertEqual(store.playlists.first?.trackIDs, [b.id, a.id])

        await store.deleteTrack(a.id)
        XCTAssertEqual(store.playlists.first?.name, "Evening")
        XCTAssertEqual(store.playlists.first?.trackIDs, [b.id])
        XCTAssertEqual(store.snapshot.queue.entries.map(\.trackID), [b.id])
        XCTAssertEqual(store.snapshot.position, 0)
        // A delayed player callback from before deletion must not reintroduce a deleted track.
        store.savePlayback(queue: queue, position: 0.2)
        await store.flushPendingWrites()
        let disk = try await repo.load()
        XCTAssertEqual(disk, store.snapshot)
        XCTAssertEqual(disk.queue.current?.trackID, b.id)
        XCTAssertEqual(disk.position, 0)
    }

    @MainActor
    func testCorruptCatalogBlocksCleanupAndEdits() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let repo = LibraryRepository(root: fixture.library)
        try await repo.ensureDirectories()
        let copy = try await repo.mediaURL(for: "arsound-" + UUID().uuidString.lowercased() + ".wav")
        try FileManager.default.copyItem(at: fixture.recording, to: copy)
        let catalog = fixture.library.appendingPathComponent("library.json")
        let damaged = Data("invalid catalog".utf8)
        try damaged.write(to: catalog)
        let store = LibraryStore(repository: repo)
        await store.load()
        XCTAssertFalse(store.hasLoaded)
        XCTAssertNotNil(store.error)
        store.createPlaylist(name: "Should not replace data")
        await store.flushPendingWrites()
        XCTAssertEqual(try Data(contentsOf: catalog), damaged)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
    }

    @MainActor
    func testFailedSaveDoesNotDeleteExistingMediaOrLeaveUncommittedNewCopies() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let repo = LibraryRepository(root: fixture.library)
        let store = LibraryStore(repository: repo)
        await store.importFiles([fixture.recording])
        let first = try XCTUnwrap(store.tracks.first)
        let catalog = fixture.library.appendingPathComponent("library.json")
        try Data("interrupted external edit".utf8).write(to: catalog, options: .atomic)
        await store.deleteTrack(first.id)
        await store.importFiles([fixture.recording])
        XCTAssertNotNil(store.error)
        XCTAssertEqual(store.tracks, [first])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: repo.mediaDirectory.path), [first.fileName])
    }

    @MainActor
    func testMissingAndEmptyCatalogNeverPurgesUnidentifiedCopies() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let repo = LibraryRepository(root: fixture.library)
        let stem = "arsound-" + UUID().uuidString.lowercased()
        let audio = try await repo.mediaURL(for: stem + ".wav")
        let art = try await repo.mediaURL(for: stem + "-artwork.jpg")
        let original = try Data(contentsOf: fixture.recording)
        let artworkSentinel = Data([0xFF, 0xD8, 0xFF, 0xD9])
        try original.write(to: audio)
        try artworkSentinel.write(to: art)
        let empty = LibraryStore(repository: repo)
        await empty.load()
        XCTAssertTrue(empty.hasLoaded)
        XCTAssertEqual(try Data(contentsOf: audio), original)
        XCTAssertEqual(try Data(contentsOf: art), artworkSentinel)
        try await repo.save(LibrarySnapshot())
        let restored = LibraryStore(repository: repo)
        await restored.load()
        XCTAssertTrue(restored.hasLoaded)
        XCTAssertEqual(try Data(contentsOf: audio), original)
        XCTAssertEqual(try Data(contentsOf: art), artworkSentinel)
    }


    @MainActor
    func testTextEditorsAwaitDurableWriteAndSurfaceFailure() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let repo = LibraryRepository(root: fixture.library)
        let store = LibraryStore(repository: repo)
        await store.importFiles([fixture.recording])
        let track = try XCTUnwrap(store.tracks.first)
        try await store.updateMetadata(trackID: track.id, title: "Test audio", artist: "Fictional artist", album: nil)
        try await store.updateLyrics(trackID: track.id, lyrics: "[00:00.00] User test text")
        try await store.saveNewPlaylist(name: "Test list", trackIDs: [track.id])
        let playlist = try XCTUnwrap(store.playlists.first)
        try await store.savePlaylistName(id: playlist.id, name: "Renamed list")
        let committed = try await repo.load()
        XCTAssertEqual(committed.tracks.first?.title, "Test audio")
        XCTAssertEqual(committed.tracks.first?.lyrics, "[00:00.00] User test text")
        XCTAssertEqual(committed.playlists.first?.name, "Renamed list")
        // The text editor receives a failure instead of dismissing itself and losing the draft.
        let catalog = fixture.library.appendingPathComponent("library.json")
        let damaged = Data("corrupt snapshot".utf8)
        try damaged.write(to: catalog, options: .atomic)
        do {
            try await store.updateLyrics(trackID: track.id, lyrics: "Unsaved user draft")
            XCTFail("The failed durable write must reach the editor")
        } catch { }
        XCTAssertEqual(store.tracks.first?.lyrics, "[00:00.00] User test text")
        XCTAssertEqual(try Data(contentsOf: catalog), damaged)
    }

    @MainActor
    func testWaveBatchActionsStorageAndPrivacySurviveRelaunch() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let repo = LibraryRepository(root: fixture.library)
        let store = LibraryStore(repository: repo)
        await store.importFiles([fixture.recording, fixture.recording])
        let first = try XCTUnwrap(store.tracks.first)
        let second = try XCTUnwrap(store.tracks.last)
        XCTAssertNotEqual(first.id, second.id)
        try await store.favoriteAll([first.id, second.id])
        try await store.saveNewPlaylist(name: "Wave Saved", trackIDs: [first.id, second.id, first.id])
        try await store.setExcluded(first.id, excluded: true)
        store.recordHeard(first.id)
        try await store.setWaveLearning(false)
        store.recordHeard(second.id)
        await store.flushPendingWrites()
        let bytes = Int64(try Data(contentsOf: fixture.recording).count)
        let size = await store.managedStorageSize()
        XCTAssertEqual(size.bytes, bytes * 2)
        XCTAssertEqual(size.unavailable, 0)
        let media = try await store.mediaURL(for: second)
        try FileManager.default.removeItem(at: media)
        let missing = await store.managedStorageSize()
        XCTAssertEqual(missing.bytes, bytes)
        XCTAssertEqual(missing.unavailable, 1)
        let reopened = LibraryStore(repository: repo)
        await reopened.load()
        XCTAssertTrue(reopened.tracks.allSatisfy(\.isFavorite))
        XCTAssertEqual(reopened.playlists.first?.trackIDs, [first.id, second.id])
        XCTAssertTrue(reopened.wave.excluded.contains(first.id))
        XCTAssertEqual(reopened.wave.records[first.id]?.qualifiedPlays, 1)
        XCTAssertNil(reopened.wave.records[second.id])
        XCTAssertFalse(reopened.wave.learnsFromListening)
        try await reopened.clearWaveHistory()
        XCTAssertTrue(reopened.wave.records.isEmpty)
        XCTAssertTrue(reopened.wave.excluded.contains(first.id))
        XCTAssertTrue(reopened.tracks.allSatisfy(\.isFavorite))
    }

}
