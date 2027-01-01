import Foundation

/// A verified shape for a provider-controlled web listening page, not a stream or download URL.
/// Constructing this value does not contact the provider or establish that a track is available.
public struct ProviderPlaybackRoute: Hashable, Sendable {
    public let source: CatalogSource
    public let originalPage: URL
    public let embeddedPlayerURL: URL?

    /// Accept only canonical service-page URLs coming from catalog metadata or saved references.
    /// No arbitrary URL, tracking query, credential, opaque encoded path separator or traversal
    /// crosses the boundary to Safari. The embed host, path prefix and flavor are fixed here.
    public init?(source: CatalogSource, pageURL: URL) {
        guard pageURL.baseURL == nil,
              source.permitsPage(pageURL),
              let input = URLComponents(url: pageURL, resolvingAgainstBaseURL: false),
              input.scheme == "https", let host = input.host,
              input.percentEncodedHost == host,
              input.user == nil, input.password == nil, input.port == nil,
              input.percentEncodedQuery == nil, input.fragment == nil else { return nil }

        let rawSegments = input.percentEncodedPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard rawSegments.count == 2,
              let first = Self.segment(rawSegments[0]), let second = Self.segment(rawSegments[1]) else {
            return nil
        }

        // Recreate the page with URLComponents and compare the entire serialized original
        // string, rejecting noncanonical percent escapes, authority tricks and mixed case.
        var canonical = URLComponents()
        canonical.scheme = "https"
        canonical.host = host
        canonical.path = "/" + first + "/" + second
        guard let original = canonical.url, original.absoluteString == pageURL.absoluteString else { return nil }

        switch source {
        case .audius:
            guard host == "audius.co", first.utf8.count <= 64,
                  first.utf8.allSatisfy(Self.handleByte) else { return nil }
            // Official Audius EmbedModal builds track permalinks using this path format.
            // No autoplay parameter, authorization field or arbitrary user input query.
            var embed = URLComponents()
            embed.scheme = "https"
            embed.host = "audius.co"
            embed.path = "/embed/track/" + first + "/" + second
            embed.queryItems = [URLQueryItem(name: "flavor", value: "card")]
            guard let officialPlayer = embed.url else { return nil }
            embeddedPlayerURL = officialPlayer
        case .jamendo:
            guard ["jamendo.com", "www.jamendo.com"].contains(host),
                  first == "track", let id = UInt64(second), id > 0, String(id) == second else { return nil }
            // There is no verified integrated mobile embed contract for Jamendo here.
            // Keep the user-controlled canonical provider page as its only listening route.
            embeddedPlayerURL = nil
        }

        self.source = source
        originalPage = original
    }

    private static func handleByte(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
            || byte == 45 || byte == 46 || byte == 95
    }

    private static func segment(_ raw: Substring) -> String? {
        guard let text = String(raw).removingPercentEncoding,
              !text.isEmpty, text.utf8.count <= 1_024, text != ".", text != "..",
              !text.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0)
                      || CharacterSet(charactersIn: "/\\?#%").contains($0)
                      || (0x202A...0x202E).contains($0.value)
                      || (0x2066...0x2069).contains($0.value)
              }) else { return nil }
        return text
    }
}
