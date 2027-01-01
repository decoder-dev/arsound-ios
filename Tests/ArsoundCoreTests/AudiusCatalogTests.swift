import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import ArsoundCore

final class AudiusCatalogTests: XCTestCase {
    private actor StubHTTP: CatalogHTTPClient {
        let response: Result<Data, CatalogHTTPError>
        var calls: [URLRequest] = []

        init(_ response: Result<Data, CatalogHTTPError>) { self.response = response }
        func data(for request: URLRequest) async throws -> Data {
            calls.append(request)
            return try response.get()
        }
    }

    private func row(_ id: String = "Sample1", change: [String: Any] = [:]) -> [String: Any] {
        let fields: [String: Any] = [
            "id": id, "title": "  Sample track  ", "user": ["name": "  Test artist  ", "handle": "artist"],
            "permalink": "/artist/demo", "duration": 12.5,
            "is_unlisted": false, "is_available": true, "is_stream_gated": false,
            "is_streamable": true, "is_delete": false, "access": ["stream": true],
            "stream_conditions": NSNull(), "access_authorities": [], "allowed_api_keys": NSNull()
        ]
        return fields.merging(change) { _, value in value }
    }

    private func fixture(_ rows: [Any]) throws -> StubHTTP {
        StubHTTP(.success(try JSONSerialization.data(withJSONObject: ["data": rows])))
    }

    func testAnonymousSearchBuildsOneMetadataRequestAndReturnsCanonicalPages() async throws {
        let http = try fixture([
            "malformed result",
            row(change: ["permalink": "/artist/nocturne-%C3%A9"]),
            row(change: ["title": "duplicate"]),
            row("Second", change: ["permalink": "https://audius.co/artist/другая-песня", "duration": -1])
        ])
        let result = try await AudiusCatalog(http: http).search("  C++ & café #1  ")
        XCTAssertEqual(result.map(\.remoteID), ["Sample1", "Second"])
        XCTAssertTrue(result.allSatisfy { $0.source == .audius && $0.hasValidPage })
        XCTAssertEqual(result[0].title, "Sample track")
        XCTAssertEqual(result[0].artist, "Test artist")
        XCTAssertEqual(result[0].duration, 12.5)
        XCTAssertEqual(result[0].pageURL.absoluteString, "https://audius.co/artist/nocturne-%C3%A9")
        XCTAssertNil(result[1].duration)

        let calls = await http.calls
        XCTAssertEqual(calls.count, 1)
        let request = try XCTUnwrap(calls.first)
        let url = try XCTUnwrap(request.url)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.host, "api.audius.co")
        XCTAssertEqual(components.path, "/v1/tracks/search")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "query", value: "C++ & café #1"),
                                               URLQueryItem(name: "limit", value: "24")])
        XCTAssertTrue(components.percentEncodedQuery?.contains("C%2B%2B") == true)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testWeeklyChartIsBoundedEvenIfServerIgnoresLimit() async throws {
        let http = try fixture((0..<80).map { row("Track\($0)") })
        let results = try await AudiusCatalog(http: http).trending()
        XCTAssertEqual(results.map(\.remoteID), (0..<24).map { "Track\($0)" })
        let calls = await http.calls
        let request = try XCTUnwrap(calls.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.audius.co/v1/tracks/trending?time=week&limit=24")
        XCTAssertEqual(calls.count, 1)
    }

    func testSkipsHiddenGatedDeletedAndUnavailableRecordsWithoutInferringRights() async throws {
        let flags: [[String: Any]] = [
            ["is_unlisted": true], ["is_stream_gated": true], ["is_available": false], ["is_streamable": false],
            ["is_delete": true], ["is_scheduled_release": true], ["stream_conditions": ["follow_user_id": 1]],
            ["access_authorities": ["placeholder"]], ["allowed_api_keys": ["placeholder"]],
            ["access": ["stream": false]], ["is_unlisted": NSNull()], ["is_stream_gated": NSNull()],
            ["is_available": NSNull()], ["is_streamable": "not a flag"]
        ]
        let http = try fixture(flags.enumerated().map { row("Bad\($0.offset)", change: $0.element) } + [row("Visible")])
        let results = try await AudiusCatalog(http: http).trending()
        XCTAssertEqual(results.map(\.remoteID), ["Visible"])
    }

    func testRejectsForeignOrPrivateLookingLinksAndInvalidArtistAttribution() async throws {
        let paths = [
            "//elsewhere.invalid/artist/track", "https://audius.co.evil.invalid/artist/track",
            "https://example.invalid@audius.co/artist/track", "https://audius.co:443/artist/track", "http://audius.co/artist/track",
            "/other-artist/track", "/artist/track?share_key=private", "/artist/track#secret", "/artist/", "/artist",
            "/artist/a%2Fb", "/artist/%2E%2E", "/artist/a%252Fb", "/artist/a%3Fb", "/artist/a%5Cb", "/artist/a%23b",
            "/artist/a%00b", "/artist/a/extra", "https://audius.co/artist/track/"
        ]
        let http = try fixture(paths.enumerated().map { row("Bad\($0.offset)", change: ["permalink": $0.element]) } + [row("Visible")])
        let results = try await AudiusCatalog(http: http).search("example")
        XCTAssertEqual(results.map(\.remoteID), ["Visible"])
    }

    func testEmptySearchNeverSendsAnyRequestAndTransportErrorsPropagate() async throws {
        let http = StubHTTP(.failure(.rateLimited))
        let client = AudiusCatalog(http: http)
        let empty = try await client.search(" \t\n ")
        XCTAssertTrue(empty.isEmpty)
        let initially = await http.calls
        XCTAssertTrue(initially.isEmpty)
        do {
            _ = try await client.trending()
            XCTFail("A rate-limited provider is not an empty catalog")
        } catch { XCTAssertEqual(error as? CatalogHTTPError, .rateLimited) }
        let final = await http.calls
        XCTAssertEqual(final.count, 1)
    }

    func testInvalidEnvelopeIsAnErrorRatherThanAnEmptyChart() async {
        let http = StubHTTP(.success(Data(#"{"unexpected":[]}"#.utf8)))
        do {
            _ = try await AudiusCatalog(http: http).trending()
            XCTFail("Missing data key must propagate a decoding error")
        } catch { XCTAssertTrue(error is DecodingError) }
    }
}
