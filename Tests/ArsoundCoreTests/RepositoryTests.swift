import Foundation
import XCTest
@testable import ArsoundCore

final class RepositoryTests: XCTestCase {
    private func withLibrary(_ operation: (LibraryRepository, URL) async throws -> Void) async throws {
        let files = FileManager.default
        let box = files.temporaryDirectory.appendingPathComponent("ArsoundTest-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: box, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: box) }
        let root = box.appendingPathComponent("Library", isDirectory: true)
        try await operation(LibraryRepository(root: root), root)
    }

    private func expect<T>(_ expected: LibraryRepositoryError, file: StaticString = #filePath,
                           line: UInt = #line, _ operation: () async throws -> T) async {
        do {
            _ = try await operation()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? LibraryRepositoryError, expected, file: file, line: line)
        }
    }

    func testNewLibraryCreatesOnlyDirectoriesAndAcceptsUnicodeNames() async throws {
        try await withLibrary { store, root in
            let initial = try await store.load()
            XCTAssertEqual(initial, LibrarySnapshot())
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("library.json").path))
            let url = try await store.mediaURL(for: "Мой файл 100%.m4a")
            XCTAssertEqual(url.lastPathComponent, "Мой файл 100%.m4a")
            XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Media")
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        }
    }

    func testRejectsNonLocalLibraryRootBeforeAnyIO() async throws {
        let address = try XCTUnwrap(URL(string: "https://example.invalid/library"))
        let store = LibraryRepository(root: address)
        await expect(.invalidRoot) { try await store.load() }
    }

    func testMetadataFavoritesLyricsPlaylistAndBookmarkSurviveRelaunch() async throws {
        try await withLibrary { store, root in
            let track = Track(title: "Room tone", artist: "Contributor", album: "Notes", duration: 0.125,
                              fileName: "local.wav", addedAt: Date(timeIntervalSince1970: 138),
                              isFavorite: true, lyrics: "[00:00.00]Test", artworkFileName: "art.jpg")
            let bookmark = try XCTUnwrap(URL(string: "https://soundcloud.com/example"))
            let snapshot = LibrarySnapshot(tracks: [track], playlists: [Playlist(name: "Study", trackIDs: [track.id])],
                                           position: 0.0625, bookmarks: [SoundCloudBookmark(title: "Page", url: bookmark)])
            try await store.save(snapshot)
            let afterRelaunch = try await LibraryRepository(root: root).load()
            XCTAssertEqual(afterRelaunch, snapshot)
        }
    }

    func testTruncatedSnapshotIsNeverSilentlyResetOrOverwritten() async throws {
        try await withLibrary { store, root in
            try await store.ensureDirectories()
            let file = root.appendingPathComponent("library.json")
            let truncated = Data("{\"schemaVersion\":1,".utf8)
            try truncated.write(to: file)
            await expect(.unreadableSnapshot) { try await store.load() }
            // A new actor hasn't seen the corrupt file yet. Its first operation cannot destroy it either.
            let later = LibraryRepository(root: root)
            await expect(.unreadableSnapshot) { try await later.save(LibrarySnapshot()) }
            XCTAssertEqual(try Data(contentsOf: file), truncated)
        }
    }

    func testNewerSchemaIsIdentifiedEvenWithUnknownLayout() async throws {
        try await withLibrary { store, root in
            try await store.save(LibrarySnapshot())
            let file = root.appendingPathComponent("library.json")
            let futureData = Data(#"{"schemaVersion":14,"newModel":{"custom":true}}"#.utf8)
            try futureData.write(to: file, options: .atomic)
            await expect(.unsupportedVersion(14)) { try await store.load() }
            await expect(.unsupportedVersion(14)) { try await store.save(LibrarySnapshot()) }
            XCTAssertEqual(try Data(contentsOf: file), futureData)
        }
    }

    func testRejectsAbsoluteTraversalAndEncodedMediaPaths() async throws {
        try await withLibrary { store, _ in
            for name in ["", ".", "..", "../song.wav", "/etc/local", "folder/song", "folder\\song",
                         "file:abc", "a\0b", "%2e%2e", "..%2fsong", String(repeating: "a", count: 256)] {
                await expect(.invalidMediaName) { try await store.mediaURL(for: name) }
            }
        }
    }

    func testSaveRejectsUnsafeTrackAndArtworkPathsWithoutReplacingValidData() async throws {
        try await withLibrary { store, _ in
            let original = LibrarySnapshot(tracks: [Track(title: "Original", fileName: "original.wav")])
            try await store.save(original)
            var unsafe = original
            unsafe.tracks[0].fileName = "../../outside.wav"
            await expect(.invalidMediaName) { try await store.save(unsafe) }
            unsafe = original
            unsafe.tracks[0].artworkFileName = "../image.jpg"
            await expect(.invalidMediaName) { try await store.save(unsafe) }
            let unchanged = try await store.load()
            XCTAssertEqual(unchanged, original)
        }
    }

    func testMetadataFromDiskIsAlsoValidatedAndPreserved() async throws {
        try await withLibrary { store, root in
            try await store.ensureDirectories()
            let file = root.appendingPathComponent("library.json")
            // Bypass the repository to simulate a damaged restore from an external backup.
            let data = try JSONEncoder().encode(LibrarySnapshot(tracks: [Track(title: "Old", fileName: "../old.wav")]))
            try data.write(to: file)
            await expect(.invalidMediaName) { try await store.load() }
            await expect(.invalidMediaName) { try await store.save(LibrarySnapshot()) }
            XCTAssertEqual(try Data(contentsOf: file), data)
        }
    }

    func testExistingSymlinkDanglingLinkAndDirectoryAreNotMedia() async throws {
        try await withLibrary { store, root in
            try await store.ensureDirectories()
            let sibling = root.deletingLastPathComponent().appendingPathComponent("outside.wav")
            let bytes = Data([0, 0, 0, 0]); try bytes.write(to: sibling)
            let media = root.appendingPathComponent("Media", isDirectory: true)
            let files = FileManager.default
            try files.createSymbolicLink(at: media.appendingPathComponent("stored.wav"), withDestinationURL: sibling)
            try files.createSymbolicLink(at: media.appendingPathComponent("missing.wav"),
                                         withDestinationURL: sibling.appendingPathExtension("missing"))
            try files.createDirectory(at: media.appendingPathComponent("subdir"), withIntermediateDirectories: false)
            for name in ["stored.wav", "missing.wav", "subdir"] {
                await expect(.unexpectedFileType) { try await store.mediaURL(for: name) }
            }
            XCTAssertEqual(try Data(contentsOf: sibling), bytes)
        }
    }

    func testRefusesSymbolicLinkInPlaceOfSnapshotOrMediaDirectory() async throws {
        try await withLibrary { store, root in
            let files = FileManager.default
            try await store.ensureDirectories()
            let target = root.deletingLastPathComponent().appendingPathComponent("untouched")
            let bytes = Data("not JSON".utf8); try bytes.write(to: target)
            try files.createSymbolicLink(at: root.appendingPathComponent("library.json"), withDestinationURL: target)
            await expect(.unexpectedFileType) { try await store.save(LibrarySnapshot()) }
            XCTAssertEqual(try Data(contentsOf: target), bytes)
            let media = root.appendingPathComponent("Media", isDirectory: true)
            try files.removeItem(at: media)
            try files.createSymbolicLink(at: media, withDestinationURL: root.deletingLastPathComponent())
            await expect(.unexpectedFileType) { try await store.mediaURL(for: "outside.wav") }
        }
    }

    func testDuplicateTrackIdentityAndNonFiniteTimeAreRejected() async throws {
        try await withLibrary { store, _ in
            let t = Track(title: "Tone", fileName: "tone.wav")
            await expect(.inconsistentSnapshot) { try await store.save(LibrarySnapshot(tracks: [t, t])) }
            var invalid = t; invalid.duration = -.infinity
            await expect(.inconsistentSnapshot) { try await store.save(LibrarySnapshot(tracks: [invalid])) }
            await expect(.inconsistentSnapshot) { try await store.save(LibrarySnapshot(position: .nan)) }
            let fresh = try await store.load()
            XCTAssertEqual(fresh, LibrarySnapshot())
        }
    }
}
