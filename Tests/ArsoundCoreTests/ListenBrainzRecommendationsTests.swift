import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import ArsoundCore

final class ListenBrainzRecommendationsTests: XCTestCase {
    private static let playlist1 = "10000000-0000-4000-8000-000000000001"
    private static let playlist2 = "10000000-0000-4000-8000-000000000002"
    private static let recording1 = "20000000-0000-4000-8000-000000000001"
    private static let recording2 = "20000000-0000-4000-8000-000000000002"

    /// Transport intentionally fails on an unplanned request, so tests cannot reach the network.
    private actor ScriptedHTTP: CatalogHTTPClient {
        var requests: [URLRequest] = []
        var replies: [Result<Data, CatalogHTTPError>]
        init(_ replies: [Result<Data, CatalogHTTPError>] = []) { self.replies = replies }

        func data(for request: URLRequest) async throws -> Data {
            requests.append(request)
            guard !replies.isEmpty else { throw CatalogHTTPError.invalidRequest }
            return try replies.removeFirst().get()
        }
    }

    private func json(_ value: Any) throws -> Result<Data, CatalogHTTPError> {
        .success(try JSONSerialization.data(withJSONObject: value))
    }
    private func summary(_ id: String) -> [String: Any] {
        ["playlist": ["identifier": "https://listenbrainz.org/playlist/" + id, "track": []]]
    }
    private func track(_ id: String, _ title: String, _ artist: String) -> [String: Any] {
        ["title": title, "creator": artist, "identifier": ["https://musicbrainz.org/recording/" + id]]
    }

    func testReadsOnlyPublicPlaylistMetadataWithEncodedUsernameAndNoAuthorization() async throws {
        let untrusted: [String: Any] = ["playlist": ["identifier": "https://example.invalid/anything"]]
        let index = ["playlists": [untrusted, summary(Self.playlist1), summary(Self.playlist1), summary(Self.playlist2)]]
        let first = ["playlist": ["track": [track(Self.recording1, "  Lantern Study ", "First Fixture"),
                                             track(Self.recording1, "Repeat", "First Fixture"),
                                             track(Self.recording2, "", "Not Displayable")]]]
        let second = ["playlist": ["track": [track(Self.recording2, "Pulse Study", "Second Fixture")]]]
        let http = try ScriptedHTTP([json(index), json(first), json(second)])
        let client = ListenBrainzRecommendations(http: http)

        let results = try await client.recommendations(for: "  Mira ?#  ")
        XCTAssertEqual(results.map(\.id), [Self.recording1, Self.recording2])
        XCTAssertEqual(results.map(\.title), ["Lantern Study", "Pulse Study"])
        XCTAssertEqual(results.map(\.artist), ["First Fixture", "Second Fixture"])
        XCTAssertEqual(results.first?.pageURL?.absoluteString, "https://musicbrainz.org/recording/" + Self.recording1)

        let requests = await http.requests
        XCTAssertEqual(requests.compactMap { $0.url?.absoluteString }, [
            "https://api.listenbrainz.org/1/user/Mira%20%3F%23/playlists/recommendations",
            "https://api.listenbrainz.org/1/playlist/" + Self.playlist1,
            "https://api.listenbrainz.org/1/playlist/" + Self.playlist2])
        for request in requests {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
    }

    func testNoGeneratedPlaylistsIsEmptyAndDoesNotInspectHistory() async throws {
        let http = try ScriptedHTTP([json(["playlists": [], "playlist_count": 0])])
        let results = try await ListenBrainzRecommendations(http: http).recommendations(for: "NoData")
        XCTAssertTrue(results.isEmpty)
        let requests = await http.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testRejectsInvalidProfileBeforeNetworking() async throws {
        let http = ScriptedHTTP()
        let client = ListenBrainzRecommendations(http: http)
        for name in ["", " \t", ".", "..", "a/b", "a\\b", "ABC%2F123", "n\nam", String(repeating: "a", count: 256)] {
            do {
                _ = try await client.recommendations(for: name)
                XCTFail("Expected invalid username")
            } catch let error as ListenBrainzRecommendationsError {
                XCTAssertEqual(error, .invalidUsername)
            }
        }
        let requests = await http.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testMalformedIdentifiersAreNeverFollowedOrOfferedAsRecordings() async throws {
        let url = "https://listenbrainz.org/playlist/" + Self.playlist1
        let bad = ["https://listenbrainz.org.evil.invalid/playlist/" + Self.playlist1, url + "/extra",
                   url + "?next=audio", url.replacingOccurrences(of: "https://", with: "https://user@")]
        let index = ["playlists": bad.map { ["playlist": ["identifier": $0]] as [String: Any] } + [summary(Self.playlist1)]]
        let good = "https://musicbrainz.org/recording/" + Self.recording1
        let detail = ["playlist": ["track": [
            ["title": "Bad", "creator": "Unknown", "identifier": [good + "?src=1"]] as [String: Any],
            ["title": "HTTP", "creator": "Unknown", "identifier": [good.replacingOccurrences(of: "https:", with: "http:")]],
            ["title": "Multiple IDs", "creator": "Safe", "identifier": ["https://elsewhere.invalid/file", good]]]]]
        let http = try ScriptedHTTP([json(index), json(detail)])
        let results = try await ListenBrainzRecommendations(http: http).recommendations(for: "Example")
        XCTAssertEqual(results.map(\.title), ["Multiple IDs"])
        XCTAssertEqual(results.first?.pageURL?.absoluteString, good)
        let requests = await http.requests
        XCTAssertEqual(requests.count, 2)
    }

    func testStopsAfterThreeDistinctPlaylistsAndTwentyFiveRecordings() async throws {
        let playlists = (1...4).map { String(format: "10000000-0000-4000-8000-%012d", $0) }
        let index = ["playlists": playlists.map(summary)]
        let empty = ["playlist": ["track": [] as [[String: String]]]]
        let http = try ScriptedHTTP([json(index), json(empty), json(empty), json(empty)])
        let none = try await ListenBrainzRecommendations(http: http).recommendations(for: "Test")
        XCTAssertTrue(none.isEmpty)
        let firstRequests = await http.requests
        XCTAssertEqual(firstRequests.count, 4)

        let recordings = (1...26).map { n in
            track(String(format: "20000000-0000-4000-8000-%012d", n), "Fixture \(n)", "Synthetic")
        }
        let capped = try ScriptedHTTP([json(index), json(["playlist": ["track": recordings]])])
        let some = try await ListenBrainzRecommendations(http: capped).recommendations(for: "Test")
        XCTAssertEqual(some.count, 25)
        XCTAssertEqual(some.last?.title, "Fixture 25")
        let requests = await capped.requests
        XCTAssertEqual(requests.count, 2)
    }

    func testMissingProfileIsAnErrorButRotatedPlaylistDoesNotDiscardOtherResults() async throws {
        let missing = ScriptedHTTP([.failure(.status(404))])
        do {
            _ = try await ListenBrainzRecommendations(http: missing).recommendations(for: "NoProfile")
            XCTFail("Expected missing profile")
        } catch let error as CatalogHTTPError {
            XCTAssertEqual(error, .status(404))
        }

        let index = ["playlists": [summary(Self.playlist1), summary(Self.playlist2)]]
        let detail = ["playlist": ["track": [track(Self.recording2, "Pulse Study", "Fixture")]]]
        let http = try ScriptedHTTP([json(index), .failure(.status(404)), json(detail)])
        let result = try await ListenBrainzRecommendations(http: http).recommendations(for: "Test")
        XCTAssertEqual(result.map(\.id), [Self.recording2])
    }

    func testTransportErrorIsNotReportedAsAnEmptyProfile() async throws {
        let http = ScriptedHTTP([.failure(.rateLimited)])
        do {
            _ = try await ListenBrainzRecommendations(http: http).recommendations(for: "Test")
            XCTFail("Expected the rate-limit error")
        } catch let error as CatalogHTTPError {
            XCTAssertEqual(error, .rateLimited)
        }
    }
}
