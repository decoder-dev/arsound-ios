import Foundation
import XCTest
@testable import ArsoundCore

final class WaveTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_000_000)

    func testRankingDeduplicatesAndExcludesWithoutChangingLibrary() {
        let a = Track(title: "Sunrise", artist: "Artist", fileName: "a.wav", isFavorite: true)
        let duplicate = Track(title: " sunrise ", artist: "ARTIST", fileName: "b.wav")
        let mix = Track(title: "Sunrise Remix", artist: "Artist", fileName: "c.wav")
        let other = Track(title: "Different", artist: "Other", fileName: "d.wav")
        let excluded = Track(title: "Hidden", artist: "Artist", fileName: "e.wav")
        let tracks = [a, duplicate, mix, other, excluded]
        var state = WaveState()
        state.excluded.insert(excluded.id)
        state.recordHeard(a.id, at: now)
        let ranked = state.recommendations(tracks: tracks, seed: a.id, now: now)
        XCTAssertEqual(ranked.map(\.id), [a.id, mix.id, other.id])
        XCTAssertEqual(tracks.count, 5)
    }

    func testCooldownExpiresAndExplicitExclusionAlwaysWins() {
        let a = Track(title: "A", artist: "Artist", fileName: "a.wav")
        var state = WaveState()
        state.recordEarlySkip(a.id, at: now)
        XCTAssertTrue(state.recommendations(tracks: [a], now: now).isEmpty)
        XCTAssertEqual(state.recommendations(tracks: [a], seed: a.id, now: now), [a])
        XCTAssertEqual(state.recommendations(tracks: [a], now: now.addingTimeInterval(259_200)), [a])
        state.excluded.insert(a.id)
        XCTAssertTrue(state.recommendations(tracks: [a], seed: a.id, now: .distantFuture).isEmpty)
        state.excluded.remove(a.id)
        XCTAssertEqual(state.recommendations(tracks: [a], now: .distantFuture), [a])
        XCTAssertTrue(state.recommendations(tracks: [a], now: .distantFuture, omitting: [a.id]).isEmpty)
    }

    func testLearningCanBeDisabled() {
        let id = UUID()
        var state = WaveState()
        state.learnsFromListening = false
        state.recordHeard(id, at: now)
        state.recordEarlySkip(id, at: now)
        XCTAssertTrue(state.records.isEmpty)
    }

    func testListeningDoesNotCountSeekOrPausedTimeAndQualifiesOnce() {
        var meter = ListeningMeter()
        meter.observe(position: 0, at: now, playing: true)
        meter.observe(position: 10, at: now.addingTimeInterval(10), playing: true)
        XCTAssertTrue(meter.isEarlySkip)
        meter.breakContinuity()
        meter.observe(position: 70, at: now.addingTimeInterval(11), playing: true)
        meter.observe(position: 80, at: now.addingTimeInterval(21), playing: false)
        XCTAssertEqual(meter.seconds, 10)
        meter.observe(position: 80, at: now.addingTimeInterval(50), playing: true)
        meter.observe(position: 115, at: now.addingTimeInterval(85), playing: true)
        XCTAssertTrue(meter.takeQualification(duration: 120))
        XCTAssertFalse(meter.takeQualification(duration: 120, ended: true))
        XCTAssertFalse(meter.isEarlySkip)
    }

    func testShortTrackRequiresActualListeningAtNaturalEnd() {
        var meter = ListeningMeter()
        meter.observe(position: 0, at: now, playing: true)
        meter.observe(position: 5, at: now.addingTimeInterval(5), playing: true)
        XCTAssertFalse(meter.takeQualification(duration: 5))
        XCTAssertTrue(meter.takeQualification(duration: 5, ended: true))
        var seek = ListeningMeter()
        seek.observe(position: 0, at: now, playing: true)
        seek.observe(position: 5, at: now.addingTimeInterval(0.1), playing: true)
        XCTAssertFalse(seek.takeQualification(duration: 5, ended: true))
        var veryShort = ListeningMeter()
        veryShort.observe(position: 0, at: now, playing: true)
        veryShort.observe(position: 0.1, at: now.addingTimeInterval(0.1), playing: true)
        XCTAssertFalse(veryShort.takeQualification(duration: 0.5, ended: true))
    }

    func testOldSnapshotStillDecodesAndWaveRoundTrip() throws {
        let original = LibrarySnapshot()
        let oldData = try JSONEncoder().encode(original)
        XCTAssertNil(try JSONDecoder().decode(LibrarySnapshot.self, from: oldData).wave)
        var snapshot = original, wave = WaveState()
        let id = UUID()
        wave.recordHeard(id, at: now)
        wave.excluded.insert(UUID())
        snapshot.wave = wave
        snapshot.isWaveQueue = true
        XCTAssertEqual(try JSONDecoder().decode(LibrarySnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
    }
}
