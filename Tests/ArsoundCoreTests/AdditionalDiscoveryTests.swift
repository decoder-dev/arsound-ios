import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import ArsoundCore

final class AdditionalDiscoveryTests: XCTestCase {
    private final class HTTP: CatalogHTTPClient {
        var requests: [URLRequest] = []
        let handler: (URLRequest) throws -> Data
        init(_ handler: @escaping (URLRequest) throws -> Data) { self.handler = handler }
        func data(for request: URLRequest) async throws -> Data {
            requests.append(request)
            return try handler(request)
        }
    }

    private func data(_ json: String) -> Data { Data(json.utf8) }

    func testOpenverseSearchKeepsAttributionAndIgnoresMediaURLs() async throws {
        let http = HTTP { request in
            XCTAssertEqual(request.url?.host, "api.openverse.org")
            XCTAssertEqual(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.percentEncodedPath, "/v1/audio/")
            let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(items?.first(where: { $0.name == "q" })?.value, "Рок + джаз")
            XCTAssertEqual(items?.first(where: { $0.name == "category" })?.value, "music")
            XCTAssertEqual(items?.first(where: { $0.name == "page_size" })?.value, "20")
            XCTAssertTrue(request.url!.absoluteString.contains("%2B"))
            return self.data("""
            {"results":[
             {"id":"11111111-1111-4111-8111-111111111111","title":"Fixture","creator":"Artist","source":"jamendo","license":"by-sa","license_version":"4.0","category":"music","mature":false,"url":"https://untrusted.invalid/audio.mp3","foreign_landing_url":"https://untrusted.invalid/"},
             {"id":"11111111-1111-4111-8111-111111111111","title":"Duplicate","creator":"Artist","source":"jamendo","license":"by","license_version":"4.0","category":"music"},
             {"id":"22222222-2222-4222-8222-222222222222","title":"Wrong category","creator":"Artist","source":"jamendo","license":"by","license_version":"4.0","category":"podcast"},
             {"id":"33333333-3333-4333-8333-333333333333","title":"Sensitive","creator":"Artist","source":"jamendo","license":"by","license_version":"4.0","category":"music","mature":true},
             {"id":"44444444-4444-4444-8444-444444444444","title":"Unknown license","creator":"Artist","source":"jamendo","license":"unknown","category":"music"},
             {"id":5},null]}
            """)
        }
        let rows = try await OpenverseMusicCatalog(http: http).search(" Рок + джаз ")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.creator, "Artist")
        XCTAssertEqual(rows.first?.license, "CC BY-SA 4.0")
        XCTAssertEqual(rows.first?.source, "jamendo")
        XCTAssertEqual(rows.first?.page.absoluteString, "https://openverse.org/audio/11111111-1111-4111-8111-111111111111")
        XCTAssertEqual(http.requests.count, 1)
    }

    func testEmptyAndExcessiveQueryNeverContactsProvider() async throws {
        let http = HTTP { _ in XCTFail("Unexpected network call"); return Data() }
        let catalog = OpenverseMusicCatalog(http: http)
        let empty = try await catalog.search("  ")
        XCTAssertTrue(empty.isEmpty)
        do {
            _ = try await catalog.search(String(repeating: "я", count: 150))
            XCTFail("Query should be too large")
        } catch { XCTAssertEqual(error as? AdditionalDiscoveryError, .invalidQuery) }
        XCTAssertEqual(http.requests.count, 0)
    }

    func testMalformedAndRateLimitedResponsesDoNotBecomeEmptyResults() async throws {
        for failure in [false, true] {
            let http = HTTP { _ in
                if failure { throw CatalogHTTPError.rateLimited }
                return self.data(#"{"unexpected":[]}"#)
            }
            do {
                _ = try await OpenverseMusicCatalog(http: http).search("test")
                XCTFail("Expected failure")
            } catch {
                if failure { XCTAssertEqual(error as? CatalogHTTPError, .rateLimited) }
                else { XCTAssertEqual(error as? AdditionalDiscoveryError, .invalidResponse) }
            }
        }
    }

    func testRadioDirectoryUsesOnlyDiscoveredOfficialHostsAndRUFilter() async throws {
        let http = HTTP { request in
            if request.url?.host == "all.api.radio-browser.info" {
                return self.data(#"[{"name":"de1.api.radio-browser.info"},{"name":"de1.api.radio-browser.info"},{"name":"evil.api.radio-browser.info.example.org"},{"name":"127.0.0.1"}]"#)
            }
            XCTAssertEqual(request.url?.host, "de1.api.radio-browser.info")
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first(where: { $0.name == "countrycode" })?.value, "RU")
            XCTAssertEqual(query.first(where: { $0.name == "hidebroken" })?.value, "true")
            XCTAssertEqual(query.first(where: { $0.name == "name" })?.value, "Новости")
            return self.data("""
            [{"stationuuid":"11111111-1111-4111-8111-111111111111","name":"Fixture Radio","countrycode":"RU","homepage":"https://radio-fixture.example.org","codec":"MP3","bitrate":128,"url":"https://evil.invalid/music.mp3","url_resolved":"https://evil.invalid/stream"},
             {"stationuuid":"11111111-1111-4111-8111-111111111111","name":"Duplicate","countrycode":"RU","homepage":"https://other.example.org"},
             {"stationuuid":"22222222-2222-4222-8222-222222222222","name":"Wrong country","countrycode":"US","homepage":"https://other.example.org"},
             {"stationuuid":"33333333-3333-4333-8333-333333333333","name":"Internal","countrycode":"RU","homepage":"https://127.0.0.1/"},
             {"stationuuid":"44444444-4444-4444-8444-444444444444","name":"Stream","countrycode":"RU","homepage":"https://radio-fixture.example.org/music.mp3"}]
            """)
        }
        let rows = try await RadioDirectoryCatalog(http: http).search("Новости")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.homepage.absoluteString, "https://radio-fixture.example.org/")
        XCTAssertEqual(rows.first?.codec, "MP3")
        XCTAssertEqual(rows.first?.bitrate, 128)
        XCTAssertEqual(http.requests.count, 2)
    }

    func testRadioDoesNotRetryAccessRefusalsAcrossMirrors() async throws {
        let http = HTTP { request in
            if request.url?.host == "all.api.radio-browser.info" {
                return self.data(#"[{"name":"de1.api.radio-browser.info"},{"name":"fi1.api.radio-browser.info"}]"#)
            }
            throw CatalogHTTPError.status(403)
        }
        do { _ = try await RadioDirectoryCatalog(http: http).search(); XCTFail("Expected refusal") }
        catch { XCTAssertEqual(error as? CatalogHTTPError, .status(403)) }
        XCTAssertEqual(http.requests.count, 2)
    }

    func testRadioServerAndHomepageAllowlist() {
        for invalid in ["https://127.0.0.1/", "https://[::1]/", "https://foo.local/", "https://localhost/",
                        "http://radio.example.org/", "https://radio.example.org/?stream=1",
                        "https://user@radio.example.org/", "https://radio.example.org:443/",
                        "https://radio.example.org/stream", "https://radio.example.org/#test",
                        "https://radio.example.org./", "https://radio.example.org/%2F"] {
            XCTAssertNil(RadioDirectoryCatalog.homepage(invalid), invalid)
        }
        XCTAssertNotNil(RadioDirectoryCatalog.homepage("https://radio.example.org/"))
        for invalid in ["api.radio-browser.info", "x.api.radio-browser.info.evil.org", "foo.bar.api.radio-browser.info", "a_.api.radio-browser.info"] {
            XCTAssertFalse(RadioDirectoryCatalog.permitsServer(invalid), invalid)
        }
    }

    func testNewTransportAllowlistBlocksContentAndTrackingEndpoints() throws {
        for allowed in ["https://api.openverse.org/v1/audio/?q=test", "https://all.api.radio-browser.info/json/servers",
                        "https://de1.api.radio-browser.info/json/stations/search"] {
            XCTAssertTrue(URLSessionCatalogHTTPClient.isMetadataEndpoint(try XCTUnwrap(URL(string: allowed))), allowed)
        }
        for denied in ["https://api.openverse.org/v1/audio/11111111-1111-4111-8111-111111111111/",
                       "https://api.openverse.org/v1/audio%2F", "https://de1.api.radio-browser.info/json/url/id",
                       "https://evil.api.radio-browser.info.example.org/json/stations/search",
                       "https://all.api.radio-browser.info/json/stations/search",
                       "https://de1.api.radio-browser.info/json/stations/search/stream",
                       "https://de1.api.radio-browser.info/json/stations%2Fsearch"] {
            XCTAssertFalse(URLSessionCatalogHTTPClient.isMetadataEndpoint(try XCTUnwrap(URL(string: denied))), denied)
        }
    }
}
