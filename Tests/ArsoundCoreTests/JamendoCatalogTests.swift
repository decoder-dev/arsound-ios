import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import ArsoundCore

private actor JamendoFixtureHTTP: CatalogHTTPClient {
    private let bytes: Data
    private(set) var requests = [URLRequest]()

    init(json: String) { bytes = Data(json.utf8) }

    func data(for request: URLRequest) async throws -> Data {
        requests.append(request)
        return bytes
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
