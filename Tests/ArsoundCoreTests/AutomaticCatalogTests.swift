import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import ArsoundCore

private actor AutomaticFixtureHTTP: CatalogHTTPClient {
    enum Reply {
        case json(String), transport(CatalogHTTPError), network(URLError.Code)
        case cancelled, cancelTaskAndReturn(String)
    }

    private var replies: ArraySlice<Reply>
    private(set) var requests: [URLRequest] = []
    init(_ replies: [Reply]) { self.replies = replies[...] }

    func data(for request: URLRequest) async throws -> Data {
        requests.append(request)
        guard let next = replies.popFirst() else {
            XCTFail("Unexpected extra provider request")
            throw CatalogHTTPError.invalidRequest
        }
        switch next {
        case .json(let body): return Data(body.utf8)
        case .transport(let error): throw error
        case .network(let code): throw URLError(code)
        case .cancelled: throw CancellationError()
        case .cancelTaskAndReturn(let body):
            withUnsafeCurrentTask { $0?.cancel() }
            return Data(body.utf8)
        }
    }
}

final class AutomaticCatalogTests: XCTestCase {
    private let emptyJamendo = #"{"headers":{"status":"success","code":0},"results":[]}"#
    private let hitJamendo = #"{"headers":{"status":"success","code":0},"results":[{"id":"7","name":"Fixture","artist_name":"Example"}]}"#
    private let emptyAudius = #"{"data":[]}"#
    private let hitAudius = #"{"data":[{"id":"Demo7","title":"Fixture","user":{"name":"Example","handle":"example"},"permalink":"/example/fixture","is_unlisted":false,"is_available":true,"is_stream_gated":false}]}"#

    private func fields(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    private func assertFailure(_ expected: AutomaticCatalogError, _ operation: () async throws -> AutomaticCatalogResult,
                               file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await operation()
            XCTFail("Expected failure, not empty results", file: file, line: line)
        } catch { XCTAssertEqual(error as? AutomaticCatalogError, expected, file: file, line: line) }
    }

    func testConfiguredJamendoWinsWithoutContactingAudius() async throws {
        let http = AutomaticFixtureHTTP([.json(hitJamendo)])
        let result = try await AutomaticCatalog(jamendoClientID: " local_app ", http: http).search("test")
        XCTAssertEqual(result.selectedSource, .jamendo)
        XCTAssertEqual(result.tracks.map(\.remoteID), ["7"])
        XCTAssertTrue(result.tracks.allSatisfy { $0.source == .jamendo && $0.hasValidPage })
        XCTAssertEqual(result.attemptedSources, [.jamendo])
        XCTAssertEqual(result.failedSources, [])
        let requests = await http.requests
        XCTAssertEqual(requests.compactMap { $0.url?.host }, ["api.jamendo.com"])
    }

    func testEmptyProviderFallsBackWithSameTermAndNoCrossProviderID() async throws {
        let http = AutomaticFixtureHTTP([.json(emptyJamendo), .json(hitAudius)])
        let term = "C++ & Лето / ?"
        let result = try await AutomaticCatalog(jamendoClientID: "fixture_app", http: http).search("  " + term + "  ")
        XCTAssertEqual(result.selectedSource, .audius)
        XCTAssertEqual(result.tracks.map(\.remoteID), ["Demo7"])
        XCTAssertEqual(result.attemptedSources, [.jamendo, .audius])
        XCTAssertEqual(result.failedSources, [])
        let requests = await http.requests
        XCTAssertEqual(requests.compactMap { $0.url?.host }, ["api.jamendo.com", "api.audius.co"])
        let first = try fields(XCTUnwrap(requests.first)), last = try fields(XCTUnwrap(requests.last))
        XCTAssertEqual(first["search"], term)
        XCTAssertEqual(first["client_id"], "fixture_app")
        XCTAssertEqual(last, ["query": term, "limit": "24"])
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" && $0.httpBody == nil &&
            $0.value(forHTTPHeaderField: "Authorization") == nil })
    }

    func testTemporaryFailureOrProviderRefusalUsesIndependentSourceOnce() async throws {
        let failures: [AutomaticFixtureHTTP.Reply] = [
            .transport(.status(403)), .transport(.status(451)), .transport(.rateLimited),
            .transport(.status(503)), .network(.timedOut),
            .json(#"{"headers":{"status":"failed","code":5},"results":[]}"#)
        ]
        for failure in failures {
            let http = AutomaticFixtureHTTP([failure, .json(hitAudius)])
            let result = try await AutomaticCatalog(jamendoClientID: "local", http: http).trending()
            XCTAssertEqual(result.selectedSource, .audius)
            XCTAssertEqual(result.attemptedSources, [.jamendo, .audius])
            XCTAssertEqual(result.failedSources, [.jamendo])
            let requests = await http.requests
            XCTAssertEqual(requests.count, 2)
            let first = try fields(XCTUnwrap(requests.first)), last = try fields(XCTUnwrap(requests.last))
            XCTAssertEqual(first["order"], "popularity_week")
            XCTAssertNil(first["search"])
            XCTAssertEqual(requests.last?.url?.path, "/v1/tracks/trending")
            XCTAssertEqual(last, ["time": "week", "limit": "24"])
        }
    }

    func testMissingOrMalformedKeyNeverLeavesDeviceAndAnonymousProviderIsEnough() async throws {
        for config in ["", "  \n", "illegal&client=id"] {
            let http = AutomaticFixtureHTTP([.json(hitAudius)])
            let result = try await AutomaticCatalog(jamendoClientID: config, http: http).search("term")
            XCTAssertEqual(result.selectedSource, .audius)
            XCTAssertEqual(result.attemptedSources, [.audius])
            XCTAssertTrue(result.failedSources.isEmpty)
            let requests = await http.requests
            XCTAssertEqual(requests.compactMap { $0.url?.host }, ["api.audius.co"])
            let parameters = try fields(XCTUnwrap(requests.first))
            XCTAssertEqual(parameters, ["query": "term", "limit": "24"])
        }
    }

    func testBlankOrOversizedSearchNeverContactsEitherSource() async throws {
        let http = AutomaticFixtureHTTP([])
        let catalog = AutomaticCatalog(jamendoClientID: "local", http: http)
        let blank = try await catalog.search(" \t\n ")
        XCTAssertNil(blank.selectedSource)
        XCTAssertTrue(blank.tracks.isEmpty && blank.attemptedSources.isEmpty && blank.failedSources.isEmpty)
        for long in [String(repeating: "a", count: 201), String(repeating: "Я", count: 129)] {
            await assertFailure(.queryTooLong) { try await catalog.search(long) }
        }
        let requests = await http.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testCompletedEmptyVersusPartiallyCheckedResult() async throws {
        let cases: [([AutomaticFixtureHTTP.Reply], [CatalogSource])] = [
            ([.json(emptyJamendo), .json(emptyAudius)], []),
            ([.transport(.status(403)), .json(emptyAudius)], [.jamendo]),
            ([.json(emptyJamendo), .transport(.status(451))], [.audius])
        ]
        for (replies, failed) in cases {
            let http = AutomaticFixtureHTTP(replies)
            let result = try await AutomaticCatalog(jamendoClientID: "local", http: http).search("no match")
            XCTAssertNil(result.selectedSource)
            XCTAssertTrue(result.tracks.isEmpty)
            XCTAssertEqual(result.attemptedSources, [.jamendo, .audius])
            XCTAssertEqual(result.failedSources, failed)
        }
    }

    func testDenialOnlyWhenEveryAttemptedProviderExplicitlyRefused() async {
        let both: [CatalogSource] = [.jamendo, .audius]
        let cases: [(String, [AutomaticFixtureHTTP.Reply], AutomaticCatalogError)] = [
            ("", [.transport(.status(403))], .denied(sources: [.audius])),
            ("local", [.transport(.status(401)), .transport(.status(451))], .denied(sources: both)),
            ("local", [.transport(.status(403)), .network(.timedOut)], .unavailable(sources: both))
        ]
        for (id, replies, expected) in cases {
            let catalog = AutomaticCatalog(jamendoClientID: id, http: AutomaticFixtureHTTP(replies))
            await assertFailure(expected) { try await catalog.trending() }
        }
    }

    func testProtocolAndPolicyFailuresDoNotDiscloseQueryToAnotherProvider() async {
        let failures: [AutomaticFixtureHTTP.Reply] = [
            .transport(.invalidRequest), .transport(.status(302)), .transport(.excessiveResponse),
            .network(.secureConnectionFailed), .json("not JSON")
        ]
        for failure in failures {
            let http = AutomaticFixtureHTTP([failure])
            let catalog = AutomaticCatalog(jamendoClientID: "local", http: http)
            await assertFailure(.unavailable(sources: [.jamendo])) { try await catalog.search("test") }
            let requests = await http.requests
            XCTAssertEqual(requests.compactMap { $0.url?.host }, ["api.jamendo.com"])
        }
    }

    func testCancellationNeverStartsFallbackOrLooksLikeAnEmptyChart() async {
        let interruptions: [AutomaticFixtureHTTP.Reply] = [
            .cancelled, .network(.cancelled), .cancelTaskAndReturn(emptyJamendo)
        ]
        for interruption in interruptions {
            let http = AutomaticFixtureHTTP([interruption])
            let catalog = AutomaticCatalog(jamendoClientID: "local", http: http)
            let task = Task { try await catalog.trending() }
            do { _ = try await task.value; XCTFail("Cancellation must propagate") }
            catch { XCTAssertTrue(error is CancellationError) }
            let requests = await http.requests
            XCTAssertEqual(requests.compactMap { $0.url?.host }, ["api.jamendo.com"])
        }
    }
}
