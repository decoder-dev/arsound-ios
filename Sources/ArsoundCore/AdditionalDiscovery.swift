import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Discovery indexes, never playable or downloadable media. Only user-selected
/// source webpages leave Crossound; the returned media URL fields are not decoded.
public struct OpenverseMusicResult: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let title: String
    public let creator: String
    public let source: String
    public let license: String
    public var page: URL { URL(string: "https://openverse.org/audio/" + id.uuidString.lowercased())! }
}

public enum AdditionalDiscoveryError: Error, Equatable, Sendable {
    case invalidQuery, invalidResponse, noDirectoryServer
}

public struct OpenverseMusicCatalog {
    private let http: any CatalogHTTPClient
    public init(http: any CatalogHTTPClient = URLSessionCatalogHTTPClient()) { self.http = http }

    public func search(_ input: String) async throws -> [OpenverseMusicResult] {
        let term = try DiscoveryMetadata.query(input)
        guard !term.isEmpty else { return [] }
        let data = try await DiscoveryMetadata.get(host: "api.openverse.org", path: "/v1/audio/",
            items: [("q", term), ("category", "music"), ("page_size", "20")], http: http)
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw AdditionalDiscoveryError.invalidResponse
        }
        var seen = Set<UUID>()
        let rows: [OpenverseMusicResult] = envelope.results.compactMap { element in
            guard let row = element.row, row.category == "music", row.mature != true,
                  let id = UUID(uuidString: row.id),
                  let title = DiscoveryMetadata.text(row.title),
                  let creator = DiscoveryMetadata.text(row.creator),
                  let source = DiscoveryMetadata.text(row.source),
                  let license = Self.license(row.license, version: row.license_version),
                  seen.insert(id).inserted else { return nil }
            return .init(id: id, title: title, creator: creator, source: source, license: license)
        }
        try Task.checkCancellation()
        return Array(rows.prefix(20))
    }

    private static func license(_ code: String, version: String?) -> String? {
        let code = code.lowercased()
        if code == "pdm" { return "Public Domain Mark" }
        if code == "cc0" { return "CC0" }
        guard ["by", "by-sa", "by-nd", "by-nc", "by-nc-sa", "by-nc-nd"].contains(code),
              let version, ["1.0", "2.0", "2.5", "3.0", "4.0"].contains(version) else { return nil }
        return "CC " + code.uppercased() + " " + version
    }

    private struct Envelope: Decodable { let results: [Element] }
    private struct Element: Decodable {
        let row: Row?
        init(from decoder: Decoder) throws { row = try? Row(from: decoder) }
    }
    private struct Row: Decodable {
        let id: String
        let title, creator, source, license: String
        let license_version: String?
        let category: String?
        let mature: Bool?
    }
}

public struct RadioDirectoryStation: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let countryCode: String
    public let homepage: URL
    /// Directory-reported labels; not measured by Crossound.
    public let codec: String?
    public let bitrate: Int?
}

/// Read-only public station directory. No stream URL, playback tracking, station
/// click endpoint, geolocation lookup, or proxy. A new search discovers servers
/// from the official directory, never follows the returned IP addresses.
public struct RadioDirectoryCatalog {
    private let http: any CatalogHTTPClient
    public init(http: any CatalogHTTPClient = URLSessionCatalogHTTPClient()) { self.http = http }

    static func permitsServer(_ host: String) -> Bool {
        let suffix = ".api.radio-browser.info"
        guard host.hasSuffix(suffix), host == host.lowercased() else { return false }
        let label = host.dropLast(suffix.count)
        return !label.isEmpty && label.count <= 30 && label.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45
        } && label.first != "-" && label.last != "-"
    }

    /// The public homepage field is community-maintained, not a verified stream.
    /// Restrict it to HTTPS origins (no paths, queries, local names, or IPs).
    static func homepage(_ value: String) -> URL? {
        guard value.utf8.count <= 512,
              let parts = URLComponents(string: value), parts.scheme == "https",
              let host = parts.host, host == parts.percentEncodedHost,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
              !host.hasSuffix("."), host.utf8.count <= 253 else { return nil }
        let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2,
              let last = labels.last, last.count >= 2,
              last.utf8.allSatisfy({ (97...122).contains($0) }),
              !["local", "localhost", "internal", "lan", "test", "invalid", "example", "onion"].contains(String(last)),
              labels.allSatisfy({ part in
                  !part.isEmpty && part.count <= 63 && part.first != "-" && part.last != "-" &&
                  part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }) else { return nil }
        var safe = URLComponents()
        safe.scheme = "https"
        safe.host = host.lowercased()
        safe.path = "/"
        return safe.url
    }

    public func search(_ name: String = "", russiaOnly: Bool = true) async throws -> [RadioDirectoryStation] {
        let term = try DiscoveryMetadata.query(name)
        let list = try await DiscoveryMetadata.get(host: "all.api.radio-browser.info",
            path: "/json/servers", items: [], http: http)
        guard let decoded = try? JSONDecoder().decode([Server].self, from: list) else {
            throw AdditionalDiscoveryError.invalidResponse
        }
        let servers = Set(decoded.compactMap(\.name).filter(Self.permitsServer)).sorted()
        guard !servers.isEmpty else { throw AdditionalDiscoveryError.noDirectoryServer }
        var items = [("hidebroken", "true"), ("order", "votes"), ("reverse", "true"), ("limit", "75")]
        if russiaOnly { items.append(("countrycode", "RU")) }
        if !term.isEmpty { items.append(("name", term)) }
        // Each mirror is the same public index. Try another only for genuine
        // availability failures, never access denial, malformed data or rate limits.
        var lastError: Error = AdditionalDiscoveryError.noDirectoryServer
        for server in servers.shuffled().prefix(3) {
            do {
                let data = try await DiscoveryMetadata.get(host: server,
                    path: "/json/stations/search", items: items, http: http)
                return try Self.decode(data, russiaOnly: russiaOnly)
            } catch {
                try Task.checkCancellation()
                guard Self.retryable(error) else { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    private static func retryable(_ error: Error) -> Bool {
        if let status = error as? CatalogHTTPError, case .status(let code) = status {
            return (500..<600).contains(code)
        }
        guard let issue = error as? URLError else { return false }
        return [.timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed].contains(issue.code)
    }

    static func decode(_ data: Data, russiaOnly: Bool) throws -> [RadioDirectoryStation] {
        guard let decoded = try? JSONDecoder().decode([Element].self, from: data) else {
            throw AdditionalDiscoveryError.invalidResponse
        }
        var seen = Set<UUID>()
        let rows: [RadioDirectoryStation] = decoded.compactMap { element in
            guard let row = element.row, let id = UUID(uuidString: row.stationuuid),
                  let name = DiscoveryMetadata.text(row.name),
                  let page = Self.homepage(row.homepage), let country = row.countrycode,
                  country.utf8.count == 2, country.utf8.allSatisfy({ (65...90).contains($0) }),
                  !russiaOnly || country == "RU", seen.insert(id).inserted else { return nil }
            let codec = row.codec.flatMap(DiscoveryMetadata.text)
            let bitrate = row.bitrate.flatMap { (1...10_000).contains($0) ? $0 : nil }
            return .init(id: id, name: name, countryCode: country, homepage: page, codec: codec, bitrate: bitrate)
        }
        try Task.checkCancellation()
        return Array(rows.prefix(50))
    }

    private struct Server: Decodable { let name: String? }
    private struct Element: Decodable {
        let row: Row?
        init(from decoder: Decoder) throws { row = try? Row(from: decoder) }
    }
    private struct Row: Decodable {
        let stationuuid, name, homepage: String
        let countrycode, codec: String?
        let bitrate: Int?
    }
}

private enum DiscoveryMetadata {
    static func text(_ input: String) -> String? {
        let value = input.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !value.isEmpty, value.utf8.count <= 1024,
              !value.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) ||
                  (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value)
              }) else { return nil }
        return value
    }

    static func query(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 256, value.count <= 200,
              value.isEmpty || text(value) != nil else { throw AdditionalDiscoveryError.invalidQuery }
        return value
    }

    static func get(host: String, path: String, items: [(String, String)],
                    http: any CatalogHTTPClient) async throws -> Data {
        try Task.checkCancellation()
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = host; parts.path = path
        if !items.isEmpty {
            parts.queryItems = items.map { .init(name: $0.0, value: $0.1) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = parts.url, URLSessionCatalogHTTPClient.isMetadataEndpoint(url) else {
            throw CatalogHTTPError.invalidRequest
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Crossound/1.1.3 (metadata discovery)", forHTTPHeaderField: "User-Agent")
        let data = try await http.data(for: request)
        try Task.checkCancellation()
        guard data.count <= 3_000_000 else { throw CatalogHTTPError.excessiveResponse }
        return data
    }
}
