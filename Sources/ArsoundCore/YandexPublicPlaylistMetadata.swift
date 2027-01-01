import Foundation
import CoreFoundation

/// A one-page, metadata-only import. There is deliberately no resolver for private
/// APIs, credentials, streaming URLs, or embedded executable application state.
public enum YandexPublicMetadataError: Error, Equatable, Sendable {
    case unavailable, regionUnavailable, accessDenied, rateLimited, responseTooLarge
    case invalidResponse, noPublicList, incompleteList, invalidList
}

public enum YandexPublicPlaylistMetadata {
    /// Shared between the streaming reader and parser. Public pages may contain
    /// several megabytes of unrelated markup and executable scripts.
    public static let maxResponseBytes = 32 * 1024 * 1024
    /// Separately bound each *standard metadata* script before JSON decoding.
    public static let maxStructuredBytes = 8 * 1024 * 1024

    /// Read standardized public JSON-LD when a shared playlist/album actually publishes
    /// it. Ignore all other scripts, including application state; never execute HTML.
    /// Import only a single unambiguous collection with an explicitly complete list.
    public static func parse(_ data: Data, url: URL) throws -> YandexPlaylistReference {
        guard YandexPlaylistImport.canonicalURL(url.absoluteString) == url else {
            throw YandexPublicMetadataError.invalidResponse
        }
        guard data.count <= maxResponseBytes else { throw YandexPublicMetadataError.responseTooLarge }
        try Task.checkCancellation()
        guard let html = String(data: data, encoding: .utf8) else {
            throw YandexPublicMetadataError.invalidResponse
        }
        // The public page can return HTTP 200 for a region/access block.
        let region = #"(?is)<h1\b[^>]*>\s*(?:Яндекс\s+Музыка\s*)?недоступна\s+в\s+вашем\s+регионе\s*</h1\s*>|<h1\b[^>]*>\s*(?:Yandex\s+Music\s+)?(?:is\s+)?not\s+available\s+in\s+your\s+region\s*</h1\s*>"#
        if html.range(of: region, options: .regularExpression) != nil { throw YandexPublicMetadataError.regionUnavailable }
        let scripts = try NSRegularExpression(pattern: #"(?is)<script\b([^>]*)>(.*?)</script\s*>"#)
        let jsonType = try NSRegularExpression(pattern: #"(?i)(?:^|\s)type\s*=\s*(?:"application/ld\+json"|'application/ld\+json'|application/ld\+json)(?=\s|$)"#)
        var collections: [[String: Any]] = []
        var oversizedMetadata = false
        // Enumerate lazily; do not make a separate array of every script match
        // or materialize large unrelated application-state/script bodies.
        let source = html as NSString
        let all = NSRange(location: 0, length: source.length)
        scripts.enumerateMatches(in: html, options: [.reportProgress], range: all) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            let attrsRange = match.range(at: 1), bodyRange = match.range(at: 2)
            guard attrsRange.location != NSNotFound, bodyRange.location != NSNotFound,
                  attrsRange.length <= 8_192 else { return }
            let attrs = source.substring(with: attrsRange)
            guard jsonType.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)) != nil else { return }
            // UTF-16 length is a lower bound for UTF-8 bytes for valid source text.
            // Check before allocating the body, then check its exact UTF-8 size.
            guard bodyRange.length <= maxStructuredBytes else {
                oversizedMetadata = true; stop.pointee = true; return
            }
            let body = Data(source.substring(with: bodyRange).utf8)
            guard body.count <= maxStructuredBytes else {
                oversizedMetadata = true; stop.pointee = true; return
            }
            guard let json = try? JSONSerialization.jsonObject(with: body) else { return }
            let roots = (json as? [[String: Any]]) ?? (json as? [String: Any]).map { [$0] } ?? []
            for root in roots {
                let nodes = [root] + (root["@graph"] as? [[String: Any]] ?? [])
                for node in nodes where hasType(node, url.path.hasPrefix("/album/") ? "MusicAlbum" : "MusicPlaylist") {
                    // A nested suggestion is not the selected playlist. If the source
                    // identifies itself, require the exact canonical URL requested.
                    if let suppliedURL = node["url"] {
                        guard let string = suppliedURL as? String,
                              YandexPlaylistImport.canonicalURL(string) == url else { continue }
                    }
                    collections.append(node)
                    if collections.count > 1 { stop.pointee = true; return }
                }
            }
        }
        try Task.checkCancellation()
        if oversizedMetadata { throw YandexPublicMetadataError.responseTooLarge }
        guard !collections.isEmpty else { throw YandexPublicMetadataError.noPublicList }
        guard collections.count == 1, let collection = collections.first,
              let name = collection["name"] as? String else {
            throw YandexPublicMetadataError.invalidList
        }

        let trackValue = collection["track"]
        let list = trackValue as? [String: Any]
        let records = trackValue as? [[String: Any]] ?? list?["itemListElement"] as? [[String: Any]]
        guard let records, !records.isEmpty else { throw YandexPublicMetadataError.noPublicList }
        guard records.count <= YandexPlaylistImport.maxTracks else { throw YandexPublicMetadataError.incompleteList }
        let counts = [collection["numTracks"], collection["numberOfTracks"], list?["numberOfItems"]].compactMap { $0 }
        // A visible preview is not the full collection. Require an explicit count, and
        // reject discrepancies rather than silently dropping the unseen tracks.
        guard !counts.isEmpty, counts.allSatisfy({ countValue($0) == records.count }) else {
            throw YandexPublicMetadataError.incompleteList
        }
        var references: [YandexTrackReference] = []
        for (index, record) in records.enumerated() {
            if let position = record["position"], countValue(position) != index + 1 {
                throw YandexPublicMetadataError.incompleteList
            }
            let item = hasType(record, "ListItem") ? record["item"] as? [String: Any] : record
            guard let item, hasType(item, "MusicRecording"),
                  let title = item["name"] as? String, let artist = artistName(item["byArtist"]) else {
                throw YandexPublicMetadataError.invalidList
            }
            references.append(YandexTrackReference(artist: artist, title: title))
        }
        return try YandexPlaylistImport.makeReference(title: name, urlText: url.absoluteString, tracks: references)
    }

    private static func hasType(_ item: [String: Any], _ type: String) -> Bool {
        let types = (item["@type"] as? [String]) ?? (item["@type"] as? String).map { [$0] } ?? []
        return types.contains { $0 == type || $0 == "https://schema.org/" + type || $0 == "http://schema.org/" + type }
    }

    private static func countValue(_ value: Any) -> Int? {
        // JSON Boolean is bridged as NSNumber; reject it, as well as fractional counts.
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.rounded() == n.doubleValue,
           n.doubleValue > 0, n.doubleValue <= Double(YandexPlaylistImport.maxTracks) { return n.intValue }
        if let s = value as? String, !s.isEmpty, s.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(s), n > 0 { return n }
        return nil
    }

    private static func artistName(_ value: Any?) -> String? {
        let artists = (value as? [[String: Any]]) ?? (value as? [String: Any]).map { [$0] } ?? []
        guard !artists.isEmpty, artists.count <= 20 else { return nil }
        let names = artists.compactMap { $0["name"] as? String }
        guard names.count == artists.count, names.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        return names.joined(separator: ", ")
    }
}
