import Foundation
import XCTest
@testable import ArsoundCore

final class ProviderPlaybackRouteTests: XCTestCase {
    func testCanonicalAudiusTrackUsesOfficialFixedEmbedWithoutAutoplay() throws {
        let page = try XCTUnwrap(URL(string: "https://audius.co/fixture-maker_1/quiet-fixture"))
        let route = try XCTUnwrap(ProviderPlaybackRoute(source: .audius, pageURL: page))
        XCTAssertEqual(route.source, .audius)
        XCTAssertEqual(route.originalPage, page)
        let player = try XCTUnwrap(route.embeddedPlayerURL)
        XCTAssertEqual(player.absoluteString,
                       "https://audius.co/embed/track/fixture-maker_1/quiet-fixture?flavor=card")
        let parts = try XCTUnwrap(URLComponents(url: player, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "https")
        XCTAssertEqual(parts.host, "audius.co")
        XCTAssertNil(parts.user)
        XCTAssertNil(parts.password)
        XCTAssertNil(parts.fragment)
        XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "flavor", value: "card")])
    }

    func testCanonicalUnicodeSlugIsRebuiltWithoutDoubleEncodingOrLoss() throws {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "audius.co"
        parts.path = "/fixture_maker/Ёж и Звёзды"
        let page = try XCTUnwrap(parts.url)
        let route = try XCTUnwrap(ProviderPlaybackRoute(source: .audius, pageURL: page))
        let player = try XCTUnwrap(route.embeddedPlayerURL)
        XCTAssertEqual(route.originalPage, page)
        XCTAssertEqual(URLComponents(url: player, resolvingAgainstBaseURL: false)?.path,
                       "/embed/track/fixture_maker/Ёж и Звёзды")
        XCTAssertFalse(player.absoluteString.contains("%25D0"))
    }

    func testJamendoUsesCanonicalPageOnlyAndNoUnverifiedEmbed() throws {
        for host in ["www.jamendo.com", "jamendo.com"] {
            let page = try XCTUnwrap(URL(string: "https://" + host + "/track/1234"))
            let route = try XCTUnwrap(ProviderPlaybackRoute(source: .jamendo, pageURL: page))
            XCTAssertEqual(route.source, .jamendo)
            XCTAssertEqual(route.originalPage, page)
            XCTAssertNil(route.embeddedPlayerURL)
            XCTAssertNil(ProviderPlaybackRoute(source: .audius, pageURL: page))
        }
        let audioPage = try XCTUnwrap(URL(string: "https://audius.co/fixture/quiet"))
        XCTAssertNil(ProviderPlaybackRoute(source: .jamendo, pageURL: audioPage))
    }

    func testRejectsUnexpectedAuthoritiesAndTrackingOrCredentials() {
        let invalid = [
            "http://audius.co/fixture/track",
            "https://audius.co.invalid/fixture/track",
            "https://audius.co@invalid.example/fixture/track",
            "https://user:password@audius.co/fixture/track",
            "https://audius.co:443/fixture/track",
            "https://audius.co./fixture/track",
            "https://audius.co/fixture/track?ref=anything",
            "https://audius.co/fixture/track?autoplay=1",
            "https://audius.co/fixture/track#section",
            "https://audius.co/fixture/track?",
            "https://api.audius.co/v1/tracks",
            "https://media.audius.co/fixture/track",
            "file:///fixture/track"
        ]
        for value in invalid {
            if let url = URL(string: value) {
                XCTAssertNil(ProviderPlaybackRoute(source: .audius, pageURL: url), value)
            }
        }
        let relative = URL(string: "fixture/track", relativeTo: URL(string: "https://audius.co/")!)!
        XCTAssertNil(ProviderPlaybackRoute(source: .audius, pageURL: relative))
    }

    func testRejectsTraversalEncodedDelimitersAndNoncanonicalEscapes() {
        let invalidPaths = [
            "/fixture", "/fixture/track/", "/fixture//track", "/fixture/track/extra",
            "/fixture/..", "/fixture/.", "/fixture/%2E%2E", "/fixture/%2e",
            "/fixture%2Ftrack", "/fixture/track%2Fextra", "/fixture/track%5Cextra",
            "/fixture/track%3Fautoplay=1", "/fixture/track%23section", "/fixture/%252F",
            "/fixture/%00", "/fixture/%E2%80%AEother", "/fixture/%E2%81%A6track",
            "/%66ixture/track", "/fi%20xture/track",
            "/embed/track/fixture/track"
        ]
        for path in invalidPaths {
            if let url = URL(string: "https://audius.co" + path) {
                XCTAssertNil(ProviderPlaybackRoute(source: .audius, pageURL: url), path)
            }
        }
    }

    func testRejectsInvalidOrNoncanonicalJamendoIDsAndExternalURLs() {
        let paths = ["/track/0", "/track/01", "/track/-1", "/track/+1", "/track/%31",
                     "/artist/1234", "/track/18446744073709551616", "/track/1234/mp3",
                     "/track/1234?download=true", "/track/1234#fragment", "/track%2F1234"]
        for path in paths {
            if let url = URL(string: "https://www.jamendo.com" + path) {
                XCTAssertNil(ProviderPlaybackRoute(source: .jamendo, pageURL: url), path)
            }
        }
        if let url = URL(string: "https://api.jamendo.com/track/1234") {
            XCTAssertNil(ProviderPlaybackRoute(source: .jamendo, pageURL: url))
        }
    }

    func testTrackHandleAndSlugLengthsAreBounded() throws {
        let handleTooLong = try XCTUnwrap(URL(string: "https://audius.co/" + String(repeating: "a", count: 65) + "/track"))
        let slugTooLong = try XCTUnwrap(URL(string: "https://audius.co/fixture/" + String(repeating: "t", count: 1_025)))
        XCTAssertNil(ProviderPlaybackRoute(source: .audius, pageURL: handleTooLong))
        XCTAssertNil(ProviderPlaybackRoute(source: .audius, pageURL: slugTooLong))
    }
}
