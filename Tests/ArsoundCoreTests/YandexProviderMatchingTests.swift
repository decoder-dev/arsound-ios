import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import ArsoundCore

private actor MatchFixtureHTTP: CatalogHTTPClient {
    enum Reply {
        case data(Data), http(CatalogHTTPError), url(URLError.Code), cancel, cancelAndReturn(Data)
    }
    private var replies: ArraySlice<Reply>
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies[...] }

    func data(for request: URLRequest) async throws -> Data {
        requests.append(request)
        guard let reply = replies.popFirst() else {
            XCTFail("Unexpected provider request")
            throw CatalogHTTPError.invalidRequest
        }
        switch reply {
        case .data(let data): return data
        case .http(let error): throw error
        case .url(let code): throw URLError(code)
        case .cancel: throw CancellationError()
        case .cancelAndReturn(let data):
            withUnsafeCurrentTask { $0?.cancel() }
            return data
        }
    }
}

private actor MatchCallbacks {
    private(set) var completed: [Int] = []
    private(set) var rows: [YandexProviderMatchRow] = []
    func count(_ n: Int) { completed.append(n) }
    func row(_ value: YandexProviderMatchRow) { rows.append(value) }
}

final class YandexProviderMatchingTests: XCTestCase {
    private let item = YandexTrackReference(artist: "Fixture Maker", title: "Test Beacon")
    private let other = YandexTrackReference(artist: "Silent Fixture", title: "Second Test")

    /// Synthetic titles/attribution, no audio, release credentials or network.
    private func jamendo(_ rows: [(String, String, String)] = []) throws -> MatchFixtureHTTP.Reply {
        let json: [String: Any] = [
            "headers": ["status": "success", "code": 0],
            "results": rows.map { ["id": $0.0, "name": $0.2, "artist_name": $0.1] }
        ]
        return .data(try JSONSerialization.data(withJSONObject: json))
    }
    private func audius(_ rows: [(String, String, String)] = []) throws -> MatchFixtureHTTP.Reply {
        let json: [String: Any] = ["data": rows.map { row -> [String: Any] in
            ["id": row.0, "title": row.2, "user": ["name": row.1, "handle": "fixture"],
             "permalink": "/fixture/item-" + row.0,
             "is_unlisted": false, "is_available": true, "is_stream_gated": false]
        }]
        return .data(try JSONSerialization.data(withJSONObject: json))
    }
    private func fixture(_ replies: [MatchFixtureHTTP.Reply], key: String = "fixture_app")
        -> (YandexProviderMatcher, MatchFixtureHTTP) {
        let http = MatchFixtureHTTP(replies)
        let system = YandexProviderMatcher(jamendoClientID: key, http: http, spacingNanoseconds: 0)
        return (system, http)
    }

    /// Input order is intentional. Only the exact version is eligible for this source.
    func testOneNormalizedExactJamendoResultDoesNotQuerySecondSource() async throws {
        let input = YandexTrackReference(artist: "Тестовый  автор", title: "Café (Live)")
        let (system, http) = fixture([try jamendo([
            ("1", "Тестовый автор", "Café"), ("2", "ТЕСТОВЫЙ АВТОР", "Cafe\u{301}  (Live)"),
            ("3", "Тестовый автор", "Cafe (Live)"), ("4", "Other Artist", "Café (Live)")])])
        let report = try await system.match([input])
        XCTAssertNil(report.stopReason)
        XCTAssertEqual(report.rows.map(\.input), [input]); XCTAssertEqual(report.nextIndex, 1)
        guard case let .exact(bookmark) = report.rows.first?.status else { return XCTFail("Expected exact metadata") }
        XCTAssertEqual(bookmark.id, "jamendo:2")
        XCTAssertTrue(bookmark.isValid(for: input))
        XCTAssertEqual(bookmark.pageURL.absoluteString, "https://www.jamendo.com/track/2")
        let requests = await http.requests
        XCTAssertEqual(requests.compactMap { $0.url?.host }, ["api.jamendo.com"])
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" && $0.httpBody == nil })
    }

    func testNonemptyWrongVersionOrWrongArtistFallsBackWithoutSharingKey() async throws {
        let input = YandexTrackReference(artist: "Fixture + Group", title: "Проверка Ё")
        let (system, http) = fixture([
            try jamendo([("7", input.artist, "Проверка Е"), ("10", input.artist, "Проверка Ё (remix)"),
                         ("11", "Fixture", input.title)]),
            try audius([("Demo2", input.artist, input.title)])])
        let result = try await system.match([input])
        let row = try XCTUnwrap(result.rows.first)
        guard case .exact(let hit) = row.status else { return XCTFail("Wrong recording or first search hit") }
        XCTAssertEqual(hit.id, "audius:Demo2"); XCTAssertTrue(row.failedSources.isEmpty)
        let requests = await http.requests
        XCTAssertEqual(requests.compactMap { $0.url?.host }, ["api.jamendo.com", "api.audius.co"])
        let urls = try requests.map { try XCTUnwrap($0.url) }
        let params = try urls.map { url in
            try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        }
        XCTAssertEqual(params[0].first(where: { $0.name == "search" })?.value, input.artist + " " + input.title)
        XCTAssertEqual(params[1].first(where: { $0.name == "query" })?.value, input.artist + " " + input.title)
        XCTAssertFalse(urls[1].absoluteString.contains("fixture_app"))
        XCTAssertTrue(urls.allSatisfy(URLSessionCatalogHTTPClient.isMetadataEndpoint))
    }

    func testAmbiguityRequiresChoiceAndRelevanceOrderIsNotAConfidenceScore() async throws {
        let (system, http) = fixture([try jamendo([
            ("14", item.artist, item.title), ("9", item.artist, item.title),
            ("14", item.artist, item.title), ("18", item.artist, item.title + " live")])])
        let result = try await system.match([item])
        guard case .ambiguous(let choices) = result.rows.first?.status else { return XCTFail("Two distinct candidates") }
        XCTAssertEqual(choices.map(\.remoteID), ["14", "9"])
        XCTAssertTrue(choices.allSatisfy { $0.isValid(for: item) })
        let requests = await http.requests
        XCTAssertEqual(requests.count, 1, "A second catalog mustn't guess instead of the listener")
    }

    func testSourceModeAndNoKeyUseOnlyNamedPublicMetadataSource() async throws {
        for (key, mode, wanted) in [("", YandexProviderMode.automatic, CatalogSource.audius),
                                    ("unused", .audius, .audius), ("valid", .jamendo, .jamendo)] {
            let empty = try (wanted == .jamendo ? jamendo() : audius())
            let (system, http) = fixture([empty], key: key)
            let result = try await system.match([item], mode: mode)
            XCTAssertEqual(result.rows.map(\.status), [.notFound]); XCTAssertNil(result.stopReason)
            let requests = await http.requests
            XCTAssertEqual(requests.compactMap { $0.url?.host }, [wanted == .jamendo ? "api.jamendo.com" : "api.audius.co"])
        }
    }

    func testUnknownProviderAndWrongRecordingAreNotReportedAsAnEmptyCatalog() async throws {
        let (system, _) = fixture([.http(.status(403)), try audius([("F42", other.artist, item.title)])])
        let result = try await system.match([item])
        XCTAssertEqual(result.rows.map(\.status), [.incomplete])
        XCTAssertEqual(result.rows.first?.failedSources, [.jamendo])
        XCTAssertEqual(result.nextIndex, 1); XCTAssertNil(result.stopReason)
    }

    func testSingleGrantProcessesOnlyChunkAndRetainsProviderSuppressionAcrossChunks() async throws {
        let tracks = (1...23).map { YandexTrackReference(artist: "Test", title: "Item \($0)") }
        let (system, http) = fixture([.url(.timedOut)] + Array(repeating: try audius(), count: tracks.count))
        let log = MatchCallbacks()
        let first = try await system.match(tracks, onProgress: { n, total in
            XCTAssertEqual(total, 20); await log.count(n)
        }, onRow: { await log.row($0) })
        XCTAssertEqual(first.rows.map(\.input), Array(tracks.prefix(20)))
        XCTAssertEqual(first.nextIndex, 20); XCTAssertNil(first.stopReason)
        let logged = await log.rows, counts = await log.completed
        XCTAssertEqual(logged, first.rows); XCTAssertEqual(counts, Array(0...20))
        let second = try await system.match(tracks, startingAt: first.nextIndex)
        XCTAssertEqual(second.rows.map(\.input), Array(tracks.suffix(3)))
        XCTAssertEqual(second.nextIndex, tracks.count)
        XCTAssertTrue((first.rows + second.rows).allSatisfy { $0.status == .incomplete && $0.failedSources == [.jamendo] })
        let requests = await http.requests
        XCTAssertEqual(requests.filter { $0.url?.host == "api.jamendo.com" }.count, 1, "Failing source must not be retried on each track or chunk")
        XCTAssertEqual(requests.count, 24)
    }

    func testRateLimitIncludingJamendoEnvelopeStopsAllAtInterruptedRow() async throws {
        let limited: [MatchFixtureHTTP.Reply] = [.http(.rateLimited), .http(.status(429)),
            .data(Data(#"{"headers":{"status":"failed","code":6},"results":[]}"#.utf8))]
        for failure in limited {
            let (system, http) = fixture([try jamendo([("3", item.artist, item.title)]), failure])
            let result = try await system.match([item, other, item])
            XCTAssertEqual(result.stopReason, .rateLimited); XCTAssertEqual(result.nextIndex, 1)
            XCTAssertEqual(result.rows.map(\.input), [item, other]); XCTAssertEqual(result.rows.last?.status, .rateLimited)
            let repeatRequest = try await system.match([item, other, item], startingAt: result.nextIndex)
            XCTAssertEqual(repeatRequest.stopReason, .rateLimited)
            let requests = await http.requests
            XCTAssertEqual(requests.count, 2, "No automatic retry and no second provider on throttle")
        }
    }

    func testDenialAndOfflineAreDifferentFromMissingAndStopAtFailedInput() async throws {
        let scenarios: [([MatchFixtureHTTP.Reply], YandexProviderStopReason, YandexProviderMatchStatus)] = [
            ([.http(.status(451)), .http(.status(403))], .denied, .denied),
            ([.http(.status(503)), .url(.notConnectedToInternet)], .unavailable, .unavailable),
            ([.data(Data(#"{"headers":{"status":"failed","code":5},"results":[]}"#.utf8)), .url(.timedOut)],
             .unavailable, .unavailable)
        ]
        for (replies, halt, status) in scenarios {
            let (system, http) = fixture(replies)
            let result = try await system.match([item, other])
            XCTAssertEqual(result.nextIndex, 0); XCTAssertEqual(result.stopReason, halt)
            XCTAssertEqual(result.rows.map(\.status), [status])
            XCTAssertEqual(result.rows.first?.failedSources, [.jamendo, .audius])
            let requests = await http.requests; XCTAssertEqual(requests.count, 2)
        }
    }

    func testMalformedOrUnsafeResponseStopsWithoutFallbackAndCancellationPropagates() async throws {
        for bad in [MatchFixtureHTTP.Reply.http(.status(302)), .data(Data("not a JSON envelope".utf8)),
                    .http(.invalidResponse), .url(.secureConnectionFailed)] {
            let (system, http) = fixture([bad])
            let result = try await system.match([item, other])
            XCTAssertEqual(result.stopReason, .unavailable); XCTAssertEqual(result.rows.map(\.status), [.unavailable])
            XCTAssertEqual(result.nextIndex, 0)
            let requests = await http.requests; XCTAssertEqual(requests.count, 1)
        }
        for cancel in [MatchFixtureHTTP.Reply.cancel, .url(.cancelled), .cancelAndReturn(Data())] {
            let (system, http) = fixture([cancel])
            let task = Task { try await system.match([self.item, self.other]) }
            do { _ = try await task.value; XCTFail("Cancellation must not be disguised as an outage or miss") }
            catch { XCTAssertTrue(error is CancellationError) }
            let requests = await http.requests; XCTAssertEqual(requests.count, 1)
        }
    }

    func testBoundsInvalidConfigurationAndMalformedTermNeverSendAnything() async throws {
        let (system, http) = fixture([], key: "bad&app")
        for (tracks, offset) in [([item], -1), ([item], 2), (Array(repeating: item, count: 1001), 0)] {
            do { _ = try await system.match(tracks, startingAt: offset); XCTFail("Invalid input accepted") }
            catch { XCTAssertEqual(error as? YandexProviderMatchError, .invalidInput) }
        }
        do { _ = try await system.match([item], mode: .jamendo); XCTFail("Invalid app ID accepted") }
        catch { XCTAssertEqual(error as? YandexProviderMatchError, .invalidConfiguration) }
        let inputs = [YandexTrackReference(artist: "", title: "A"), .init(artist: "A", title: String(repeating: "Я", count: 201)),
                      .init(artist: "A", title: "B\u{202E}spoof")]
        let result = try await system.match(inputs, mode: .audius)
        XCTAssertEqual(result.rows.map(\.status), [.invalidQuery, .invalidQuery, .invalidQuery])
        let empty = try await system.match([], mode: .audius)
        XCTAssertTrue(empty.rows.isEmpty); XCTAssertEqual(empty.nextIndex, 0)
        let requests = await http.requests; XCTAssertTrue(requests.isEmpty)
    }

    func testSavedMappingRoundTripRequiresSamePlaylistOrderInputAndAuthorizedPage() throws {
        let ref = try YandexPlaylistImport.makeReference(title: "Metadata Test",
            urlText: "https://music.yandex.ru/album/42", trackText: "Fixture Maker — Test Beacon\nSilent Fixture — Second Test")
        let first = YandexProviderSelection(input: item, bookmark: .init(source: .audius, remoteID: "Test1",
            title: item.title.uppercased(), artist: item.artist.uppercased(),
            pageURL: try XCTUnwrap(URL(string: "https://audius.co/fixture/item-one"))))
        let second = YandexProviderSelection(input: other, bookmark: .init(source: .jamendo, remoteID: "42",
            title: other.title, artist: other.artist, pageURL: try XCTUnwrap(URL(string: "https://www.jamendo.com/track/42"))))
        let mapping = YandexProviderPlaylistMapping(referenceID: ref.id, selections: [first, second])
        XCTAssertTrue(mapping.isValid(for: ref))
        let encoded = try JSONEncoder().encode(mapping)
        XCTAssertEqual(try JSONDecoder().decode(YandexProviderPlaylistMapping.self, from: encoded), mapping)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let stored = try XCTUnwrap(dict["selections"] as? [[String: Any]])
        XCTAssertTrue(stored.allSatisfy { Set($0.keys) == Set(["input", "source", "pageURL"]) })
        let input = try XCTUnwrap(stored.first?["input"] as? [String: String])
        XCTAssertEqual(input, ["title": item.title, "artist": item.artist])
        let json = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(json.contains("Test1")); XCTAssertFalse(json.contains(item.title.uppercased()))
        XCTAssertTrue(mapping.selections.allSatisfy { $0.bookmark.isSavedPageOnly && $0.bookmark.remoteID.isEmpty })
        XCTAssertFalse(first.bookmark.isSavedPageOnly); XCTAssertEqual(first.bookmark.id, "audius:Test1")
        XCTAssertEqual(mapping.selections[0].bookmark.id, "audius:https://audius.co/fixture/item-one")
        var tampered = stored[0]
        tampered["pageURL"] = "https://audius.co/fixture/item-one?token=should-not-be-saved"
        let tamperedData = try JSONSerialization.data(withJSONObject: tampered)
        XCTAssertThrowsError(try JSONDecoder().decode(YandexProviderSelection.self, from: tamperedData))
        XCTAssertFalse(mapping.withReferenceID(UUID()).isValid(for: ref))
        for bad in [[], [first, first], [second, first], [YandexProviderSelection(input: other, bookmark: first.bookmark)]] {
            XCTAssertFalse(YandexProviderPlaylistMapping(referenceID: ref.id, selections: bad).isValid(for: ref))
        }
        XCTAssertTrue(YandexProviderPlaylistMapping(referenceID: ref.id, selections: [second]).isValid(for: ref))
    }

    func testSavedProviderPageAndRecordingIDAreRevalidatedAfterDecoding() throws {
        let cases: [(CatalogSource, String, String)] = [
            (.jamendo, "0042", "https://www.jamendo.com/track/42"),
            (.jamendo, "42", "https://www.jamendo.com/track/41"),
            (.jamendo, "42", "https://cdn.jamendo.com/track/42"),
            (.audius, "not-an-id", "https://audius.co/fixture/item"),
            (.audius, "Demo1", "https://audius.co/fixture/item?token=unsafe"),
            (.audius, "Demo1", "https://audius.co/fixture/item%2Fmore"),
            (.audius, "Demo1", "https://audius.co/fixture/item%23redirect"),
            (.audius, "Demo1", "https://audius.co/fixture/%2E%2E"),
            (.audius, "Demo1", "https://audius.co/fixture/track%25"),
            (.audius, "Demo1", "https://audius.co@test.invalid/fixture/item"),
            (.audius, "Demo1", "file:///fixture/item")
        ]
        for (source, id, url) in cases {
            let key = YandexProviderBookmark(source: source, remoteID: id, title: item.title, artist: item.artist,
                                            pageURL: try XCTUnwrap(URL(string: url)))
            XCTAssertFalse(key.isValid(for: item), url)
        }
        let u = try XCTUnwrap(URL(string: "https://audius.co/fixture/item"))
        XCTAssertFalse(YandexProviderBookmark(source: .audius, remoteID: "1", title: item.title + " Remix",
                                              artist: item.artist, pageURL: u).isValid(for: item))
    }
}
