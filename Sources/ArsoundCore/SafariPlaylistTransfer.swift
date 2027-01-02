import Foundation

/// User-initiated transfer from Safari's rendered page, never a claim of completeness.
/// Only the canonical playlist URL and user-reviewed artist/title metadata travel.
public enum SafariPlaylistTransfer {
    public static let prefix = "Crossound Safari Playlist v1\n"
    public static let maxBytes = 512 * 1024

    private struct Payload: Codable {
        let url: String
        let title: String
        let tracks: [YandexTrackReference]
    }

    public static func decodeJSON(_ json: String) throws -> YandexPlaylistReference {
        guard json.utf8.count <= maxBytes else { throw YandexImportError.textTooLarge }
        let data = Data(json.utf8)
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard !payload.tracks.isEmpty,
              let url = YandexPlaylistImport.canonicalURL(payload.url),
              url.absoluteString == payload.url else { throw YandexImportError.invalidReference }
        return try YandexPlaylistImport.makeReference(title: payload.title, urlText: payload.url, tracks: payload.tracks)
    }

    public static func encode(_ ref: YandexPlaylistReference) throws -> String {
        guard YandexPlaylistImport.isCanonicalReference(ref), !ref.tracks.isEmpty else {
            throw YandexImportError.invalidReference
        }
        let bytes = try JSONEncoder().encode(Payload(url: ref.url.absoluteString, title: ref.title, tracks: ref.tracks))
        guard bytes.count <= maxBytes, let json = String(data: bytes, encoding: .utf8) else {
            throw YandexImportError.textTooLarge
        }
        return prefix + json
    }

    public static func decode(_ text: String) throws -> YandexPlaylistReference {
        guard text.hasPrefix(prefix) else { throw YandexImportError.invalidReference }
        return try decodeJSON(String(text.dropFirst(prefix.count)))
    }
}
