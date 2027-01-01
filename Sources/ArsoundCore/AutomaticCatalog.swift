import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One submitted discovery action. Results retain the attribution of the first
/// catalogue with usable public metadata; this is not a combined search index.
public struct AutomaticCatalogResult: Equatable, Sendable {
    public let tracks: [CatalogTrack]
    public let selectedSource: CatalogSource?
    public let attemptedSources: [CatalogSource]
    /// Ordered subset of attemptedSources which could not answer (not empty results).
    public let failedSources: [CatalogSource]

    public init(tracks: [CatalogTrack], selectedSource: CatalogSource?,
                attemptedSources: [CatalogSource], failedSources: [CatalogSource]) {
        self.tracks = tracks
        self.selectedSource = selectedSource
        self.attemptedSources = attemptedSources
        self.failedSources = failedSources
    }
}

/// Carries neither the query nor transport errors, which may contain a request URL.
public enum AutomaticCatalogError: Error, Equatable, Sendable {
    case queryTooLong
    /// Every attempted source returned an HTTP access refusal (not proof of a geoblock).
    case denied(sources: [CatalogSource])
    /// No source completed successfully; includes mixed denial/connection failures.
    case unavailable(sources: [CatalogSource])
}

private protocol AutomaticCatalogProvider {
    func search(_ query: String) async throws -> [CatalogTrack]
    func trending() async throws -> [CatalogTrack]
}
extension JamendoCatalog: AutomaticCatalogProvider {}
extension AudiusCatalog: AutomaticCatalogProvider {}

/// Sequential, metadata-only discovery. Does not probe hosts, detect location,
/// retry a restricted endpoint, or send catalogue credentials to another service.
public struct AutomaticCatalog {
    private let providers: [(CatalogSource, any AutomaticCatalogProvider)]

    public init(jamendoClientID: String, http: any CatalogHTTPClient = URLSessionCatalogHTTPClient()) {
        var choices: [(CatalogSource, any AutomaticCatalogProvider)] = []
        if !jamendoClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            choices.append((.jamendo, JamendoCatalog(clientID: jamendoClientID, http: http)))
        }
        choices.append((.audius, AudiusCatalog(http: http)))
        providers = choices
    }

    public func search(_ query: String) async throws -> AutomaticCatalogResult {
        try Task.checkCancellation()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            return .init(tracks: [], selectedSource: nil, attemptedSources: [], failedSources: [])
        }
        // Both adapters must receive the exact same term, not differing truncations.
        guard term.utf8.count <= 256, term.count <= 200 else { throw AutomaticCatalogError.queryTooLong }
        return try await resolve { try await $0.search(term) }
    }

    public func trending() async throws -> AutomaticCatalogResult {
        try await resolve { try await $0.trending() }
    }

    private enum Next { case independentSource, denied, stop }

    /// Only provider-specific refusals or availability problems justify disclosing
    /// the same explicit query to a second independent public catalogue. An invalid
    /// request, unsafe redirect, TLS error, oversized or malformed reply stops here.
    private static func next(after error: Error) -> Next {
        if let transport = error as? CatalogHTTPError {
            switch transport {
            case .rateLimited: return .independentSource
            case .status(let status):
                switch status {
                case 401, 403, 451: return .denied
                case 408, 425, 429, 500..<600: return .independentSource
                default: return .stop
                }
            default: return .stop
            }
        }
        if let network = error as? URLError {
            switch network.code {
            case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
                 .dnsLookupFailed, .notConnectedToInternet, .resourceUnavailable:
                return .independentSource
            default: return .stop
            }
        }
        // An HTTP-200 Jamendo envelope can explicitly reject this application.
        // Do not infer the reason or expose its message as a regional restriction.
        if let jamendoError = error as? JamendoCatalogError,
           case .providerRejected = jamendoError { return .independentSource }
        return .stop
    }

    private func resolve(_ request: (any AutomaticCatalogProvider) async throws -> [CatalogTrack])
        async throws -> AutomaticCatalogResult {
        var attempted: [CatalogSource] = [], failed: [CatalogSource] = []
        var denied: [CatalogSource] = []
        for (source, provider) in providers {
            try Task.checkCancellation()
            do {
                let tracks = try await request(provider)
                try Task.checkCancellation()
                attempted.append(source)
                if !tracks.isEmpty {
                    return .init(tracks: tracks, selectedSource: source,
                                 attemptedSources: attempted, failedSources: failed)
                }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                // The adapter is the authority on client-ID syntax. A rejected local
                // configuration caused no request and must not appear as a contacted host.
                if source == .jamendo, let local = error as? JamendoCatalogError,
                   local == .invalidClientID || local == .missingClientID { continue }
                attempted.append(source)
                failed.append(source)
                switch Self.next(after: error) {
                case .denied: denied.append(source)
                case .independentSource: break
                case .stop: return try Self.emptyOrFailure(attempted, failed: failed, denied: denied)
                }
            }
        }
        try Task.checkCancellation()
        return try Self.emptyOrFailure(attempted, failed: failed, denied: denied)
    }

    private static func emptyOrFailure(_ attempted: [CatalogSource], failed: [CatalogSource],
                                       denied: [CatalogSource]) throws -> AutomaticCatalogResult {
        if attempted.count == failed.count {
            if !attempted.isEmpty, denied.count == attempted.count {
                throw AutomaticCatalogError.denied(sources: attempted)
            }
            throw AutomaticCatalogError.unavailable(sources: attempted)
        }
        // At least one successful empty result; failedSources identifies any gap.
        return .init(tracks: [], selectedSource: nil, attemptedSources: attempted, failedSources: failed)
    }
}
