import ArsoundCore
import Foundation
import XCTest
@testable import Arsound

/// Host-application tests. They exercise Files-import validation and a real AVPlayerItem/clock;
/// nothing is downloaded and no sound recording, fake playback clock or mock player is used.
final class PlaybackIntegrationTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let library: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            library = root.appendingPathComponent("Library", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        }

        func dispose() { try? FileManager.default.removeItem(at: root) }

        /// Mono 8 kHz, little-endian 16-bit PCM. The RIFF size excludes its eight-byte prefix;
        /// every sample in the data chunk is zero. Different filenames give independent tracks.
        func recording(_ name: String, seconds: UInt32 = 12) throws -> URL {
            let rate: UInt32 = 8_000, bytes = seconds * 8_000 * 2
            var data = Data()
            func tag(_ name: String) { data.append(contentsOf: name.utf8) }
            func number<T: FixedWidthInteger>(_ x: T) {
                var value = x.littleEndian
                Swift.withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
            }
            tag("RIFF"); number(UInt32(36) + bytes); tag("WAVE"); tag("fmt "); number(UInt32(16))
            number(UInt16(1)); number(UInt16(1)); number(rate); number(rate * 2)
            number(UInt16(2)); number(UInt16(16)); tag("data"); number(bytes)
            data.append(Data(count: Int(bytes)))
            let file = root.appendingPathComponent(name).appendingPathExtension("wav")
            try data.write(to: file, options: .atomic)
            return file
        }
    }

    private struct TransportFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    func testAudioDetailsComeFromTheImportedSilentFile() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let source = try fixture.recording("Format", seconds: 2)
        let store = LibraryStore(repository: LibraryRepository(root: fixture.library))
        await store.importFiles([source])
        let track = try XCTUnwrap(store.tracks.first)
        let copy = try await store.mediaURL(for: track)
        try FileManager.default.removeItem(at: source)

        let quality = try await LocalAudioQuality.inspect(copy)
        XCTAssertEqual(quality.codec, "PCM")
        XCTAssertEqual(quality.sampleRate, 8_000)
        XCTAssertEqual(quality.channels, 1)
        XCTAssertEqual(quality.pcmBitDepth, 16)
        // Some readers do not estimate the data rate. Zero is unknown, never a quality badge.
        if let estimate = quality.estimatedBitsPerSecond {
            // 8,000 samples/s × 1 channel × 16 bits, allowing for container overhead.
            XCTAssertEqual(estimate, 128_000, accuracy: 1_024)
        }
        try FileManager.default.removeItem(at: copy)
        do {
            _ = try await LocalAudioQuality.inspect(copy)
            XCTFail("No source details should be invented for a deleted file.")
        } catch { }
    }

    func testAudioDetailsRejectNonLocalInputBeforeOpeningAnAsset() async throws {
        for value in ["https://example.invalid/audio.wav", "file://example.invalid/audio.wav"] {
            let url = try XCTUnwrap(URL(string: value))
            do {
                _ = try await LocalAudioQuality.inspect(url)
                XCTFail("Only sandbox files may be inspected.")
            } catch LocalAudioQuality.InspectionError.nonLocalURL { }
        }
    }

    /// Let KVO/AVFoundation deliver events on the main actor; never assume that play(), seek(),
    /// loading metadata, or the end notification completes in a fixed number of milliseconds.
    @MainActor
    private func waitFor(_ description: String, player: PlaybackController, allowingError: Bool = false,
                         until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        while !predicate() {
            if (!allowingError && player.error != nil) || ContinuousClock.now >= deadline {
                throw TransportFailure(message: "Waiting for \(description): want=\(player.wantsPlayback) "
                    + "playing=\(player.isPlaying) position=\(player.position)/\(player.duration) "
                    + "current=\(player.currentTrack?.title ?? "nil") error=\(player.error ?? "none")")
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    @MainActor
    func testRealClockPauseSeekResumeAndRestoreWithoutAutoplay() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let source = try fixture.recording("Clock")
        let store = LibraryStore(repository: LibraryRepository(root: fixture.library))
        let player = PlaybackController(store: store)
        defer { if player.wantsPlayback { player.toggle() } }
        await store.importFiles([source]) // LocalImporter copies and decodes the WAV using AVFoundation.
        XCTAssertNil(store.error)
        let track = try XCTUnwrap(store.tracks.first)
        let copy = try await store.mediaURL(for: track)
        XCTAssertNotEqual(copy, source)
        // The player must use the committed sandbox copy, not the original import URL.
        try FileManager.default.removeItem(at: source)
        player.restore()
        player.play(trackIDs: [track.id])
        try await waitFor("moving AVPlayer clock", player: player) { player.isPlaying && player.position > 0.2 }
        XCTAssertEqual(player.duration, 12, accuracy: 0.08)
        player.toggle()
        XCTAssertFalse(player.wantsPlayback)
        XCTAssertFalse(player.isPlaying)
        player.seek(to: 5)
        await store.flushPendingWrites()
        XCTAssertEqual(store.snapshot.position, 5, accuracy: 0.15)
        player.toggle()
        try await waitFor("actual progress after seek", player: player) { player.isPlaying && player.position > 5.3 }
        player.toggle()
        player.checkpoint()
        await store.flushPendingWrites()
        let saved = store.snapshot
        XCTAssertGreaterThan(saved.position, 5.25)
        XCTAssertEqual(saved.queue.current?.trackID, track.id)

        let reopened = LibraryStore(repository: LibraryRepository(root: fixture.library))
        let restored = PlaybackController(store: reopened)
        await reopened.load()
        restored.restore()
        XCTAssertEqual(restored.currentTrack?.id, track.id)
        XCTAssertEqual(restored.queue.current?.id, saved.queue.current?.id)
        XCTAssertEqual(restored.position, saved.position, accuracy: 0.001)
        XCTAssertFalse(restored.wantsPlayback)
        XCTAssertFalse(restored.isPlaying)
        XCTAssertNil(restored.error)
    }

    @MainActor
    func testNaturalEndAdvancesToNextOccurrenceThenStopsAtLast() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let a = try fixture.recording("Alpha"), b = try fixture.recording("Beta")
        let store = LibraryStore(repository: LibraryRepository(root: fixture.library))
        await store.importFiles([a, b])
        let first = try XCTUnwrap(store.tracks.first { $0.title == "Alpha" })
        let second = try XCTUnwrap(store.tracks.first { $0.title == "Beta" })
        let player = PlaybackController(store: store)
        defer { if player.wantsPlayback { player.toggle() } }
        player.play(trackIDs: [first.id, second.id])
        player.append(trackID: first.id)
        XCTAssertEqual(player.queue.entries.map(\.trackID), [first.id, second.id, first.id])
        let repeated = try XCTUnwrap(player.queue.entries.last)
        XCTAssertNotEqual(repeated.id, player.queue.current?.id)
        player.remove(entryID: repeated.id)
        let nextOccurrence = try XCTUnwrap(player.queue.entries.last?.id)
        try await waitFor("first track on audio output", player: player) { player.isPlaying && player.position > 0.2 }
        // An ordinary near-end seek (not a synthetic end callback) exercises audio item notifications.
        player.seek(to: player.duration - 1)
        try await waitFor("next occurrence actually playing", player: player) {
            player.queue.current?.id == nextOccurrence && player.isPlaying && player.position > 0.2
        }
        XCTAssertEqual(player.currentTrack?.id, second.id)
        player.seek(to: player.duration - 1)
        try await waitFor("natural end at final track", player: player) {
            !player.wantsPlayback && !player.isPlaying && player.position >= player.duration - 0.08
        }
        XCTAssertEqual(player.queue.current?.id, nextOccurrence)
        await store.flushPendingWrites()
        XCTAssertEqual(store.snapshot.position, second.duration, accuracy: 0.08)
        XCTAssertNil(player.error)
    }

    @MainActor
    func testMissingMediaFailsVisiblyAndARepairedCopyCanBePlayed() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let source = try fixture.recording("Repair")
        let store = LibraryStore(repository: LibraryRepository(root: fixture.library))
        await store.importFiles([source])
        let track = try XCTUnwrap(store.tracks.first)
        let target = try await store.mediaURL(for: track)
        try FileManager.default.removeItem(at: target)
        let player = PlaybackController(store: store)
        defer { if player.wantsPlayback { player.toggle() } }
        player.play(trackIDs: [track.id])
        try await waitFor("missing-file failure", player: player, allowingError: true) {
            player.error != nil && !player.wantsPlayback && !player.isPlaying
        }
        XCTAssertEqual(player.currentTrack?.id, track.id)
        try FileManager.default.copyItem(at: source, to: target)
        player.toggle()
        try await waitFor("recovered output on retry", player: player) { player.isPlaying && player.position > 0.2 }
        XCTAssertNil(player.error)
        player.toggle()
        await store.flushPendingWrites()
    }
    @MainActor
    func testRealWaveShortListeningAndExclusionPersistAcrossRelaunch() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let a = try fixture.recording("Short", seconds: 3)
        let b = try fixture.recording("Next", seconds: 12)
        let store = LibraryStore(repository: LibraryRepository(root: fixture.library))
        await store.importFiles([a, b])
        let first = try XCTUnwrap(store.tracks.first { $0.title == "Short" })
        let second = try XCTUnwrap(store.tracks.first { $0.title == "Next" })
        let player = PlaybackController(store: store)
        defer { if player.wantsPlayback { player.toggle() } }
        player.play(trackIDs: [second.id, second.id])
        player.startWave(seed: first.id)
        XCTAssertTrue(player.isWaveQueue)
        XCTAssertEqual(player.queue.entries.map(\.trackID), [first.id, second.id])
        try await waitFor("short track ends naturally", player: player) {
            player.currentTrack?.id == second.id && player.isPlaying && player.position > 0.2
        }
        await store.flushPendingWrites()
        XCTAssertEqual(store.wave.records[first.id]?.qualifiedPlays, 1)
        await player.markNotForMe(second.id)
        await store.flushPendingWrites()
        XCTAssertTrue(store.wave.excluded.contains(second.id))
        XCTAssertTrue(store.tracks.contains { $0.id == second.id })
        XCTAssertFalse(player.wantsPlayback, "Excluding final wave track must not replay a previous one.")
        XCTAssertFalse(player.queue.entries.contains { $0.trackID == second.id })
        let reopened = LibraryStore(repository: LibraryRepository(root: fixture.library))
        await reopened.load()
        XCTAssertEqual(reopened.wave.records[first.id]?.qualifiedPlays, 1)
        XCTAssertTrue(reopened.wave.excluded.contains(second.id))
        let restored = PlaybackController(store: reopened)
        XCTAssertFalse(restored.wantsPlayback)
        XCTAssertTrue(restored.isWaveQueue)
        XCTAssertEqual(restored.queue.entries.map(\.trackID), [first.id])
        try await reopened.setExcluded(second.id, excluded: false)
        XCTAssertFalse(reopened.wave.excluded.contains(second.id))
    }

}
