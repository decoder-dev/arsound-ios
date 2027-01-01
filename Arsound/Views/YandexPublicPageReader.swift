import ArsoundCore
import Foundation

/// Request only the exact anonymous public page, on the user's own connection.
/// Never use cookies, authentication, referrals, redirects, JS, or media requests.
enum YandexPublicPageReader {
    private final class RedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func read(_ url: URL) async throws -> YandexPlaylistReference {
        guard YandexPlaylistImport.canonicalURL(url.absoluteString) == url else {
            throw YandexPublicMetadataError.invalidResponse
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-testing") {
            if ProcessInfo.processInfo.arguments.contains("-yandex-public-region-denied") {
                return try YandexPublicPlaylistMetadata.parse(
                    Data("<h1>Яндекс Музыка\nнедоступна в вашем регионе</h1>".utf8), url: url)
            }
            guard ProcessInfo.processInfo.arguments.contains("-yandex-public-fixture") else {
                throw YandexPublicMetadataError.noPublicList
            }
            let html = """
            <script type="application/ld+json">
            {"@context":"https://schema.org","@type":"MusicPlaylist","name":"Public Fixture",
            "numTracks":2,"track":[
            {"@type":"MusicRecording","name":"Catalog Fixture","byArtist":{"name":"Fixture Artist"}},
            {"@type":"MusicRecording","name":"Missing Fixture","byArtist":{"name":"Missing Artist"}}]}
            </script>
            """
            // Regress the real-device 4 MiB limit failure with a large synthetic
            // page containing unrelated state markup before the standard JSON-LD.
            let prefix = "<script type='application/json'>"
                + String(repeating: " ", count: 5 * 1024 * 1024) + "</script>"
            return try YandexPublicPlaylistMetadata.parse(Data((prefix + html).utf8), url: url)
        }
        #endif
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: RedirectBlocker(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("text/html, application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw YandexPublicMetadataError.invalidResponse }
        switch http.statusCode {
        case 200: break
        case 401, 403, 404, 451: throw YandexPublicMetadataError.accessDenied
        case 429: throw YandexPublicMetadataError.rateLimited
        default: throw YandexPublicMetadataError.unavailable
        }
        guard ["text/html", "application/xhtml+xml"].contains(http.mimeType?.lowercased() ?? "") else {
            throw YandexPublicMetadataError.invalidResponse
        }
        let limit = YandexPublicPlaylistMetadata.maxResponseBytes
        guard http.expectedContentLength <= Int64(limit) else { throw YandexPublicMetadataError.responseTooLarge }
        // Avoid appending each individual byte to Data on large pages. Retain
        // a bounded chunk and enforce the total limit on the decoded body.
        var data = Data(), chunk = [UInt8]()
        chunk.reserveCapacity(32 * 1024)
        for try await byte in bytes {
            guard data.count + chunk.count < limit else { throw YandexPublicMetadataError.responseTooLarge }
            chunk.append(byte)
            if chunk.count == 32 * 1024 {
                try Task.checkCancellation()
                data.append(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
            }
        }
        data.append(contentsOf: chunk)
        try Task.checkCancellation()
        // Parse on the asynchronous caller rather than the UI thread.
        return try YandexPublicPlaylistMetadata.parse(data, url: url)
    }
}
