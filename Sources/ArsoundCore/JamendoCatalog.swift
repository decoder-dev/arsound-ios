import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Errors intentionally contain no request URLs, client IDs, or server-supplied messages.
public enum JamendoCatalogError: Error, Equatable, Sendable {
    case missingClientID
    case invalidClientID
    case invalidTrackID
    case queryTooLong
    case invalidResponse
    case providerRejected(code: Int)
}

/// Read-only access to Jamendo's v3 track catalogue. This client requests only JSON and
/// does not model, fetch or cache audio, artwork, downloads, lyrics or waveforms. The sole
/// external destination it exposes is Jamendo's public page for the returned numeric ID.
public struct JamendoCatalog {
    private let clientID: String
    private let http: any CatalogHTTPClient
    private static let limit = 25

    public init(clientID: String, http: any CatalogHTTPClient = URLSessionCatalogHTTPClient()) {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.http = http
    }

    /// Search across title, album, artist and tags in the provider's relevance order.
    /// Blank input isn't an implicit network request or an all-catalogue query.
    public func search(_ query: String) async throws -> [CatalogTrack] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        guard term.utf8.count <= 1_024 else { throw JamendoCatalogError.queryTooLong }
        return try await fetch(.tracks([.init(name: "search", value: term),
                                        .init(name: "order", value: "relevance")]))
    }

    /// Jamendo's own weekly popularity ranking, not a local playback-history upload.
    public func trending() async throws -> [CatalogTrack] {
        try await fetch(.tracks([.init(name: "order", value: "popularity_week")]))
    }

    /// Ask Jamendo for recordings similar to a single explicitly selected Jamendo track.
    /// Preserves the provider's similarity ranking, excluding the seed itself. Neither local
    /// library data nor listening activity is needed. A track's remoteID is not its display ID.
    public func similar(to trackID: String) async throws -> [CatalogTrack] {
        guard Self.canonicalNumber(trackID) != nil else { throw JamendoCatalogError.invalidTrackID }
        return try await fetch(.similar(trackID))
    }

    private enum Endpoint {
        case tracks([URLQueryItem])
        case similar(String)
    }

    private static func canonicalNumber(_ id: String) -> UInt64? {
        guard id.utf8.count <= 20, let number = UInt64(id), number > 0, String(number) == id
        else { return nil }
        return number
    }

    private func fetch(_ endpoint: Endpoint) async throws -> [CatalogTrack] {
        guard !clientID.isEmpty else { throw JamendoCatalogError.missingClientID }
        guard clientID.utf8.count <= 128,
              clientID.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || $0 == 45 || $0 == 95 })
        else { throw JamendoCatalogError.invalidClientID }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.jamendo.com"
        var items: [URLQueryItem] = [.init(name: "client_id", value: clientID),
                                     .init(name: "format", value: "json"),
                                     .init(name: "limit", value: String(Self.limit))]
        var seen = Set<String>()
        switch endpoint {
        case .tracks(let filters):
            components.path = "/v3.0/tracks/"
            // The tracks endpoint otherwise silently omits singles. This parameter is
            // not defined for /tracks/similar, which already returns relevance order.
            items.append(.init(name: "type", value: "single albumtrack"))
            items += filters
        case .similar(let seed):
            components.path = "/v3.0/tracks/similar/"
            items.append(.init(name: "id", value: seed))
            seen.insert(seed)
        }
        components.queryItems = items
        // Preserve literal + in search terms on form-style query parsers.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw JamendoCatalogError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        try Task.checkCancellation()
        let data: Data
        do {
            data = try await http.data(for: request)
        } catch let error as URLError {
            if Task.isCancelled || error.code == .cancelled { throw CancellationError() }
            // A URLSession error can include the full failing URL and client_id in userInfo.
            throw URLError(error.code)
        }
        try Task.checkCancellation()

        // Jamendo can return HTTP 200 with a business error in headers.code/status.
        // Never allow an error envelope to masquerade as an empty successful chart.
        guard data.count <= 2_000_000, let envelope = try? JSONDecoder().decode(Envelope.self, from: data)
        else { throw JamendoCatalogError.invalidResponse }
        guard envelope.headers.code == 0, envelope.headers.status == "success" else {
            throw JamendoCatalogError.providerRejected(code: envelope.headers.code)
        }
        guard let results = envelope.results else { throw JamendoCatalogError.invalidResponse }
        var tracks: [CatalogTrack] = []
        for element in results {
            guard let row = element.row, let number = Self.canonicalNumber(row.id),
                  let title = Self.displayText(row.name),
                  let artist = Self.displayText(row.artist_name), seen.insert(row.id).inserted,
                  // Generate the documented /track/<id> page with a fixed authority instead
                  // of forwarding URLs from a response (including shareurl and shorturl).
                  let page = URL(string: "https://www.jamendo.com/track/\(number)")
            else { continue }
            let duration = row.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            tracks.append(CatalogTrack(source: .jamendo, remoteID: row.id, title: title,
                                       artist: artist, pageURL: page, duration: duration))
            if tracks.count == Self.limit { break }
        }
        try Task.checkCancellation()
        return tracks
    }

    /// Keep a bad record from swallowing a good page, or a control-heavy label from
    /// breaking a row. Visible artist and title are required for per-item attribution.
    private static func displayText(_ value: String) -> String? {
        let title = value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !title.isEmpty, title.utf8.count <= 1_024,
              !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        return title
    }

    private struct Envelope: Decodable {
        let headers: Headers
        let results: [RowElement]?
    }

    private struct Headers: Decodable {
        let status: String
        let code: Int
    }

    private struct RowElement: Decodable {
        let row: Row?
        init(from decoder: Decoder) throws { row = try? Row(from: decoder) }
    }

    private struct Row: Decodable {
        let id: String
        let name: String
        let artist_name: String
        let duration: Double?
    }
}
