import Foundation
import XCTest
@testable import ArsoundCore

final class YandexTrackListFileImportTests: XCTestCase {
    private func parse(_ text: String, _ ext: String) throws -> [YandexTrackReference] {
        try YandexTrackListFileImport.parse(data: Data(text.utf8), fileExtension: ext)
    }

    private func fails(_ text: String, _ ext: String, _ error: YandexTrackListFileError, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try parse(text, ext), file: file, line: line) {
            XCTAssertEqual($0 as? YandexTrackListFileError, error, file: file, line: line)
        }
    }

    func testSoundiizHeaderOrderQuotesAndDiscardedColumns() throws {
        let csv = """
        title,artist,album,isrc,platform,trackId,duration,addedDate,addedBy,url
        "A comma, a ""quote"" — live","Lab — Zero",Dummy,,Source,10,120,2020-01-02,Private Author,https://never-access.invalid/a
        Next,Lab,Other,,Source,11,100,2020-01-03,Private Author,https://never-access.invalid/b
        """
        let entries = try parse(csv, "CSV")
        XCTAssertEqual(entries, [
            .init(artist: "Lab — Zero", title: "A comma, a \"quote\" — live"),
            .init(artist: "Lab", title: "Next")
        ])
        let saved = try YandexPlaylistImport.makeReference(title: " Demo ", urlText: "https://music.yandex.ru/album/42", tracks: entries)
        XCTAssertEqual(saved.tracks, entries, "Spaced em dashes in the artist are data, not a separator.")
        XCTAssertTrue(YandexPlaylistImport.isCanonicalReference(saved))
        let encoded = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        XCTAssertFalse(encoded.contains("never-access"))
        XCTAssertFalse(encoded.contains("Private Author"))
        XCTAssertFalse(encoded.contains("2020-01"))
    }

    func testSemicolonBOMRussianAliasesMultilineAndOrder() throws {
        let csv = "\u{FEFF}\r\nНазвание трека;ИСПОЛНИТЕЛЬ;Альбом\r\n\"Ночь; первая\";\"Семь\r\n морей\";X\r\nНочь;Север;Y\r\n"
        XCTAssertEqual(try parse(csv, ".csv"), [
            .init(artist: "Семь морей", title: "Ночь; первая"),
            .init(artist: "Север", title: "Ночь")
        ])
    }

    func testTSVIgnoresExtraDataAndDoesNotSplitPunctuation() throws {
        let tsv = "platform\ttrack_name\tartist_names\tlink\nX\t\"Two\tparts — demo\"\t\"Lab, One - II\"\tany\n"
        XCTAssertEqual(try parse(tsv, ".TSV"), [.init(artist: "Lab, One - II", title: "Two parts — demo")])
    }

    func testCSVHeaderRequiresOneUnambiguousArtistAndTitle() {
        for text in ["artist,title,track_name\nA,B,C", "artist,artist_name,title\nA,B,C",
                     "title,url\nB,U", "A,B\nC,D", "album,title\nA,B", "artist,title,extra;artist;title;extra\nA,B,C;D;E;F"] {
            fails(text, "csv", .invalidHeader)
        }
    }

    func testDelimitedReportsPhysicalStartOfBadRowsWithoutPartialImport() {
        fails("artist,title\r\n\"First\r\n Artist\",OK\r\nB,T,extra", "csv", .malformedRow(4))
        fails("artist,title\r\nA,\"unterminated", "csv", .malformedRow(2))
        fails("artist,title\n\"A\"x,Title", "csv", .malformedRow(2))
        fails("artist,title\nA,B\"C", "csv", .malformedRow(2))
        fails("artist,title\nA,", "csv", .malformedRow(2))
        fails("artist,title\nA,Title\n,  ", "csv", .malformedRow(3))
        fails("artist\ttitle\nwrong width", "tsv", .malformedRow(2))
    }

    func testExplicitJSONWithReorderedKeysEscapesAndUnicodeDedup() throws {
        let json = #"{"tracks":[{"title":"Ёж \u2014 \"зима\"","artist":"Lab — Zero"},{"artist":"LAB — ZERO","title":"Ёж — \"зима\""},{"title":"Еж — \"зима\"","artist":"Lab — Zero"},{"artist":"Tiny","title":"\ud83c\udf31"}]}"#
        XCTAssertEqual(try parse(json, "json"), [
            .init(artist: "Lab — Zero", title: "Ёж — \"зима\""),
            .init(artist: "Lab — Zero", title: "Еж — \"зима\""),
            .init(artist: "Tiny", title: "🌱")
        ])
        XCTAssertEqual(try parse(#"[{"artist":"A","title":"One - Two"}]"#, "json"), [.init(artist: "A", title: "One - Two")])
    }

    func testJSONRejectsUnknownNestedOrRepeatedKeysAndTrailingContent() {
        fails(#"{"plays":[{"artist":"A","title":"B"}]}"#, "json", .invalidJSON)
        fails(#"{"tracks":[],"other":{"artist":"A","title":"B"}}"#, "json", .invalidJSON)
        fails(#"[{"artist":"A","artist":"B"}]"#, "json", .malformedRow(1))
        fails(#"[{"artist":"A","title":"B","other":"unknown"}]"#, "json", .malformedRow(1))
        fails(#"[{"artist":"A","title":"B"},{}]"#, "json", .invalidJSON)
        fails(#"[{"artist":{"name":"A"},"title":"B"}]"#, "json", .invalidJSON)
        fails(#"[{"artist":"A","title":"\q"}]"#, "json", .invalidJSON)
        fails(#"[{"artist":"A","title":"B"}] false"#, "json", .invalidJSON)
    }

    func testTextUsesSameMatcherAndDoesNotDropInvalidRows() throws {
        XCTAssertEqual(try parse("\u{FEFF} Maker — Cafe\u{301}\nmaker - Café\nMaker — Cafe", "txt"), [
            .init(artist: "Maker", title: "Café"), .init(artist: "Maker", title: "Cafe")
        ])
        fails("Maker — Good\r\n\r\nno delimiter", "TXT", .malformedRow(3))
        fails("artist,title\nA,one\u{202E}spoof", "csv", .malformedRow(2))
        fails(#"[{"artist":"","title":"B"}]"#, "json", .malformedRow(1))
    }

    func testRejectsEmptyUnknownBinaryOrOversizedInputBeforeImport() {
        for ext in ["csv", "tsv", "json", "txt"] { fails("\u{FEFF}\r\n ", ext, .empty) }
        fails("title,artist\n", "csv", .empty)
        fails("[]", "json", .empty)
        fails("{\"tracks\":[]}", "json", .empty)
        fails("anything", "zip", .unsupportedFormat)
        for data in [Data([0xC0, 0xAF]), Data([0x41, 0, 0x42])] {
            XCTAssertThrowsError(try YandexTrackListFileImport.parse(data: data, fileExtension: "txt")) {
                XCTAssertEqual($0 as? YandexTrackListFileError, .invalidEncoding)
            }
        }
        let huge = Data(repeating: 0x20, count: YandexTrackListFileImport.maxFileBytes + 1)
        XCTAssertThrowsError(try YandexTrackListFileImport.parse(data: huge, fileExtension: "json")) {
            XCTAssertEqual($0 as? YandexTrackListFileError, .fileTooLarge)
        }
    }

    func testRowAndMetadataBoundsApplyBeforeDedupAcrossFormats() throws {
        let max = YandexPlaylistImport.maxTracks
        let valid = "artist,title\n" + (0..<max).map { "Maker,Test \($0)" }.joined(separator: "\n")
        XCTAssertEqual(try parse(valid, "csv").count, max)
        fails(valid + "\nMaker,Test 1", "csv", .tooManyTracks)
        let one = #"{"artist":"A","title":"B"}"#
        fails("[" + Array(repeating: one, count: max + 1).joined(separator: ",") + "]", "json", .tooManyTracks)
        let expensive = "Maker," + String(repeating: "a", count: 300)
        fails("artist,title\n" + Array(repeating: expensive, count: max).joined(separator: "\n"), "csv", .metadataTooLarge)
        fails("artist,title\nA," + String(repeating: "a", count: 513), "csv", .malformedRow(2))
    }

    func testTypedReferenceSharesValidationAndKeepsFieldBoundaries() throws {
        let ref = try YandexPlaylistImport.makeReference(title: "  List ", urlText: "https://music.yandex.ru/album/1", tracks: [
            .init(artist: " One — Two ", title: " Three - Four "),
            .init(artist: "ONE — TWO", title: "three - four"),
            .init(artist: "One", title: "Two — Three - Four")
        ])
        XCTAssertEqual(ref.tracks, [
            .init(artist: "One — Two", title: "Three - Four"),
            .init(artist: "One", title: "Two — Three - Four")
        ])
        XCTAssertTrue(YandexPlaylistImport.isCanonicalReference(ref))
        XCTAssertThrowsError(try YandexPlaylistImport.makeReference(title: "X", urlText: ref.url.absoluteString, tracks: [
            .init(artist: "A", title: "B"), .init(artist: "\t", title: "No artist")
        ])) {
            XCTAssertEqual($0 as? YandexImportError, .invalidLine(2))
        }
    }
}
