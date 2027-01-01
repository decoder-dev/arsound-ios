import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Public, read-only discovery. Only track metadata is requested; the resulting URL
/// is an artist's page on Audius, not an audio file, preview, or download URL.
public struct AudiusCatalog {
    private let http: any CatalogHTTPClient
    private static let resultLimit = 24

    public init(http: any CatalogHTTPClient = URLSessionCatalogHTTPClient()) {
        self.http = http
    }

    /// Empty queries don't contact the service. Form-encoding preserves literal '+'.
    public func search(_ query: String) async throws -> [CatalogTrack] {
        let term = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !term.isEmpty else { return [] }
        return try await load("search", first: URLQueryItem(name: "query", value: term))
    }

    /// A finite, public chart for the current week. No credentials or local listening data.
    public func trending() async throws -> [CatalogTrack] {
        try await load("trending", first: URLQueryItem(name: "time", value: "week"))
    }

    private func load(_ collection: String, first: URLQueryItem) async throws -> [CatalogTrack] {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.audius.co"
        components.path = "/v1/tracks/" + collection
        components.queryItems = [first, URLQueryItem(name: "limit", value: String(Self.resultLimit))]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Crossound-iOS/1.1", forHTTPHeaderField: "User-Agent")
        try Task.checkCancellation()
        let data = try await http.data(for: request)
        try Task.checkCancellation()
        let page = try JSONDecoder().decode(Page.self, from: data)
        var seen = Set<String>()
        var results = [CatalogTrack]()
        for row in page.data {
            guard let track = row.item?.publicTrack, seen.insert(track.remoteID).inserted else { continue }
            results.append(track)
            if results.count == Self.resultLimit { break }
        }
        return results
    }
}

private extension AudiusCatalog {
    struct Page: Decodable { let data: [Row] }

    // One stale/malformed result shouldn't discard the rest of the response.
    struct Row: Decodable {
        let item: Item?
        init(from decoder: Decoder) { item = try? Item(from: decoder) }
    }

    struct Item: Decodable {
        struct Artist: Decodable { let name: String; let handle: String }
        struct Access: Decodable { let stream: Bool? }
        /// Any non-null condition means this is not an unrestricted public result.
        struct Condition: Decodable { init(from decoder: Decoder) {} }

        let id: String
        let title: String
        let user: Artist
        let permalink: String
        let duration: Double?
        let is_unlisted: Bool
        let is_available: Bool
        let is_stream_gated: Bool
        let is_streamable: Bool?
        let is_delete: Bool?
        let is_scheduled_release: Bool?
        let stream_conditions: Condition?
        let access_authorities: [String]?
        let allowed_api_keys: [String]?
        let access: Access?

        var publicTrack: CatalogTrack? {
            guard !is_unlisted, is_available, !is_stream_gated, is_streamable != false,
                  is_delete != true, is_scheduled_release != true, stream_conditions == nil,
                  access?.stream != false, access_authorities?.isEmpty != false, allowed_api_keys?.isEmpty != false,
                  (1...128).contains(id.utf8.count),
                  id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }),
                  let name = Self.displayText(title), let artist = Self.displayText(user.name),
                  let page = Self.pageURL(permalink, handle: user.handle)
            else { return nil }
            let seconds = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            return CatalogTrack(source: .audius, remoteID: id, title: name, artist: artist, pageURL: page, duration: seconds)
        }

        private static func displayText(_ raw: String) -> String? {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.utf8.count <= 2_048,
                  !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { return nil }
            return text
        }

        /// Construct a new canonical URL from two decoded path segments. Do not resolve
        /// an externally supplied reference against a base URL or retain any query.
        private static func pageURL(_ raw: String, handle: String) -> URL? {
            guard raw.utf8.count <= 2_048 else { return nil }
            let prefix = "https://audius.co/"
            let path: Substring
            if raw.lowercased().hasPrefix(prefix) {
                path = raw.dropFirst(prefix.count)
            } else if raw.hasPrefix("/") {
                path = raw.dropFirst()
            } else { return nil }
            let pieces = path.split(separator: "/", omittingEmptySubsequences: false)
            guard pieces.count == 2,
                  let creator = segment(pieces[0]), let slug = segment(pieces[1]),
                  creator.caseInsensitiveCompare(handle) == .orderedSame,
                  creator.utf8.count <= 64,
                  creator.utf8.allSatisfy({
                      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                          || $0 == 45 || $0 == 46 || $0 == 95
                  })
            else { return nil }
            var url = URLComponents()
            url.scheme = "https"
            url.host = "audius.co"
            url.path = "/" + creator + "/" + slug
            return url.url
        }

        private static func segment(_ raw: Substring) -> String? {
            guard let decoded = String(raw).removingPercentEncoding,
                  !decoded.isEmpty, decoded.utf8.count <= 1_024,
                  decoded != ".", decoded != "..",
                  !decoded.unicodeScalars.contains(where: {
                      CharacterSet.controlCharacters.contains($0)
                          || CharacterSet(charactersIn: "/\\?#%").contains($0)
                  })
            else { return nil }
            return decoded
        }
    }
}
