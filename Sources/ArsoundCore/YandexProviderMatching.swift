import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The provider(s) disclosed by the import screen before the listener starts matching.
public enum YandexProviderMode: String, CaseIterable, Hashable, Sendable {
    case automatic, jamendo, audius
}

private enum MatchText {
    static func label(_ raw: String) -> String? {
        guard raw.utf8.count <= 2_048, !raw.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) ||
            (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value)
        }) else { return nil }
        let result = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .precomposedStringWithCanonicalMapping
        guard !result.isEmpty, result.count <= 512 else { return nil }
        return result
    }

    /// Intentionally no diacritic/punctuation stripping, transliteration, token reordering,
    /// remix/edition removal, substring matching, or fuzzy scores.
    static func equal(_ a: String, _ b: String) -> Bool {
        guard let x = label(a), let y = label(b) else { return false }
        let locale = Locale(identifier: "en_US_POSIX")
        return x.lowercased(with: locale) == y.lowercased(with: locale)
    }
}

/// Session candidates have provider attribution and an API identifier for disambiguation.
/// A confirmed library bookmark has only the user's original names and a canonical public
/// page. Never use a saved link as evidence that the remote recording is available today.
public struct YandexProviderBookmark: Hashable, Identifiable, Sendable {
    public let source: CatalogSource
    /// Only meaningful while reviewing live search results; empty on a saved page.
    public let remoteID: String
    public let title: String
    public let artist: String
    public let pageURL: URL
    public let isSavedPageOnly: Bool
    public var id: String { "\(source.rawValue):\(isSavedPageOnly ? pageURL.absoluteString : remoteID)" }

    public init(source: CatalogSource, remoteID: String, title: String, artist: String, pageURL: URL) {
        self.source = source; self.remoteID = remoteID
        self.title = title; self.artist = artist; self.pageURL = pageURL; self.isSavedPageOnly = false
    }

    fileprivate init(savedFor input: YandexTrackReference, source: CatalogSource, pageURL: URL) {
        self.source = source; self.remoteID = ""; self.title = input.title
        self.artist = input.artist; self.pageURL = pageURL; self.isSavedPageOnly = true
    }

    /// Validate the link and its association with the source input. Only live candidates
    /// have provider-returned names and a recording ID to check; no network call is implied.
    public func isValid(for input: YandexTrackReference) -> Bool {
        guard MatchText.label(title) == title, MatchText.label(artist) == artist,
              MatchText.equal(input.artist, artist), MatchText.equal(input.title, title),
              pageURL.baseURL == nil, source.permitsPage(pageURL),
              let parts = URLComponents(url: pageURL, resolvingAgainstBaseURL: false) else { return false }
        if isSavedPageOnly, title != input.title || artist != input.artist { return false }
        switch source {
        case .jamendo:
            let segment = pageURL.lastPathComponent
            guard segment.utf8.count <= 20, let n = UInt64(segment), n > 0, String(n) == segment,
                  isSavedPageOnly || remoteID == segment else { return false }
            return pageURL.absoluteString == "https://www.jamendo.com/track/" + segment
        case .audius:
            guard isSavedPageOnly || ((1...128).contains(remoteID.utf8.count) && remoteID.utf8.allSatisfy(Self.alnum)),
                  parts.scheme == "https", parts.host == "audius.co" else { return false }
            let segments = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
            guard segments.count == 3, segments[0].isEmpty,
                  let creator = String(segments[1]).removingPercentEncoding,
                  let slug = String(segments[2]).removingPercentEncoding,
                  (1...64).contains(creator.utf8.count), creator != ".", creator != "..",
                  creator.utf8.allSatisfy({ Self.alnum($0) || [45, 46, 95].contains($0) }),
                  (1...1_024).contains(slug.utf8.count), slug != ".", slug != "..",
                  !slug.unicodeScalars.contains(where: {
                      CharacterSet.controlCharacters.contains($0) ||
                      CharacterSet(charactersIn: "/\\?#%").contains($0)
                  }) else { return false }
            // Round-trip through the same URL construction as AudiusCatalog. Reject alternate
            // authorities, encoded separators, double escapes and noncanonical spellings.
            var canonical = URLComponents()
            canonical.scheme = "https"; canonical.host = "audius.co"; canonical.path = "/" + creator + "/" + slug
            return canonical.url?.absoluteString == pageURL.absoluteString
        }
    }

    private static func alnum(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    fileprivate init?(_ track: CatalogTrack, for input: YandexTrackReference) {
        guard let title = MatchText.label(track.title), let artist = MatchText.label(track.artist) else { return nil }
        self.init(source: track.source, remoteID: track.remoteID, title: title, artist: artist, pageURL: track.pageURL)
        guard isValid(for: input) else { return nil }
    }
}

public struct YandexProviderSelection: Codable, Hashable, Sendable {
    public let input: YandexTrackReference
    public let bookmark: YandexProviderBookmark
    public init(input: YandexTrackReference, bookmark: YandexProviderBookmark) {
        self.input = input; self.bookmark = bookmark
    }
    public var isValid: Bool { bookmark.isValid(for: input) }

    // The disk schema cannot contain live provider labels, recording IDs, an API response,
    // audio, or credentials. The only copied names originate in the user's own import.
    private enum CodingKeys: String, CodingKey { case input, source, pageURL }

    public func encode(to encoder: Encoder) throws {
        guard isValid else {
            throw EncodingError.invalidValue(input, .init(codingPath: encoder.codingPath,
                                                          debugDescription: "Invalid provider page bookmark"))
        }
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(input, forKey: .input)
        try box.encode(bookmark.source, forKey: .source)
        try box.encode(bookmark.pageURL, forKey: .pageURL)
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let input = try box.decode(YandexTrackReference.self, forKey: .input)
        let source = try box.decode(CatalogSource.self, forKey: .source)
        let page = try box.decode(URL.self, forKey: .pageURL)
        self.init(input: input, bookmark: .init(savedFor: input, source: source, pageURL: page))
        guard isValid else {
            throw DecodingError.dataCorruptedError(forKey: .pageURL, in: box,
                                                   debugDescription: "Invalid provider page bookmark")
        }
    }

    fileprivate var asSavedPage: Self {
        // Never sanitize a mismatching live result into a plausible saved bookmark.
        // Preserve invalid choices so mapping validation and encoding will reject them.
        guard isValid, !bookmark.isSavedPageOnly else { return self }
        return .init(input: input, bookmark: .init(savedFor: input, source: bookmark.source,
                                                   pageURL: bookmark.pageURL))
    }
}

/// Subsequence of a single source playlist. Persist only after the user confirms the preview.
public struct YandexProviderPlaylistMapping: Codable, Hashable, Sendable {
    public let referenceID: UUID
    public let selections: [YandexProviderSelection]
    public init(referenceID: UUID, selections: [YandexProviderSelection]) {
        self.referenceID = referenceID; self.selections = selections.map(\.asSavedPage)
    }
    public func withReferenceID(_ id: UUID) -> Self { .init(referenceID: id, selections: selections) }

    public func isValid(for reference: YandexPlaylistReference) -> Bool {
        guard referenceID == reference.id, YandexPlaylistImport.isCanonicalReference(reference),
              !selections.isEmpty, selections.count <= reference.tracks.count else { return false }
        // Canonical references have unique track keys. Never construct a trapping dictionary
        // from arbitrary persisted data: choose the first index if duplicates ever occur.
        let indices = Dictionary(reference.tracks.enumerated().map { ($0.element, $0.offset) },
                                 uniquingKeysWith: { first, _ in first })
        var previous = -1
        var seen = Set<URL>()
        for choice in selections {
            guard choice.isValid, let index = indices[choice.input], index > previous,
                  seen.insert(choice.bookmark.pageURL).inserted else { return false }
            previous = index
        }
        return true
    }
}

public enum YandexProviderMatchStatus: Hashable, Sendable {
    case exact(YandexProviderBookmark)
    case ambiguous([YandexProviderBookmark])
    /// All configured providers checked successfully but **none of the returned page** matched.
    case notFound
    /// No exact match among the checked results; at least one configured source was inaccessible.
    case incomplete
    case denied, unavailable, rateLimited, invalidQuery
}

public enum YandexProviderStopReason: Hashable, Sendable { case denied, unavailable, rateLimited }
public enum YandexProviderMatchError: Error, Equatable, Sendable { case invalidInput, invalidConfiguration }

public struct YandexProviderMatchRow: Hashable, Sendable {
    public let input: YandexTrackReference
    public let status: YandexProviderMatchStatus
    public let failedSources: [CatalogSource]
}

public struct YandexProviderBatch: Equatable, Sendable {
    public let rows: [YandexProviderMatchRow]
    /// First unchecked index, or the interrupted row itself so manual retry never skips a row.
    public let nextIndex: Int
    public let stopReason: YandexProviderStopReason?
}

/// Create one instance per explicit matching run. Reuse it for each 20-row chunk to keep
/// pacing and the access/availability failure cache across chunks. No media or arbitrary URLs.
/// The previously submitted title/artist, not the playlist link or a credential from another
/// provider, is the search term. Never silently retry a failed, denied or rate-limited provider.
public actor YandexProviderMatcher {
    public static let batchSize = 20
    private let clientID: String
    private let http: any CatalogHTTPClient
    private let spacing: UInt64
    private var hasRequested = false
    private var blocked: [CatalogSource: YandexProviderStopReason] = [:]
    private var fatalStop: YandexProviderStopReason?
    private var busy = false

    public init(jamendoClientID: String = "", http: any CatalogHTTPClient = URLSessionCatalogHTTPClient()) {
        self.clientID = jamendoClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.http = http; spacing = 500_000_000
    }

    // Test only: avoid real delays in deterministic tests without changing production limits.
    init(jamendoClientID: String, http: any CatalogHTTPClient, spacingNanoseconds: UInt64) {
        self.clientID = jamendoClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.http = http; spacing = spacingNanoseconds
    }

    public func match(_ tracks: [YandexTrackReference], startingAt start: Int = 0,
                      mode: YandexProviderMode = .automatic,
                      onProgress: ((Int, Int) async -> Void)? = nil,
                      onRow: ((YandexProviderMatchRow) async -> Void)? = nil) async throws -> YandexProviderBatch {
        try Task.checkCancellation()
        guard !busy, tracks.count <= YandexPlaylistImport.maxTracks,
              (0...tracks.count).contains(start) else { throw YandexProviderMatchError.invalidInput }
        let sources = try configured(mode)
        busy = true
        defer { busy = false }
        let end = min(start + Self.batchSize, tracks.count), total = end - start
        var rows: [YandexProviderMatchRow] = []
        await onProgress?(0, total)
        for i in start..<end {
            try Task.checkCancellation()
            let (row, stop) = try await matchRow(tracks[i], sources: sources)
            try Task.checkCancellation()
            rows.append(row)
            await onRow?(row)
            try Task.checkCancellation()
            if let stop { return .init(rows: rows, nextIndex: i, stopReason: stop) }
            await onProgress?(rows.count, total)
        }
        try Task.checkCancellation()
        return .init(rows: rows, nextIndex: end, stopReason: nil)
    }

    private func configured(_ mode: YandexProviderMode) throws -> [CatalogSource] {
        switch mode {
        case .audius: return [.audius]
        case .automatic where clientID.isEmpty: return [.audius]
        case .automatic, .jamendo:
            guard !clientID.isEmpty, clientID.utf8.count <= 128,
                  clientID.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                     (48...57).contains($0) || $0 == 45 || $0 == 95 })
            else { throw YandexProviderMatchError.invalidConfiguration }
            return mode == .jamendo ? [.jamendo] : [.jamendo, .audius]
        }
    }

    private func matchRow(_ input: YandexTrackReference, sources: [CatalogSource]) async throws
        -> (YandexProviderMatchRow, YandexProviderStopReason?) {
        if let stop = fatalStop { return outcome(input, sources, Self.status(for: stop), stop) }
        guard let artist = MatchText.label(input.artist), let title = MatchText.label(input.title) else {
            return outcome(input, sources, .invalidQuery)
        }
        let query = artist + " " + title
        // Audius caps by Character and Jamendo caps by UTF-8 bytes. Never truncate a title
        // or impose an English-size byte budget that would reject otherwise valid Cyrillic.
        guard query.count <= 200, query.utf8.count <= 1_024 else { return outcome(input, sources, .invalidQuery) }
        var successful = false
        for source in sources where blocked[source] == nil {
            if hasRequested && spacing > 0 { try await Task.sleep(nanoseconds: spacing) }
            try Task.checkCancellation()
            hasRequested = true
            do {
                let hits: [CatalogTrack]
                switch source {
                case .audius: hits = try await AudiusCatalog(http: http).search(query)
                case .jamendo: hits = try await JamendoCatalog(clientID: clientID, http: http).search(query)
                }
                try Task.checkCancellation()
                successful = true
                var seen = Set<String>()
                let candidates = hits.compactMap { track -> YandexProviderBookmark? in
                    guard track.source == source, let item = YandexProviderBookmark(track, for: input),
                          seen.insert(item.id).inserted else { return nil }
                    return item
                }
                if candidates.count == 1, let one = candidates.first { return outcome(input, sources, .exact(one)) }
                if candidates.count > 1 { return outcome(input, sources, .ambiguous(candidates)) }
                // A fuzzy, remix or artist-only result isn't success. Try the next independent
                // catalog explicitly permitted by the listener, even if this page wasn't empty.
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                let (reason, stopAll) = Self.classify(error)
                blocked[source] = reason
                if stopAll {
                    fatalStop = reason
                    return outcome(input, sources, Self.status(for: reason), reason)
                }
                // Denied/transient availability: skip this provider for the entire run. The
                // other explicitly selected, independent service may still have the recording.
            }
        }
        if successful {
            return outcome(input, sources, sources.contains(where: { blocked[$0] != nil }) ? .incomplete : .notFound)
        }
        let stop: YandexProviderStopReason = sources.allSatisfy { blocked[$0] == .denied } ? .denied : .unavailable
        return outcome(input, sources, Self.status(for: stop), stop)
    }

    private func outcome(_ input: YandexTrackReference, _ sources: [CatalogSource],
                         _ status: YandexProviderMatchStatus, _ stop: YandexProviderStopReason? = nil)
        -> (YandexProviderMatchRow, YandexProviderStopReason?) {
        (.init(input: input, status: status, failedSources: sources.filter { blocked[$0] != nil }), stop)
    }

    private static func status(for reason: YandexProviderStopReason) -> YandexProviderMatchStatus {
        switch reason { case .denied: return .denied; case .unavailable: return .unavailable; case .rateLimited: return .rateLimited }
    }

    /// A malformed/unsafe response or TLS problem stops the entire operation, not a reason to
    /// disclose this query elsewhere. HTTP 429 or Jamendo response code 6 is a hard stop, not
    /// a reason to keep sending bulk queries. https://developer.jamendo.com/v3.0/response-codes
    private static func classify(_ error: Error) -> (YandexProviderStopReason, Bool) {
        if let http = error as? CatalogHTTPError {
            switch http {
            case .rateLimited, .status(429): return (.rateLimited, true)
            case .status(401), .status(403), .status(451): return (.denied, false)
            case .status(let n) where n == 408 || n == 425 || (500..<600).contains(n): return (.unavailable, false)
            default: return (.unavailable, true)
            }
        }
        if let error = error as? JamendoCatalogError, case let .providerRejected(code) = error {
            switch code {
            case 5, 11, 12, 13: return (.denied, false)
            case 6: return (.rateLimited, true)
            case 1: return (.unavailable, false)
            default: return (.unavailable, true)
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
                 .dnsLookupFailed, .notConnectedToInternet, .resourceUnavailable: return (.unavailable, false)
            default: return (.unavailable, true)
            }
        }
        return (.unavailable, true)
    }
}
