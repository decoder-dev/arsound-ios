import Foundation
import XCTest
@testable import ArsoundCore

final class YandexPublicPlaylistMetadataTests: XCTestCase {
    let url = URL(string: "https://music.yandex.ru/playlists/lk.11111111-1111-4111-8111-111111111111")!
    private func page(_ json: String) -> Data {
        Data("<html><script type='application/ld+json'>\(json)</script></html>".utf8)
    }
    private var records: String {
        """
        {"@type":"MusicRecording","name":"Fixture — Part II","byArtist":{"name":"Artist A"}},
        {"@type":"MusicRecording","name":"Другой трек","byArtist":[{"name":"Артист Б"},{"name":"Artist C"}]}
        """
    }
    private func playlist(count: String = "2", tracks: String? = nil, extras: String = "") -> String {
        """
        {"@context":"https://schema.org","@type":"MusicPlaylist","name":"Мой список",
        "numTracks":\(count),"track":[\(tracks ?? records)]\(extras)}
        """
    }
    func testOrderedCompletePublicList() throws {
        let ref = try YandexPublicPlaylistMetadata.parse(page(playlist()), url: url)
        XCTAssertEqual(ref.title, "Мой список")
        XCTAssertEqual(ref.url, url)
        XCTAssertEqual(ref.tracks, [.init(artist: "Artist A", title: "Fixture — Part II"),
                                    .init(artist: "Артист Б, Artist C", title: "Другой трек")])
        XCTAssertTrue(YandexPlaylistImport.isCanonicalReference(ref))
    }
    func testNestedGraphAndItemList() throws {
        let json = """
        {"@context":"https://schema.org","@graph":[{"@type":"MusicPlaylist","name":"Fixture",
          "track":{"@type":"ItemList","numberOfItems":1,"itemListElement":[
            {"@type":"ListItem","position":1,"item":{"@type":"MusicRecording","name":"First","byArtist":{"name":"Artist"}}}
          ]}}]}
        """
        let ref = try YandexPublicPlaylistMetadata.parse(page(json), url: url)
        XCTAssertEqual(ref.tracks, [.init(artist: "Artist", title: "First")])
    }
    func testIncompleteAndInvalidCountNeverSilentlyImported() {
        for count in ["3","1","true","2.5","null","0"] {
            XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(page(playlist(count: count)), url: url)) {
                XCTAssertEqual($0 as? YandexPublicMetadataError, .incompleteList)
            }
        }
        let noCount = playlist().replacingOccurrences(of: "\"numTracks\":2,", with: "")
        XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(page(noCount), url: url))
    }
    func testRejectsWrongCollectionAndUntrustedURL() {
        XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(page(playlist(extras: ",\"url\":\"https://music.yandex.ru/album/1\"")), url: url)) {
            XCTAssertEqual($0 as? YandexPublicMetadataError, .noPublicList)
        }
        XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(page(playlist()), url: URL(string: "https://example.com/p")!)) {
            XCTAssertEqual($0 as? YandexPublicMetadataError, .invalidResponse)
        }
    }
    func testRejectsAmbiguousAndMalformedTrack() {
        XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(page("[\(playlist()),\(playlist())]"), url: url)) {
            XCTAssertEqual($0 as? YandexPublicMetadataError, .invalidList)
        }
        XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(page(playlist(count: "1", tracks: #"{"@type":"MusicRecording","name":"No artist"}"#)), url: url)) {
            XCTAssertEqual($0 as? YandexPublicMetadataError, .invalidList)
        }
    }
    func testActualRegionalBlockShapeAndNoScriptExecution() {
        let denial = Data("<h1 class=\"BlockPage_title\">Яндекс Музыка\nнедоступна в вашем регионе</h1>".utf8)
        XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(denial, url: url)) {
            XCTAssertEqual($0 as? YandexPublicMetadataError, .regionUnavailable)
        }
        let hidden = Data("<script type='application/json'>\(playlist())</script>".utf8)
        XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(hidden, url: url)) {
            XCTAssertEqual($0 as? YandexPublicMetadataError, .noPublicList)
        }
        let fakeType = Data("<script data-type='application/ld+json'>\(playlist())</script>".utf8)
        XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(fakeType, url: url))
    }
    func testLargePageIgnoresUnrelatedStateAndReadsCompleteMetadata() throws {
        let huge = "<script type='application/json'>{\"ignored\":\""
            + String(repeating: "a", count: 10 * 1024 * 1024) + "\"}</script>"
        let markup = Data((huge + String(decoding: page(playlist()), as: UTF8.self)).utf8)
        XCTAssertGreaterThan(markup.count, 4 * 1024 * 1024)
        let result = try YandexPublicPlaylistMetadata.parse(markup, url: url)
        XCTAssertEqual(result.title, "Мой список")
        XCTAssertEqual(result.tracks.count, 2)
    }

    func testLargePageWithoutPublicMetadataStillRejectsPrivateState() {
        let huge = "<script type='application/json'>" + String(repeating: " ", count: 5 * 1024 * 1024)
            + playlist() + "</script>"
        XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(Data(huge.utf8), url: url)) {
            XCTAssertEqual($0 as? YandexPublicMetadataError, .noPublicList)
        }
    }

    func testLargeStandardMetadataIsBoundedSeparately() {
        let body = String(repeating: " ", count: YandexPublicPlaylistMetadata.maxStructuredBytes + 1)
        let huge = page(body + playlist())
        XCTAssertLessThan(huge.count, YandexPublicPlaylistMetadata.maxResponseBytes)
        XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(huge, url: url)) {
            XCTAssertEqual($0 as? YandexPublicMetadataError, .responseTooLarge)
        }
    }

    func testRejectsOversize() {
        let data = Data(repeating: 0, count: YandexPublicPlaylistMetadata.maxResponseBytes + 1)
        XCTAssertThrowsError(try YandexPublicPlaylistMetadata.parse(data, url: url)) {
            XCTAssertEqual($0 as? YandexPublicMetadataError, .responseTooLarge)
        }
    }
}
