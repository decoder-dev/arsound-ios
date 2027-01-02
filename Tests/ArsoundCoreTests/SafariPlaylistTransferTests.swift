import Foundation
import XCTest
@testable import ArsoundCore

final class SafariPlaylistTransferTests: XCTestCase {
    let source = "https://music.yandex.ru/playlists/lk.11111111-1111-4111-8111-111111111111"

    func testReviewedMetadataRoundTripsWithoutArtistTitleDelimiterLoss() throws {
        let ref = try YandexPlaylistImport.makeReference(title: "Мой список", urlText: source,
            tracks: [.init(artist: "Artist — Band", title: "Track — Remix")])
        let decoded = try SafariPlaylistTransfer.decode(SafariPlaylistTransfer.encode(ref))
        XCTAssertEqual(decoded.title, ref.title)
        XCTAssertEqual(decoded.url, ref.url)
        XCTAssertEqual(decoded.tracks, ref.tracks)
    }

    func testOnlyCanonicalURLAndNonemptyMetadataAccepted() {
        for url in ["https://evil.example/playlist", source + "?ref_id=secret", source + "#private"] {
            let input = SafariPlaylistTransfer.prefix + "{\"url\":\"\(url)\",\"title\":\"Fixture\",\"tracks\":[{\"artist\":\"A\",\"title\":\"B\"}]}"
            XCTAssertThrowsError(try SafariPlaylistTransfer.decode(input))
        }
        XCTAssertThrowsError(try SafariPlaylistTransfer.decodeJSON("{\"url\":\"\(source)\",\"title\":\"Fixture\",\"tracks\":[]}"))
        XCTAssertThrowsError(try SafariPlaylistTransfer.decode("not a transfer"))
    }

    func testRejectsOversize() {
        XCTAssertThrowsError(try SafariPlaylistTransfer.decodeJSON(String(repeating: "a", count: SafariPlaylistTransfer.maxBytes + 1)))
    }
}
