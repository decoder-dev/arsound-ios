import Foundation
import XCTest
@testable import ArsoundCore

final class YandexPlaylistImportTests: XCTestCase {
    private let id = "00000000-0000-4000-8000-000000000001"
    private let legacy = "https://music.yandex.ru/users/test-listener/playlists/1031"

    func testCanonicalizesPublicRoutesAndDropsShareTags() throws {
        for prefix in ["", "lk."] {
            let path = "/playlists/\(prefix)\(id)"
            let clipboard = "  HTTPS://MUSIC.YANDEX.RU\(path)/?ref_id=11111111-2222-4333-8444-555555555555&utm_medium=copy_link\n"
            XCTAssertEqual(YandexPlaylistImport.canonicalURL(clipboard)?.absoluteString, "https://music.yandex.ru" + path)
        }
        XCTAssertEqual(YandexPlaylistImport.canonicalURL(legacy + "?utm_source=desktop")?.absoluteString, legacy)
        XCTAssertEqual(YandexPlaylistImport.canonicalURL("https://music.yandex.ru/album/42/")?.path, "/album/42")
    }

    func testRejectsWrongHostsRoutesCredentialsAndUnrecognizedQueries() throws {
        let path = "/playlists/" + id
        let host = "https://music.yandex.ru"
        let invalid = [
            "http://music.yandex.ru" + path, "//music.yandex.ru" + path,
            "https://music.yandex.ru.invalid" + path, "https://music.yandex.ru@invalid.example" + path,
            "https://test:secret@music.yandex.ru" + path, "https://music.yandex.ru:443" + path,
            "https://music.yandex.ru." + path, "https://music.yandex.ru%2F.invalid" + path,
            "https://music.yandex.ru\u{FF0F}anything.invalid" + path, host + "/users/a%2Fb/playlists/3",
            host + "/users/../playlists/3", host + "//playlists/" + id, host + "/playlists/not-a-uuid",
            host + "/users/test/playlists", host + "/users/test/collection", host + "/album/42/track/1",
            host + path + "?token=private", host + path + "?utm_medium=copy_link&access_token=hidden",
            host + path + "?ref_id=ok&ref_id=second", host + path + "?redirect=https://unrelated.invalid",
            host + path + "#access_token=hidden", host + "\\@invalid.example" + path,
            "https://ya.cc/short-link", "file:///tmp/playlist", host + "/playlists/lk.not-a-uuid"
        ]
        for value in invalid { XCTAssertNil(YandexPlaylistImport.canonicalURL(value), value) }
    }

    func testParsesBilingualTextAndDeduplicatesWithoutRemovingVersionsOrAccents() throws {
        let input = " Север  7\t —  Зёрна света\r\n\nСЕВЕР 7 - Зёрна света\nAster — Cafe\u{0301} - Étude\nAster – Cafe - Étude"
        let list = try YandexPlaylistImport.parse(input)
        XCTAssertEqual(list, [
            .init(artist: "Север 7", title: "Зёрна света"),
            .init(artist: "Aster", title: "Café - Étude"),
            .init(artist: "Aster", title: "Cafe - Étude")
        ])
        XCTAssertThrowsError(try YandexPlaylistImport.parse("A - B\r\n\r\nNo artist/title delimiter\r\nC - D")) {
            XCTAssertEqual($0 as? YandexImportError, .invalidLine(3))
        }
        XCTAssertThrowsError(try YandexPlaylistImport.parse("A - B\u{202E}spoof")) {
            XCTAssertEqual($0 as? YandexImportError, .invalidLine(1))
        }
    }

    func testInputLimitsFailExplicitlyAndAllowExactlyOneThousandRows() throws {
        let rows = (1...1_000).map { "Maker - Test \($0)" }.joined(separator: "\n")
        XCTAssertEqual(try YandexPlaylistImport.parse(rows).count, 1_000)
        XCTAssertThrowsError(try YandexPlaylistImport.parse(rows + "\nMaker - Test 1")) {
            XCTAssertEqual($0 as? YandexImportError, .tooManyTracks)
        }
        XCTAssertThrowsError(try YandexPlaylistImport.parse(String(repeating: " ", count: YandexPlaylistImport.maxTextBytes + 1))) {
            XCTAssertEqual($0 as? YandexImportError, .textTooLarge)
        }
        XCTAssertThrowsError(try YandexPlaylistImport.makeReference(title: " \n ", urlText: legacy)) {
            XCTAssertEqual($0 as? YandexImportError, .invalidTitle)
        }
    }

    func testExactLocalMatchesInSourceOrderAndAmbiguousRowsAreNotGuessed() throws {
        let first = Track(title: "Замер — тест", artist: "Группа  82", fileName: "one.wav")
        let second = Track(title: "Café", artist: "Other", fileName: "two.wav")
        let duplicate1 = Track(title: "Колесо 77", artist: "Блок 4", fileName: "three.wav")
        let duplicate2 = Track(title: "Колесо 77", artist: "Блок 4", fileName: "four.wav")
        let local = [second, duplicate1, first, duplicate2]
        let names = try YandexPlaylistImport.parse("""
        группа 82 — Замер — тест
        Other — Cafe
        Блок 4 — Колесо 77
        other — Café
        Other — Café (Live)
        """)
        let report = YandexPlaylistImport.match(names + [names[0]], library: local)
        XCTAssertEqual(report.matchedTrackIDs, [first.id, second.id])
        XCTAssertEqual(report.unmatched, [names[1], names[4]])
        XCTAssertEqual(report.ambiguous, [names[2]])
    }

    func testLinkOnlyIsAReferenceAndOldSnapshotsDoNotGainPlayableTracks() throws {
        let link = try YandexPlaylistImport.makeReference(title: "  Тестовая  ссылка ", urlText: legacy)
        XCTAssertEqual(link.title, "Тестовая ссылка")
        XCTAssertTrue(link.tracks.isEmpty)
        let oldJSON = """
        {"schemaVersion":1,"tracks":[],"playlists":[],"position":0,"bookmarks":[],
         "queue":{"entries":[],"repeatMode":"off","shuffleEnabled":false,"unshuffledOrder":[]}}
        """
        var old = try JSONDecoder().decode(LibrarySnapshot.self, from: Data(oldJSON.utf8))
        XCTAssertNil(old.yandexReferences)
        old.yandexReferences = [link]
        let decoded = try JSONDecoder().decode(LibrarySnapshot.self, from: JSONEncoder().encode(old))
        XCTAssertEqual(decoded.yandexReferences, [link])
        XCTAssertTrue(decoded.tracks.isEmpty)
        XCTAssertTrue(decoded.playlists.isEmpty)
    }

    func testRepositoryRejectsTamperedReferencesWithoutReplacingGoodFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = LibraryRepository(root: folder)
        let good = try YandexPlaylistImport.makeReference(title: "Test", urlText: legacy, trackText: "Artist — Example")
        let clean = LibrarySnapshot(yandexReferences: [good])
        try await repo.save(clean)
        let tampered = YandexPlaylistReference(title: "Bad", url: try XCTUnwrap(URL(string: legacy + "?access_token=private")))
        for invalid in [[tampered], [good, good],
                        [YandexPlaylistReference(title: "Duplicate rows", url: good.url, tracks: good.tracks + good.tracks)]] {
            do {
                try await repo.save(LibrarySnapshot(yandexReferences: invalid))
                XCTFail("Untrusted or duplicate data must not replace the good snapshot.")
            } catch let error as LibraryRepositoryError {
                XCTAssertEqual(error, .inconsistentSnapshot)
            }
        }
        let disk = try await repo.load()
        XCTAssertEqual(disk, clean)
    }
}
