import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Public discovery sources are intentionally distinct from the owned-file playback library.
public enum CatalogSource: String, Codable, Hashable, Sendable {
    case audius, jamendo
    public var name: String {
        switch self {
        case .audius: return "Audius"
        case .jamendo: return "Jamendo"
        }
    }

    /// Permit only canonical service pages. Never return an audio URL, credentials or tracking data.
    public func permitsPage(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil,
              !components.path.isEmpty, components.path != "/", url.absoluteString.utf8.count <= 2048
        else { return false }
        let path = components.path.split(separator: "/", omittingEmptySubsequences: true)
        guard components.path == "/" + path.joined(separator: "/"),
              !path.contains(where: { $0 == "." || $0 == ".." || $0.contains("\\") }),
              !components.path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        switch self {
        case .audius: return host == "audius.co" && path.count == 2
        case .jamendo:
            guard (host == "www.jamendo.com" || host == "jamendo.com"), path.count == 2,
                  path.first == "track", let id = UInt64(path[1]), id > 0 else { return false }
            return String(id) == path[1]
        }
    }
}

public struct CatalogTrack: Hashable, Identifiable, Sendable {
    public let source: CatalogSource
    public let remoteID: String
    public let title: String
    public let artist: String
    public let pageURL: URL
    public let duration: TimeInterval?
    public var id: String { "\(source.rawValue):\(remoteID)" }

    public init(source: CatalogSource, remoteID: String, title: String, artist: String,
                pageURL: URL, duration: TimeInterval? = nil) {
        self.source = source
        self.remoteID = remoteID
        self.title = title
        self.artist = artist
        self.pageURL = pageURL
        self.duration = duration
    }

    public var hasValidPage: Bool { source.permitsPage(pageURL) }
}

public protocol CatalogHTTPClient {
    func data(for request: URLRequest) async throws -> Data
}

public enum CatalogHTTPError: Error, Equatable, Sendable {
    case invalidRequest, invalidResponse, excessiveResponse, rateLimited, status(Int)
}

/// Keep discovery data only for the current session, not in the file cache or library.
/// No redirects (including to media URLs); no cookies, credentials, or persistent cache.
public final class URLSessionCatalogHTTPClient: CatalogHTTPClient, @unchecked Sendable {
    private final class RedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        session = URLSession(configuration: config, delegate: RedirectBlocker(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    /// Central allowlist prevents accidental future calls to media, uploads, private endpoints or
    /// arbitrary redirects, even when using a valid provider hostname.
    static func isMetadataEndpoint(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil else { return false }
        switch url.host {
        case "api.audius.co": return ["/v1/tracks/search", "/v1/tracks/trending"].contains(url.path)
        case "api.jamendo.com":
            guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath else {
                return false
            }
            return ["/v3.0/tracks", "/v3.0/tracks/", "/v3.0/tracks/similar", "/v3.0/tracks/similar/"].contains(path)
        case "api.listenbrainz.org":
            let parts = url.path.split(separator: "/")
            if parts.count == 3 && parts[0] == "1" && parts[1] == "playlist" {
                return UUID(uuidString: String(parts[2])) != nil
            }
            return parts.count == 5 && parts[0] == "1" && parts[1] == "user" &&
                parts[3] == "playlists" && parts[4] == "recommendations" && !parts[2].isEmpty
        case "api.openverse.org":
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath == "/v1/audio/"
        case "all.api.radio-browser.info":
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath == "/json/servers"
        default:
            return RadioDirectoryCatalog.permitsServer(url.host ?? "") &&
                URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath == "/json/stations/search"
        }
    }

    public func data(for request: URLRequest) async throws -> Data {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil, url.fragment == nil, Self.isMetadataEndpoint(url),
              (request.httpMethod ?? "GET") == "GET" else { throw CatalogHTTPError.invalidRequest }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CatalogHTTPError.invalidResponse }
        if http.statusCode == 429 { throw CatalogHTTPError.rateLimited }
        guard (200..<300).contains(http.statusCode) else { throw CatalogHTTPError.status(http.statusCode) }
        guard let type = http.mimeType?.lowercased(), type == "application/json" || type.hasSuffix("+json") else {
            throw CatalogHTTPError.invalidResponse
        }
        guard data.count <= 3_000_000 else { throw CatalogHTTPError.excessiveResponse }
        return data
    }
}
