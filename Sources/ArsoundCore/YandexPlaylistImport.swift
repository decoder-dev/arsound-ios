import Foundation

/// User-supplied metadata only. A reference is not downloadable or playable media.
public struct YandexTrackReference: Codable, Hashable, Identifiable, Sendable {
    public let artist: String
    public let title: String
    public var id: Self { self }

    public init(artist: String, title: String) {
        self.artist = artist
        self.title = title
    }
}

/// A bookmark plus the optional ordered track names pasted by its owner. No service is contacted
/// to resolve the URL: its shape can be checked offline, but its existence or visibility cannot.
public struct YandexPlaylistReference: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let url: URL
    public let tracks: [YandexTrackReference]

    public init(id: UUID = UUID(), title: String, url: URL, tracks: [YandexTrackReference] = []) {
        self.id = id
        self.title = title
        self.url = url
        self.tracks = tracks
    }
}

public struct YandexMatchReport: Equatable, Sendable {
    public let matchedTrackIDs: [UUID]
    public let unmatched: [YandexTrackReference]
    public let ambiguous: [YandexTrackReference]
}

public enum YandexImportError: Error, Equatable, Sendable {
    case invalidURL, invalidTitle, invalidLine(Int), tooManyTracks, textTooLarge
    case noMatches, libraryChanged, invalidReference
}

/// All operations are local. Nothing in this importer makes a request, resolves a redirect,
/// reads account credentials, or turns a public web page into an audio source.
public enum YandexPlaylistImport {
    public static let maxTracks = 1_000
    public static let maxTextBytes = 256 * 1_024
    private static let host = "music.yandex.ru"
    private static let trackingKeys: Set<String> = [
        "utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term", "ref_id"
    ]
    private static let foldLocale = Locale(identifier: "en_US_POSIX")

    /// Accept deliberate playlist/album routes only. Reconstruct the public URL from an exact
    /// ASCII authority and known path components; no query, fragment or credentials survive.
    /// Parse the raw string before Foundation can normalize a backslash or escaped separator.
    public static func canonicalURL(_ input: String) -> URL? {
        guard input.utf8.count <= 4_096 else { return nil }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.allSatisfy({ (0x21...0x7E).contains($0) }),
              !value.contains("#"), !value.contains("\\"), !value.contains("%"),
              let schemeEnd = value.range(of: "://"),
              value[..<schemeEnd.lowerBound].lowercased() == "https" else { return nil }
        let authorityAndRest = value[schemeEnd.upperBound...]
        guard let slash = authorityAndRest.firstIndex(of: "/"),
              authorityAndRest[..<slash].lowercased() == host else { return nil }
        let parts = authorityAndRest[slash...].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard validTrackingQuery(parts[1]) else { return nil }
        }
        var segments = parts[0].dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        if segments.last?.isEmpty == true { segments.removeLast() }
        let path: String
        switch segments.count {
        case 2 where segments[0] == "playlists":
            // Current shares use UUIDs; the public "Liked" permalink has an lk. prefix.
            let supplied = segments[1]
            let prefix = supplied.hasPrefix("lk.") ? "lk." : ""
            let rawID = supplied.dropFirst(prefix.count)
            guard rawID.utf8.count == 36, let id = UUID(uuidString: String(rawID)),
                  id.uuidString.lowercased() == rawID.lowercased() else { return nil }
            path = "/playlists/" + prefix + id.uuidString.lowercased()
        case 4 where segments[0] == "users" && segments[2] == "playlists":
            let login = segments[1]
            guard !login.isEmpty, login.utf8.count <= 128,
                  let first = login.utf8.first, isAlphanumeric(first),
                  login.utf8.allSatisfy({ isAlphanumeric($0) || [45, 46, 95].contains($0) }),
                  !login.contains(".."), isNumber(segments[3]) else { return nil }
            path = "/users/\(login)/playlists/\(segments[3])"
        case 2 where segments[0] == "album":
            guard isNumber(segments[1]) else { return nil }
            path = "/album/\(segments[1])"
        default: return nil
        }
        return URL(string: "https://" + host + path)
    }

    private static func validTrackingQuery(_ query: Substring) -> Bool {
        guard !query.isEmpty else { return false }
        var seen = Set<String>()
        for item in query.split(separator: "&", omittingEmptySubsequences: false) {
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, !pair[1].isEmpty, pair[1].utf8.count <= 128,
                  trackingKeys.contains(String(pair[0])), seen.insert(String(pair[0])).inserted,
                  pair[1].utf8.allSatisfy({ isAlphanumeric($0) || [45, 46, 95, 126].contains($0) }) else {
                return false
            }
        }
        return true
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func isNumber(_ s: Substring) -> Bool {
        !s.isEmpty && s.utf8.count <= 19 && s.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// Collapse whitespace and normalize Unicode composition, but preserve accents, punctuation,
    /// parenthetical recording versions, and the difference between е and ё.
    private static func cleaned(_ string: String) -> String {
        string.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").precomposedStringWithCanonicalMapping
    }

    private static func acceptable(_ text: String, limit: Int) -> Bool {
        guard !text.isEmpty, text.utf8.count <= limit * 4, text.count <= limit else { return false }
        return !text.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0)
                || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value)
        }
    }

    private static func signature(artist: String, title: String) -> YandexTrackReference {
        YandexTrackReference(artist: cleaned(artist).lowercased(with: foldLocale),
                             title: cleaned(title).lowercased(with: foldLocale))
    }

    /// Common validation for structured export rows and plain text. Count physical inputs
    /// before deduplication so a repeated row cannot bypass the 1,000-row resource limit.
    struct TrackCollector {
        private var seen = Set<YandexTrackReference>()
        private var remainingBytes = YandexPlaylistImport.maxTextBytes
        private var remainingNormalizedBytes = YandexPlaylistImport.maxTextBytes
        private var count = 0
        private(set) var result: [YandexTrackReference] = []

        init() {}

        mutating func append(artist: String, title: String, row: Int) throws {
            count += 1
            guard count <= YandexPlaylistImport.maxTracks else { throw YandexImportError.tooManyTracks }
            for field in [artist, title] {
                let bytes = field.utf8.count
                guard bytes <= remainingBytes else { throw YandexImportError.textTooLarge }
                remainingBytes -= bytes
            }
            let artist = YandexPlaylistImport.cleaned(artist), title = YandexPlaylistImport.cleaned(title)
            guard YandexPlaylistImport.acceptable(artist, limit: 512), YandexPlaylistImport.acceptable(title, limit: 512) else {
                throw YandexImportError.invalidLine(row)
            }
            if seen.insert(YandexPlaylistImport.signature(artist: artist, title: title)).inserted {
                // A few Unicode scalars expand under NFC; the persisted representation,
                // not only the raw input, must fit the snapshot's metadata budget.
                let bytes = artist.utf8.count + title.utf8.count
                guard bytes <= remainingNormalizedBytes else { throw YandexImportError.textTooLarge }
                remainingNormalizedBytes -= bytes
                result.append(YandexTrackReference(artist: artist, title: title))
            }
        }
    }

    /// Each nonblank row is "Artist — Title", "Artist – Title", or "Artist - Title". The first
    /// spaced separator wins, so a further dash in the title is preserved. Invalid rows are
    /// reported by their original 1-based line number rather than silently dropped.
    public static func parse(_ text: String) throws -> [YandexTrackReference] {
        guard text.utf8.count <= maxTextBytes else { throw YandexImportError.textTooLarge }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        var collector = TrackCollector()
        for (index, line) in lines.enumerated() {
            let value = cleaned(String(line))
            guard !value.isEmpty else { continue }
            let separators = [" — ", " – ", " - "].compactMap { value.range(of: $0) }
            guard let separator = separators.min(by: { $0.lowerBound < $1.lowerBound }) else {
                throw YandexImportError.invalidLine(index + 1)
            }
            try collector.append(artist: String(value[..<separator.lowerBound]),
                                 title: String(value[separator.upperBound...]), row: index + 1)
        }
        return collector.result
    }

    public static func makeReference(title: String, urlText: String, trackText: String = "") throws -> YandexPlaylistReference {
        let (name, url) = try validatedTitleAndURL(title, urlText)
        return YandexPlaylistReference(title: name, url: url, tracks: try parse(trackText))
    }

    /// Keep structured artist/title boundaries intact: a dash in an artist name is not
    /// a delimiter. Apply the same Unicode, ordering, duplicate and size rules as pasted text.
    public static func makeReference(title: String, urlText: String, tracks: [YandexTrackReference]) throws -> YandexPlaylistReference {
        let (name, url) = try validatedTitleAndURL(title, urlText)
        return YandexPlaylistReference(title: name, url: url, tracks: try normalizedTracks(tracks))
    }

    /// Validate a standalone list without inventing a source URL or converting it to text.
    public static func normalizedTracks(_ tracks: [YandexTrackReference]) throws -> [YandexTrackReference] {
        guard tracks.count <= maxTracks else { throw YandexImportError.tooManyTracks }
        var collector = TrackCollector()
        for (index, track) in tracks.enumerated() {
            try collector.append(artist: track.artist, title: track.title, row: index + 1)
        }
        return collector.result
    }

    private static func validatedTitleAndURL(_ title: String, _ urlText: String) throws -> (String, URL) {
        guard let url = canonicalURL(urlText) else { throw YandexImportError.invalidURL }
        guard title.utf8.count <= 1_024 else { throw YandexImportError.invalidTitle }
        let name = cleaned(title)
        guard acceptable(name, limit: 256) else { throw YandexImportError.invalidTitle }
        return (name, url)
    }

    /// Revalidate even decoded metadata before persisting it. A different or expiring URL,
    /// duplicate track identities, and fields that could not come from the importer are rejected.
    public static func isCanonicalReference(_ reference: YandexPlaylistReference) -> Bool {
        guard reference.url.baseURL == nil,
              canonicalURL(reference.url.absoluteString)?.absoluteString == reference.url.absoluteString,
              acceptable(reference.title, limit: 256), cleaned(reference.title) == reference.title,
              reference.tracks.count <= maxTracks else { return false }
        var bytes = 0
        var seen = Set<YandexTrackReference>()
        for track in reference.tracks {
            guard acceptable(track.artist, limit: 512), acceptable(track.title, limit: 512),
                  cleaned(track.artist) == track.artist, cleaned(track.title) == track.title,
                  seen.insert(signature(artist: track.artist, title: track.title)).inserted else { return false }
            bytes += track.artist.utf8.count + track.title.utf8.count
            guard bytes <= maxTextBytes else { return false }
        }
        return true
    }

    /// No network and no fuzzy guesses. Multiple distinct local files with the same metadata
    /// are ambiguous, not a match. Keep source order; never add a local ID more than once.
    public static func match(_ requested: [YandexTrackReference], library: [Track]) -> YandexMatchReport {
        var needed = Set<YandexTrackReference>()
        var ordered: [(source: YandexTrackReference, key: YandexTrackReference)] = []
        for entry in requested {
            let key = signature(artist: entry.artist, title: entry.title)
            if needed.insert(key).inserted { ordered.append((entry, key)) }
        }
        // A link without track text should not scan a large library during a SwiftUI redraw.
        guard !ordered.isEmpty else { return YandexMatchReport(matchedTrackIDs: [], unmatched: [], ambiguous: []) }
        var firstID: [YandexTrackReference: UUID] = [:]
        var conflicts = Set<YandexTrackReference>()
        for local in library {
            let key = signature(artist: local.artist, title: local.title)
            guard !key.artist.isEmpty, !key.title.isEmpty, needed.contains(key) else { continue }
            if let id = firstID[key] {
                if id != local.id { conflicts.insert(key) }
            } else {
                firstID[key] = local.id
            }
        }
        var ids: [UUID] = [], unmatched: [YandexTrackReference] = [], ambiguous: [YandexTrackReference] = []
        var seenIDs = Set<UUID>()
        for (entry, key) in ordered {
            guard let id = firstID[key] else { unmatched.append(entry); continue }
            guard !conflicts.contains(key) else { ambiguous.append(entry); continue }
            if seenIDs.insert(id).inserted { ids.append(id) }
        }
        return YandexMatchReport(matchedTrackIDs: ids, unmatched: unmatched, ambiguous: ambiguous)
    }
}
