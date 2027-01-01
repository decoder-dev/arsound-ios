import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import ArsoundCore

private actor JamendoFixtureHTTP: CatalogHTTPClient {
    private let bytes: Data
    private let cancelBeforeReturn: Bool
    private(set) var requests = [URLRequest]()

    init(json: String, cancelBeforeReturn: Bool = false) {
        bytes = Data(json.utf8)
        self.cancelBeforeReturn = cancelBeforeReturn
    }

    func data(for request: URLRequest) async throws -> Data {
        requests.append(request)
        if cancelBeforeReturn { withUnsafeCurrentTask { $0?.cancel() } }
        return bytes
    }
}

private struct OfflineJamendoHTTP: CatalogHTTPClient {
    func data(for request: URLRequest) async throws -> Data {
        throw URLError(.notConnectedToInternet, userInfo: ["RequestURLForTest": request.url?.absoluteString ?? ""])
    }
}

final class JamendoCatalogTests: XCTestCase {
    private func body(_ rows: String) -> String {
        #"{"headers":{"status":"success","code":0},"results":["# + rows + "]}"
    }

    /// The stub records every outbound request, so each feature proves it never
    /// follows untrusted links or performs requests to any stream or file endpoint.
    func testSearchUsesOneReadOnlyJSONRequestAndPreservesLiteralInput() async throws {
        let http = JamendoFixtureHTTP(json: body(#"{"id":"26","name":"  Local  Example  ","artist_name":"Example Artist","duration":130,"audio":"https://unrelated.invalid/x","shareurl":"https://unrelated.invalid/y"}"#))
        let provider = JamendoCatalog(clientID: " local_app ", http: http)
        let term = "C++ & Лето / ?"
        let tracks = try await provider.search("  " + term + "  ")
        XCTAssertEqual(tracks.count, 1)
        let track = try XCTUnwrap(tracks.first)
        XCTAssertEqual(track.source, .jamendo)
        XCTAssertEqual(track.remoteID, "26")
        XCTAssertEqual(track.title, "Local Example")
        XCTAssertEqual(track.artist, "Example Artist")
        XCTAssertEqual(track.duration, 130)
        XCTAssertEqual(track.pageURL.absoluteString, "https://www.jamendo.com/track/26")
        XCTAssertTrue(track.hasValidPage, "The app must permit this canonical per-track page")
        let requests = await http.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "api.jamendo.com")
        XCTAssertEqual(url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")), "v3.0/tracks")
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let fields = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(fields, ["client_id":"local_app", "format":"json", "limit":"25",
                                "type":"single albumtrack", "search":term, "order":"relevance"])
        XCTAssertTrue(components.percentEncodedQuery?.contains("C%2B%2B") == true)
    }

    func testTrendingDoesNotTransmitSearchOrListeningHistory() async throws {
        let http = JamendoFixtureHTTP(json: body(""))
        let tracks = try await JamendoCatalog(clientID: "fixture123", http: http).trending()
        XCTAssertTrue(tracks.isEmpty)
        let requests = await http.requests
        XCTAssertEqual(requests.count, 1)
        let url = try XCTUnwrap(requests.first?.url)
        let params = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Set(params.map(\.name)), ["client_id","format","limit","type","order"])
        XCTAssertEqual(params.first(where: { $0.name == "order" })?.value, "popularity_week")
    }

    func testSimilarUsesOnlySelectedIDAndReturnsDistinctRankedMetadata() async throws {
        let more = (10...40).map {
            #"{"id":""# + String($0) + #"","name":"Other recording","artist_name":"Other artist"}"#
        }.joined(separator: ",")
        let http = JamendoFixtureHTTP(json: body("""
        {"id":"42","name":"The seed","artist_name":"Local"},
        {"id":"8","name":"First match","artist_name":"First artist","score":0.97,"audio":"https://unrelated.invalid/x"},
        {"id":"08","name":"Noncanonical","artist_name":"Invalid"},
        {"id":"2","name":"Second match","artist_name":"Second artist","score":0.81,"shareurl":"https://unrelated.invalid/y"},
        {"id":"8","name":"Duplicate","artist_name":"First artist"},
        """ + more))
        let output = try await JamendoCatalog(clientID: "user_app", http: http).similar(to: "42")
        XCTAssertEqual(output.map(\.remoteID), ["8", "2"] + (10...32).map { String($0) })
        XCTAssertEqual(output.prefix(2).map(\.title), ["First match", "Second match"])
        XCTAssertTrue(output.allSatisfy {
            $0.source == .jamendo && $0.hasValidPage && $0.pageURL.absoluteString == "https://www.jamendo.com/track/" + $0.remoteID
        })

        let requests = await http.requests
        XCTAssertEqual(requests.count, 1, "Never follow provider-supplied media or share URLs")
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        let url = try XCTUnwrap(request.url)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertTrue(URLSessionCatalogHTTPClient.isMetadataEndpoint(url))
        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.host, "api.jamendo.com")
        XCTAssertEqual(components.percentEncodedPath, "/v3.0/tracks/similar/")
        let fields = (components.queryItems ?? []).map { $0.name + "=" + ($0.value ?? "") }.sorted()
        XCTAssertEqual(fields, ["client_id=user_app", "format=json", "id=42", "limit=25"])
    }

    func testSimilarRejectsNoncanonicalIDAndRequiresOwnClientIDBeforeRequest() async throws {
        let http = JamendoFixtureHTTP(json: body(""))
        let provider = JamendoCatalog(clientID: "configured", http: http)
        for id in ["", "0", "01", "+1", "-1", " 1", "１", "1.0", "1&limit=3", "jamendo:12",
                   "18446744073709551616", String(repeating: "1", count: 1000)] {
            do {
                _ = try await provider.similar(to: id)
                XCTFail("Expected invalidTrackID")
            } catch { XCTAssertEqual(error as? JamendoCatalogError, .invalidTrackID) }
        }
        let invalidClients: [(String, JamendoCatalogError)] = [("", .missingClientID), ("?bad", .invalidClientID)]
        for (clientID, expected) in invalidClients {
            do {
                _ = try await JamendoCatalog(clientID: clientID, http: http).similar(to: "1")
                XCTFail("No shared or fallback credentials")
            } catch { XCTAssertEqual(error as? JamendoCatalogError, expected) }
        }
        let requests = await http.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testSimilarHonoursCancellationAndRedactsTransportErrorURL() async throws {
        let http = JamendoFixtureHTTP(json: body(""))
        let preCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await JamendoCatalog(clientID: "fixture", http: http).similar(to: "7")
        }
        do {
            _ = try await preCancelled.value
            XCTFail("A cancelled request must not be sent")
        } catch { XCTAssertTrue(error is CancellationError) }
        let requests = await http.requests
        XCTAssertTrue(requests.isEmpty)

        let cancellingHTTP = JamendoFixtureHTTP(json: body(""), cancelBeforeReturn: true)
        let cancelledInFlight = Task {
            try await JamendoCatalog(clientID: "fixture", http: cancellingHTTP).similar(to: "7")
        }
        do {
            _ = try await cancelledInFlight.value
            XCTFail("Do not display stale results after cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        do {
            _ = try await JamendoCatalog(clientID: "fixture", http: OfflineJamendoHTTP()).similar(to: "7")
            XCTFail("Offline request should fail")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
            XCTAssertNil((error as NSError).userInfo["RequestURLForTest"])
        }
    }

    func testSkipsBadRowsAndPreventsLinkInjectionWithoutDroppingGoodRows() async throws {
        let http = JamendoFixtureHTTP(json: body("""
        null,
        {"id":"1/../../unrelated","name":"Invalid Path","artist_name":"Fake"},
        {"id":"01","name":"Noncanonical","artist_name":"Fake"},
        {"id":"0","name":"Zero","artist_name":"Fake"},
        {"id":"3","name":"No Creator","artist_name":"  "},
        {"id":"4","name":" ","artist_name":"No Title"},
        {"id":"5","name":"One","artist_name":"Creator","duration":-1,"audiodownload_allowed":true,"audiodownload":"file:///bad"},
        {"id":"5","name":"Duplicate","artist_name":"Another"},
        {"id":"6","name":"Two","artist_name":"Creator"}
        """))
        let tracks = try await JamendoCatalog(clientID: "fixture123", http: http).trending()
        XCTAssertEqual(tracks.map(\.remoteID), ["5","6"])
        XCTAssertEqual(tracks.map(\.title), ["One","Two"])
        XCTAssertTrue(tracks.allSatisfy { $0.duration == nil && $0.pageURL.host == "www.jamendo.com" })
    }

    func testNoDemoFallbackOrRequestForBlankOrInvalidConfiguration() async throws {
        let http = JamendoFixtureHTTP(json: body(""))
        let missing = JamendoCatalog(clientID: "  \n", http: http)
        let blank = try await missing.search("\t ")
        XCTAssertTrue(blank.isEmpty)
        do {
            _ = try await missing.trending()
            XCTFail("Should require the application's own client ID")
        } catch { XCTAssertEqual(error as? JamendoCatalogError, .missingClientID) }
        do {
            _ = try await JamendoCatalog(clientID: "abc&token=unexpected", http: http).search("a")
            XCTFail("Malformed client ID must not leave the device")
        } catch { XCTAssertEqual(error as? JamendoCatalogError, .invalidClientID) }
        do {
            _ = try await JamendoCatalog(clientID: "fixture", http: http).search(String(repeating: "Я", count: 520))
            XCTFail("Do not transmit oversized input")
        } catch { XCTAssertEqual(error as? JamendoCatalogError, .queryTooLong) }
        let requests = await http.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testBusinessErrorIsNotReportedAsAnEmptySearch() async throws {
        let http = JamendoFixtureHTTP(json: #"{"headers":{"status":"failed","code":5,"error_message":"Server supplied text"},"results":[]}"#)
        do {
            _ = try await JamendoCatalog(clientID: "fixture", http: http).search("test")
            XCTFail("Provider rejection must be visible to caller")
        } catch { XCTAssertEqual(error as? JamendoCatalogError, .providerRejected(code: 5)) }
        for json in ["not JSON", #"{"headers":{"code":0,"status":"success"}}"#] {
            do {
                _ = try await JamendoCatalog(clientID: "fixture", http: JamendoFixtureHTTP(json: json)).trending()
                XCTFail("Malformed payload should fail")
            } catch { XCTAssertEqual(error as? JamendoCatalogError, .invalidResponse) }
        }
    }

    func testOverlongResponsesAreRejectedAndResultsCapIsEnforced() async throws {
        let rows = (1...35).map {
            #"{"id":""# + String($0) + #"","name":"N","artist_name":"A"}"#
        }.joined(separator: ",")
        let results = try await JamendoCatalog(clientID: "fixture", http: JamendoFixtureHTTP(json: body(rows))).trending()
        XCTAssertEqual(results.count, 25)
        XCTAssertEqual(results.last?.remoteID, "25")
        do {
            _ = try await JamendoCatalog(clientID: "fixture", http: JamendoFixtureHTTP(json: String(repeating: " ", count: 2_000_001))).trending()
            XCTFail("Reject outsized responses")
        } catch { XCTAssertEqual(error as? JamendoCatalogError, .invalidResponse) }
    }
}
