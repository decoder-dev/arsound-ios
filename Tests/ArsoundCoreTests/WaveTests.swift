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

    private func local(_ title: String, _ artist: String, _ album: String? = nil,
                       added: TimeInterval, duration: Double = 180, favorite: Bool = false) -> Track {
        Track(title: title, artist: artist, album: album, duration: duration, fileName: "sample.wav",
              addedAt: now.addingTimeInterval(added), isFavorite: favorite)
    }

    func testSavedLikesRequireOptInCanonicalLikedLinkAndPastedRows() throws {
        let uuid = "11111111-2222-3333-4444-555555555555"
        let base = "https://music.yandex.ru/playlists/"
        let liked = try YandexPlaylistImport.makeReference(title: "List", urlText: base + "lk." + uuid,
                                                            trackText: "Синтез — Маяк")
        let empty = try YandexPlaylistImport.makeReference(title: "Link only", urlText: base + "lk." + uuid)
        // The title alone, even an exact translation, must not turn a normal playlist into likes.
        let other = try YandexPlaylistImport.makeReference(title: "Мне нравится", urlText: base + uuid,
                                                            trackText: "Other — Ordinary")
        let fake = YandexPlaylistReference(title: "Wrong host",
                        url: try XCTUnwrap(URL(string: "https://example.invalid/playlists/lk." + uuid)),
                        tracks: other.tracks)
        let sources = [empty, other, fake, liked]
        var state = WaveState()
        XCTAssertTrue(state.likedSeeds(from: sources).isEmpty)
        state.includesImportedLikes = true
        XCTAssertEqual(state.likedSeeds(from: sources), liked.tracks)
        let enabled = try JSONEncoder().encode(state)
        XCTAssertTrue(try JSONDecoder().decode(WaveState.self, from: enabled).includesImportedLikes)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: enabled) as? [String: Any])
        let oldFields = fields.filter { ["records", "excluded", "learnsFromListening"].contains($0.key) }
        let legacy = try JSONSerialization.data(withJSONObject: oldFields)
        XCTAssertFalse(try JSONDecoder().decode(WaveState.self, from: legacy).includesImportedLikes)
        state.includesImportedLikes = false
        XCTAssertTrue(state.likedSeeds(from: sources).isEmpty)
    }

    func testLikedRowsRankLocalRecordingAlbumAndArtistWithoutMutatingFavorites() {
        let exact = local("Первый свет", "Зёрна", "Север", added: 1)
        let sameAlbum = local("Утро", "Зёрна", "Север", added: 2)
        let sameArtist = local("Осень", "Зёрна", "Юг", added: 3)
        let stranger = local("Первый свет", "Зерна", "Север", added: 4)
        let tracks = [stranger, sameArtist, sameAlbum, exact]
        let likes = [YandexTrackReference(artist: " ЗЁРНА ", title: "первый   свет")]
        let wave = WaveState()
        XCTAssertEqual(wave.recommendations(tracks: tracks, now: now, likedReferences: likes),
                       [exact, sameAlbum, sameArtist, stranger])
        XCTAssertEqual(wave.recommendations(tracks: tracks, now: now, likedReferences: likes + likes),
                       [exact, sameAlbum, sameArtist, stranger])
        XCTAssertEqual(wave.recommendations(tracks: tracks, now: now, likedReferences: []),
                       wave.recommendations(tracks: tracks, now: now))
        XCTAssertEqual(wave.recommendations(tracks: tracks, now: now), tracks)
        XCTAssertFalse(tracks.contains(where: \.isFavorite))
        XCTAssertTrue(wave.records.isEmpty)
    }

    func testArtistFromUnmatchedLikesDoesNotCreateOrGuessARecording() {
        let other = local("Title from the list", "Someone else", added: 5)
        let byArtist = local("Different title", "Artist", added: 1)
        let likes = [YandexTrackReference(artist: "Artist", title: "Title from the list")]
        XCTAssertEqual(WaveState().recommendations(tracks: [other, byArtist], now: now, likedReferences: likes),
                       [byArtist, other])
        XCTAssertTrue(WaveState().recommendations(tracks: [], now: now, likedReferences: likes).isEmpty)
    }

    func testAlbumAffinityFromFavoriteOrQualifiedListenRequiresSameArtist() {
        for favorite in [false, true] {
            let origin = local("A", "Aster", "Home", added: 1, favorite: favorite)
            let neighbor = local("B", "Aster", "Home", added: 2)
            let otherRelease = local("C", "Aster", "Away", added: 3)
            let genericAlbumTitle = local("D", "Else", "Home", added: 4)
            var wave = WaveState()
            if !favorite { wave.recordHeard(origin.id, at: now) }
            XCTAssertEqual(wave.recommendations(tracks: [genericAlbumTitle, otherRelease, neighbor, origin],
                                                now: now, omitting: [origin.id]),
                           [neighbor, otherRelease, genericAlbumTitle])
        }
    }

    func testAmbiguousLikesCannotSelectAlbumOrCollapseDifferentVersions() {
        let studio = local("Rain", "Branch", "Blue", added: 1)
        let duplicate = local(" rain ", "BRANCH", " blue ", added: 0)
        let tour = local("Rain", "Branch", "Tour", added: 2)
        let extended = local("Rain", "Branch", "Blue", added: 3, duration: 240)
        let neighbor = local("Snow", "Branch", "Blue", added: 4)
        let other = local("Dawn", "Branch", "Other", added: 5)
        let set = [studio, duplicate, tour, extended, neighbor, other]
        let likes = [YandexTrackReference(artist: "Branch", title: "Rain")]
        XCTAssertEqual(WaveState().recommendations(tracks: set, now: now, likedReferences: likes),
                       [other, neighbor, extended, tour, studio])
    }

    func testLikedMetadataNeverOverridesOmissionExclusionOrCooldownAndExplicitSeedWins() {
        let loved = local("Liked", "Tide", "A", added: 4)
        let copy = local("Liked", "Tide", "A", added: 3)
        let seed = local("Seed", "Earth", "Planet", added: 1)
        let neighbor = local("Orbit", "Earth", "Planet", added: 2)
        let tracks = [loved, copy, seed, neighbor]
        let liked = [YandexTrackReference(artist: "Tide", title: "Liked")]
        var wave = WaveState()
        func rank(_ seed: UUID? = nil, omit: Set<UUID> = []) -> [Track] {
            wave.recommendations(tracks: tracks, seed: seed, now: now, omitting: omit, likedReferences: liked)
        }
        XCTAssertEqual(rank(seed.id), [seed, neighbor, loved])
        XCTAssertEqual(rank(loved.id, omit: [copy.id]), [neighbor, seed])
        wave.recordEarlySkip(copy.id, at: now)
        XCTAssertEqual(rank(), [neighbor, seed])
        XCTAssertEqual(rank(loved.id).first, loved)
        wave.excluded.insert(copy.id)
        XCTAssertEqual(rank(loved.id), [neighbor, seed])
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
