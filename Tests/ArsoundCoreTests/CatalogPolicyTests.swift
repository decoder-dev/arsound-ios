import Foundation
import XCTest
@testable import ArsoundCore

final class CatalogPolicyTests: XCTestCase {
    func testCanonicalProviderPagesOnly() throws {
        XCTAssertTrue(CatalogSource.audius.permitsPage(try XCTUnwrap(URL(string: "https://audius.co/artist/song"))))
        XCTAssertTrue(CatalogSource.jamendo.permitsPage(try XCTUnwrap(URL(string: "https://www.jamendo.com/track/123"))))
        for value in ["http://audius.co/artist/song", "https://audius.co.evil.example/artist/song",
                      "https://x@audius.co/artist/song", "https://audius.co/artist/song?token=secret",
                      "https://audius.co/artist/song#private", "https://audius.co:443/artist/song",
                      "https://audius.co/../song", "https://audius.co/a//song"] {
            XCTAssertFalse(CatalogSource.audius.permitsPage(try XCTUnwrap(URL(string: value))), value)
        }
        XCTAssertFalse(CatalogSource.jamendo.permitsPage(try XCTUnwrap(URL(string: "https://www.jamendo.com/track/../123"))))
        XCTAssertFalse(CatalogSource.jamendo.permitsPage(try XCTUnwrap(URL(string: "https://www.jamendo.com/track/abc"))))
    }

    func testTransportOnlyAllowsMetadataPaths() throws {
        let valid = ["https://api.audius.co/v1/tracks/search?query=test",
                     "https://api.audius.co/v1/tracks/trending",
                     "https://api.jamendo.com/v3.0/tracks/?client_id=fixture",
                     "https://api.jamendo.com/v3.0/tracks/similar/?id=123",
                     "https://api.listenbrainz.org/1/user/fixture/playlists/recommendations",
                     "https://api.listenbrainz.org/1/playlist/11111111-1111-4111-8111-111111111111"]
        for value in valid {
            XCTAssertTrue(URLSessionCatalogHTTPClient.isMetadataEndpoint(try XCTUnwrap(URL(string: value))), value)
        }
        for value in ["https://api.audius.co/v1/tracks/123/stream",
                      "https://api.jamendo.com/v3.0/tracks/file",
                      "https://api.jamendo.com/v3.0/tracks/similar/file",
                      "https://api.jamendo.com/v3.0/tracks/similar-more",
                      "https://api.jamendo.com/v3.0/tracks%2Fsimilar/",
                      "https://api.listenbrainz.org/1/user/fixture/listens",
                      "https://api.audius.co.evil.example/v1/tracks/search",
                      "http://api.audius.co/v1/tracks/trending"] {
            XCTAssertFalse(URLSessionCatalogHTTPClient.isMetadataEndpoint(try XCTUnwrap(URL(string: value))), value)
        }
    }
}
