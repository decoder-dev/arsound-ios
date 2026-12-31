import Foundation
import XCTest
@testable import ArsoundCore

final class LyricsBookmarkTests: XCTestCase {
    func testFileDecodingAcceptsOnlyValidUTF8OrExplicitUTF16() throws {
        let expected = "Sample №2 🎧"
        let utf8 = Data(expected.utf8)
        XCTAssertEqual(try LyricsDocument.decodeFile(utf8), expected)
        XCTAssertEqual(try LyricsDocument.decodeFile(Data([0xEF, 0xBB, 0xBF]) + utf8), expected)
        for little in [true, false] {
            var bytes = Data(little ? [0xFF, 0xFE] : [0xFE, 0xFF])
            for unit in expected.utf16 {
                let hi = UInt8(unit >> 8), lo = UInt8(unit & 0xFF)
                bytes.append(contentsOf: little ? [lo, hi] : [hi, lo])
            }
            XCTAssertEqual(try LyricsDocument.decodeFile(bytes), expected)
        }
        for bytes: [UInt8] in [[0xC0, 0x80], [0xFF, 0xFE, 0xAA], [0xFF, 0xFE, 0x00, 0xD8],
                               [0xFE, 0xFF, 0xDC, 0x00], [0, 0, 0xFE, 0xFF, 0, 0, 0, 65]] {
            XCTAssertThrowsError(try LyricsDocument.decodeFile(Data(bytes))) {
                XCTAssertEqual($0 as? LyricsDocument.ParseError, .unsupportedEncoding)
            }
        }
        XCTAssertThrowsError(try LyricsDocument.decodeFile(Data(repeating: 65, count: LyricsDocument.maximumBytes + 1))) {
            XCTAssertEqual($0 as? LyricsDocument.ParseError, .tooLarge)
        }
    }

    func testPlainTextPreservesParagraphsAndUnrecognizedTags() throws {
        let doc = try LyricsDocument(parsing: "\u{FEFF}Sample A\r\n\r\n[not timed] Sample B\rSample C")
        XCTAssertEqual(doc.plainText, "Sample A\n\n[not timed] Sample B\nSample C")
        XCTAssertTrue(doc.cues.isEmpty)
        XCTAssertNil(doc.activeRange(at: 10))
    }

    func testRepeatedAndUnsortedTimestampsKeepOriginalOrderOnTies() throws {
        let doc = try LyricsDocument(parsing: """
        [ar:Example]
        [00:12.250][00:02]Sample A
        [00:02.0]Sample B
        [00:05:04]Sample C
        [00:08.1]
        """)
        XCTAssertEqual(doc.cues.map(\.milliseconds), [2_000, 2_000, 5_040, 8_100, 12_250])
        XCTAssertEqual(doc.cues.map(\.text), ["Sample A", "Sample B", "Sample C", "", "Sample A"])
        XCTAssertEqual(doc.cues.map(\.id), [1, 2, 3, 4, 0])
        XCTAssertNil(doc.activeRange(at: 1.999))
        XCTAssertEqual(doc.activeRange(at: 2), 0..<2)
        XCTAssertEqual(doc.activeRange(at: 5.039), 0..<2)
        XCTAssertEqual(doc.activeRange(at: 5.04), 2..<3)
        XCTAssertEqual(doc.activeRange(at: 8.1), 3..<4)
        XCTAssertEqual(doc.activeRange(at: 1e15), 4..<5)
        XCTAssertEqual(doc.activeRange(at: 2), 0..<2) // backward seek
    }

    func testGlobalOffsetsAreAppliedOnceAndSaturateAtZero() throws {
        let doc = try LyricsDocument(parsing: """
        [offset:-500]
        [00:00.001]Sample A
        [00:00.150]Sample B
        [00:01.001]Sample C
        [OFFSET:+150]
        [offset:999999999999999999999]
        """)
        XCTAssertEqual(doc.cues.map(\.milliseconds), [0, 0, 851])
        XCTAssertEqual(doc.activeRange(at: 0), 0..<2)
        XCTAssertEqual(doc.activeRange(at: 0.851), 2..<3)
        let delayed = try LyricsDocument(parsing: "[00:00.001]Sample\n[offset:-1000]")
        XCTAssertEqual(delayed.cues.first?.time, 1.001)
        XCTAssertNil(delayed.activeRange(at: 1.0009999))
        XCTAssertEqual(delayed.activeRange(at: 1.001), 0..<1)
    }

    func testInvalidTimestampsAndInvalidSeekAreNotAccepted() throws {
        let lines = ["00:60", "00:99.1", "00:01.", "00:01.1234", "-1:23", "1441:00",
                     "10:1", "∞:00", "99", "2:03.+1", "00:00x", "00:00:ab"]
        let doc = try LyricsDocument(parsing: lines.map { "[\($0)]Example" }.joined(separator: "\n"))
        XCTAssertTrue(doc.cues.isEmpty)
        let valid = try LyricsDocument(parsing: "[00:00.0]Sample")
        for value in [-1, Double.nan, Double.infinity, -Double.infinity] {
            XCTAssertNil(valid.activeRange(at: value))
        }
    }

    func testParserRejectsInputExceedingResourceLimitsAndBinaryData() throws {
        let cases: [(String, LyricsDocument.ParseError)] = [
            (String(repeating: "A", count: LyricsDocument.maximumBytes + 1), .tooLarge),
            (String(repeating: "\n", count: LyricsDocument.maximumLines), .tooManyLines),
            (String(repeating: "[00:00]", count: LyricsDocument.maximumCues + 1) + "Cue", .tooManyCues),
            ("[00:00]" + String(repeating: "A", count: LyricsDocument.maximumCueTextBytes + 1), .cueTooLong),
            ("Text\u{0000}Bytes", .unsupportedText)
        ]
        for (text, reason) in cases {
            XCTAssertThrowsError(try LyricsDocument(parsing: text)) {
                XCTAssertEqual($0 as? LyricsDocument.ParseError, reason)
            }
        }
        let limit = try LyricsDocument(parsing: String(repeating: "[00:00]", count: LyricsDocument.maximumCues) + "Cue")
        XCTAssertEqual(limit.activeRange(at: 0), 0..<LyricsDocument.maximumCues)
    }

    func testPublicSoundCloudPermalinkShapes() {
        for string in ["https://soundcloud.com/sample-creator/demo-123", "https://WWW.SOUNDCLOUD.COM/A_B/C-D",
                       "https://soundcloud.com/user-42/sets/favorite-mix"] {
            XCTAssertTrue(SoundCloudBookmark.isValidURL(URL(string: string)!), string)
        }
    }

    func testOnlyExactAuthoritiesAndCleanPublicPathsAreAccepted() {
        let bad = [
            "http://soundcloud.com/artist/track", "file:///artist/track",
            "https://a.soundcloud.com/x/y", "https://soundcloud.com.example.org/user/track",
            "https://soundcloud.com./user/track", "https://soundcloud.com:443/x/y",
            "https://soundcloud.com:/x/y", "https://user@soundcloud.com/x/y",
            "https://user:password@soundcloud.com/x/y", "https://soundcloud.com@example.org/x/y",
            "https://%73oundcloud.com/x/y", "https://on.soundcloud.com/a/b",
            "https://soundcloud.com/user", "https://soundcloud.com/user/track/",
            "https://soundcloud.com//track", "https://soundcloud.com/x//track",
            "https://soundcloud.com/artist/.", "https://soundcloud.com/user/../track",
            "https://soundcloud.com/artist/a%2Fb", "https://soundcloud.com/artist/%2E%2E",
            "https://soundcloud.com/user/track?secret_token=s-sample",
            "https://soundcloud.com/user/track?", "https://soundcloud.com/user/track#",
            "https://soundcloud.com/user/track#section", "https://soundcloud.com/user/s-private",
            "https://soundcloud.com/user/track/s-private", "https://soundcloud.com/user/sets/s-private",
            "https://soundcloud.com/user/sets/set/extra", "https://soundcloud.com/discover/sets",
            "https://soundcloud.com/artist/likes", "https://soundcloud.com/artist/sets",
            "https://soundcloud.com/artist/-", "https://soundcloud.com/artist/" + String(repeating: "a", count: 129)
        ]
        for string in bad {
            guard let url = URL(string: string) else { continue } // Foundation also rejects some inputs.
            XCTAssertFalse(SoundCloudBookmark.isValidURL(url), string)
        }
        let relative = URL(string: "track", relativeTo: URL(string: "https://soundcloud.com/creator/")!)!
        XCTAssertFalse(SoundCloudBookmark.isValidURL(relative))
    }
}
