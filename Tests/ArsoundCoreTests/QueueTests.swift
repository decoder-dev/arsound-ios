import Foundation
import XCTest
@testable import ArsoundCore

final class QueueTests: XCTestCase {
    // Independent instances with the same seed let us compare two shuffles without
    // depending on a particular version of the standard library's shuffle algorithm.
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state
        }
    }

    func testAppendingToEmptySelectsFirstAndDuplicateTracksRemainDistinct() {
        let track = UUID()
        var q = PlaybackQueue()
        XCTAssertNil(q.current)
        XCTAssertNil(q.previous())
        XCTAssertNil(q.advance(automatic: true))
        let first = q.insertNext(trackID: track)
        let tail = q.append(trackID: track)
        let second = q.insertNext(trackID: track)
        XCTAssertEqual(q.entries, [first, second, tail])
        XCTAssertEqual(Set(q.entries.map(\.id)).count, 3)
        XCTAssertEqual(q.current, first)
        XCTAssertEqual(q.select(entryID: second.id), second)
        q.remove(entryID: first.id)
        XCTAssertEqual(q.current, second)
        XCTAssertEqual(q.currentIndex, 0)
    }

    func testUnknownOccurrenceCannotSeekOrRemoveCurrent() {
        var q = PlaybackQueue()
        q.setTracks([UUID(), UUID()], startingAt: 1)
        let original = q
        XCTAssertNil(q.select(entryID: UUID()))
        q.remove(entryID: UUID())
        q.removeTracks([])
        XCTAssertEqual(q, original)
    }

    func testSetTracksClampsIndexAndEmptyQueueKeepsPreferences() {
        let a = UUID(), b = UUID()
        var q = PlaybackQueue(repeatMode: .all, shuffleEnabled: true)
        q.setTracks([a, b], startingAt: .max)
        XCTAssertEqual(q.current?.trackID, b)
        q.setTracks([a, b], startingAt: .min)
        XCTAssertEqual(q.current?.trackID, a)
        q.setTracks([], startingAt: 100)
        XCTAssertTrue(q.shuffleEnabled)
        XCTAssertEqual(q.repeatMode, .all)
        XCTAssertNil(q.currentIndex)
        XCTAssertNil(q.current)
    }

    func testConstructionPreservesTrackOccurrencesWithMalformedRepeatedEntryIDs() {
        let first = QueueEntry(trackID: UUID())
        let repeated = QueueEntry(id: first.id, trackID: UUID())
        let q = PlaybackQueue(entries: [first, repeated], currentIndex: 1)
        XCTAssertEqual(q.entries.first, first)
        XCTAssertEqual(q.current?.trackID, repeated.trackID)
        XCTAssertNotEqual(q.current?.id, first.id)
    }

    func testRepeatModesAndEndKeepLastSelection() {
        var q = PlaybackQueue()
        q.setTracks([UUID(), UUID()], startingAt: 0)
        let first = q.entries[0], second = q.entries[1]
        XCTAssertNil(q.previous())
        XCTAssertEqual(q.advance(automatic: true), second)
        XCTAssertNil(q.advance(automatic: false))
        XCTAssertNil(q.advance(automatic: true))
        XCTAssertEqual(q.current, second)
        XCTAssertEqual(q.previous(), first)
        q.repeatMode = .one
        XCTAssertEqual(q.advance(automatic: true), first)
        XCTAssertEqual(q.advance(automatic: false), second)
        XCTAssertEqual(q.advance(automatic: true), second)
        XCTAssertNil(q.advance(automatic: false))
        q.repeatMode = .all
        XCTAssertEqual(q.advance(automatic: true), first)
        XCTAssertEqual(q.previous(), second)
        XCTAssertEqual(q.advance(automatic: false), first)
    }

    func testSingleEntryRepeatAndRemovingFinalOccurrence() {
        var q = PlaybackQueue()
        let only = q.append(trackID: UUID())
        XCTAssertNil(q.advance(automatic: true))
        q.repeatMode = .one
        XCTAssertEqual(q.advance(automatic: true), only)
        XCTAssertNil(q.previous())
        q.repeatMode = .all
        XCTAssertEqual(q.previous(), only)
        XCTAssertEqual(q.advance(automatic: false), only)
        q.remove(entryID: only.id)
        XCTAssertNil(q.currentIndex)
        XCTAssertTrue(q.entries.isEmpty)
    }

    func testBatchTrackRemovalSelectsSuccessorOrFallsBackToPredecessor() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        var q = PlaybackQueue()
        q.setTracks([a, b, a, c, d, b], startingAt: 2)
        let surviving = q.entries[3]
        q.removeTracks([a, b])
        XCTAssertEqual(q.entries.map(\.trackID), [c, d])
        XCTAssertEqual(q.current, surviving)
        let last = q.entries[1]
        q.select(entryID: last.id)
        q.remove(entryID: last.id)
        XCTAssertEqual(q.current, surviving)
        q.removeTracks([c, d])
        XCTAssertNil(q.current)
    }

    func testReorderDisjointOffsetsToTailPreservesSelectedDuplicateOccurrence() {
        let track = UUID()
        var q = PlaybackQueue()
        q.setTracks(Array(repeating: track, count: 5), startingAt: 3)
        let items = q.entries
        q.move(fromOffsets: IndexSet([1, 3]), toOffset: 5)
        XCTAssertEqual(q.entries, [items[0], items[2], items[4], items[1], items[3]])
        XCTAssertEqual(q.current, items[3])
        XCTAssertEqual(q.currentIndex, 4)
        q.move(fromOffsets: IndexSet([3, 4]), toOffset: 0)
        XCTAssertEqual(q.entries, [items[1], items[3], items[0], items[2], items[4]])
        XCTAssertEqual(q.currentIndex, 1)
        let snapshot = q
        q.move(fromOffsets: IndexSet([0, 7]), toOffset: 2)
        q.move(fromOffsets: IndexSet(), toOffset: 0)
        q.move(fromOffsets: IndexSet(integer: 0), toOffset: -1)
        q.move(fromOffsets: IndexSet(integer: 1), toOffset: 2)
        XCTAssertEqual(q, snapshot)
    }

    func testShuffleIsSeedableAndKeepsHistoryThenRestoresNaturalOrder() {
        var q = PlaybackQueue()
        q.setTracks((0..<14).map { _ in UUID() }, startingAt: 3)
        let initial = q.entries
        var second = q, firstRNG = Generator(state: 17), secondRNG = Generator(state: 17)
        q.setShuffle(true, using: &firstRNG)
        second.setShuffle(true, using: &secondRNG)
        XCTAssertEqual(q.entries, second.entries)
        XCTAssertEqual(q.entries.prefix(4), initial.prefix(4))
        XCTAssertEqual(Set(q.entries), Set(initial))
        let once = q
        q.setShuffle(true, using: &firstRNG)
        XCTAssertEqual(q, once)
        let chosen = q.entries[8]
        q.select(entryID: chosen.id)
        q.setShuffle(false)
        XCTAssertEqual(q.entries, initial)
        XCTAssertEqual(q.current, chosen)
    }

    func testEditsWhileShuffledSurviveRoundTripAndUnshuffle() throws {
        var q = PlaybackQueue()
        let tracks = (0..<8).map { _ in UUID() }
        q.setTracks(tracks + [tracks[0]], startingAt: 2)
        let initial = q.entries, anchor = initial[2]
        var rng = Generator(state: 93)
        q.setShuffle(true, using: &rng)
        let inserted = q.insertNext(trackID: UUID()), appended = q.append(trackID: UUID())
        q.removeTracks([tracks[0]]) // Remove both occurrences in either order.
        XCTAssertEqual(q.current, anchor)
        let data = try JSONEncoder().encode(q)
        var restored = try JSONDecoder().decode(PlaybackQueue.self, from: data)
        XCTAssertEqual(restored, q)
        restored.setShuffle(false)
        var expected = initial.filter { $0.trackID != tracks[0] }
        expected.insert(inserted, at: 2)
        expected.append(appended)
        XCTAssertEqual(restored.entries, expected)
        XCTAssertEqual(restored.current, anchor)
    }

    func testReorderWhileShuffledAnchorsMovedRowsAcrossUnshuffle() {
        var q = PlaybackQueue()
        q.setTracks((0..<10).map { _ in UUID() }, startingAt: 0)
        let original = q.entries
        var rng = Generator(state: 11)
        q.setShuffle(true, using: &rng)
        let moved = q.entries[4], anchor = q.entries[0]
        q.move(fromOffsets: IndexSet(integer: 4), toOffset: 0)
        XCTAssertEqual(q.entries.first, moved)
        XCTAssertEqual(q.current, anchor)
        q.setShuffle(false)
        XCTAssertEqual(q.entries, [moved] + original.filter { $0.id != moved.id })
        XCTAssertEqual(q.current, anchor)
    }

    func testCorruptSnapshotsAreRejectedWithoutSilentlyChangingIdentities() throws {
        var q = PlaybackQueue()
        q.setTracks([UUID(), UUID()], startingAt: 0)
        q.setShuffle(true)
        let data = try JSONEncoder().encode(q)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entryObjects = try XCTUnwrap(original["entries"] as? [[String: Any]])
        for edit in [
            ["currentIndex": 9] as [String: Any],
            ["currentIndex": NSNull()],
            ["entries": [entryObjects[0], entryObjects[0]]],
            ["unshuffledOrder": [entryObjects[0]["id"], entryObjects[0]["id"]].compactMap { $0 }]
        ] {
            let modified = original.merging(edit) { _, rhs in rhs }
            let broken = try JSONSerialization.data(withJSONObject: modified)
            XCTAssertThrowsError(try JSONDecoder().decode(PlaybackQueue.self, from: broken))
        }
    }
}
