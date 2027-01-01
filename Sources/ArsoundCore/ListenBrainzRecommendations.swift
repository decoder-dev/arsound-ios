import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Discovery metadata, not media. A recording link opens its MusicBrainz information page.
public struct ListenBrainzRecommendation: Identifiable, Hashable, Sendable {
    public let recordingMBID: UUID
    public let title: String
    public let artist: String

    public var id: String { recordingMBID.uuidString.lowercased() }
    public var pageURL: URL? { URL(string: "https://musicbrainz.org/recording/\(id)") }

    public init(recordingMBID: UUID, title: String, artist: String) {
        self.recordingMBID = recordingMBID
        self.title = title
        self.artist = artist
    }
}

public enum ListenBrainzRecommendationsError: Error, Equatable, Sendable {
    case invalidUsername
}

/// Reads generated public recommendation playlists for an explicitly supplied profile.
/// Does not require a token, upload Arsound listening history, or request audio.
public struct ListenBrainzRecommendations {
    private let http: any CatalogHTTPClient

    public init(http: any CatalogHTTPClient = URLSessionCatalogHTTPClient()) {
        self.http = http
    }

    /// Fetch at most three playlist details and return up to 25 unique recordings.
    /// No generated playlists, or no usable recordings in them, means an empty result.
    /// Transport, HTTP and decoding failures remain errors rather than fictitious recommendations.
    public func recommendations(for username: String) async throws -> [ListenBrainzRecommendation] {
        let handle = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\%"))
        guard !handle.isEmpty, handle.utf8.count <= 255, handle != ".", handle != "..",
              handle.rangeOfCharacter(from: forbidden) == nil,
              let component = handle.addingPercentEncoding(withAllowedCharacters: Self.segmentCharacters),
              let indexURL = URL(string: "https://api.listenbrainz.org/1/user/\(component)/playlists/recommendations")
        else { throw ListenBrainzRecommendationsError.invalidUsername }

        try Task.checkCancellation()
        let index = try await get(Directory.self, url: indexURL)
        var seenPlaylists = Set<UUID>()
        var seenRecordings = Set<UUID>()
        var results: [ListenBrainzRecommendation] = []
        for summary in index.playlists {
            guard seenPlaylists.count < 3 else { break }
            guard let mbid = Self.mbid(summary.playlist.identifier, prefix: Self.playlistPrefix),
                  seenPlaylists.insert(mbid).inserted else { continue }
            // Never follow a server-supplied URL: obtain only fixed-origin JSPF metadata.
            let playlistURL = URL(string: "https://api.listenbrainz.org/1/playlist/\(mbid.uuidString.lowercased())")!
            try Task.checkCancellation()
            let detail: Detail
            do {
                detail = try await get(Detail.self, url: playlistURL)
            } catch CatalogHTTPError.status(404) {
                // A public playlist can disappear between the index and detail requests.
                // A missing user at the index endpoint, in contrast, is an actual error.
                continue
            }
            for track in detail.playlist.track {
                guard let id = (track.identifier ?? []).lazy.compactMap({ Self.mbid($0, prefix: Self.recordingPrefix) }).first,
                      let title = Self.displayText(track.title), let artist = Self.displayText(track.creator),
                      seenRecordings.insert(id).inserted else { continue }
                results.append(.init(recordingMBID: id, title: title, artist: artist))
                if results.count == 25 { return results }
            }
        }
        return results
    }

    private func get<T: Decodable>(_ type: T.Type, url: URL) async throws -> T {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Crossound-iOS/1.1 (https://github.com/decoder-dev/arsound-ios)", forHTTPHeaderField: "User-Agent")
        let bytes = try await http.data(for: request)
        try Task.checkCancellation()
        return try JSONDecoder().decode(type, from: bytes)
    }

    private static let playlistPrefix = "https://listenbrainz.org/playlist/"
    private static let recordingPrefix = "https://musicbrainz.org/recording/"
    private static let segmentCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Accept exactly the canonical JSPF identifier, never credentials, extra path, or a redirect.
    private static func mbid(_ identifier: String?, prefix: String) -> UUID? {
        guard let identifier, identifier.hasPrefix(prefix) else { return nil }
        let suffix = String(identifier.dropFirst(prefix.count))
        guard suffix.utf8.count == 36, let uuid = UUID(uuidString: suffix),
              uuid.uuidString.caseInsensitiveCompare(suffix) == .orderedSame else { return nil }
        return uuid
    }

    private static func displayText(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 1024,
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return text
    }

    private struct Directory: Decodable { let playlists: [Summary] }
    private struct Summary: Decodable { let playlist: Metadata }
    private struct Metadata: Decodable { let identifier: String? }
    private struct Detail: Decodable { let playlist: Tracks }
    private struct Tracks: Decodable { let track: [Recording] }
    private struct Recording: Decodable {
        let title: String?
        let creator: String?
        let identifier: [String]?
    }
}
