import Foundation

/// Local-only recommendation signals. No audio analysis, network, identifiers from providers,
/// or events are uploaded. An absent value in old snapshots defaults to an empty state.
public struct ListeningRecord: Codable, Equatable, Sendable {
    public var qualifiedPlays = 0
    public var lastHeard: Date?
    public var skipUntil: Date?

    public init() {}
}

public struct WaveState: Codable, Equatable, Sendable {
    public var records: [UUID: ListeningRecord] = [:]
    public var excluded: Set<UUID> = []
    public var learnsFromListening = true
    // Optional on disk so pre-import wave snapshots decode without a migration. Disabling
    // stores nil rather than retaining any imported signal in the recommendation history.
    private var importedLikesOptIn: Bool?
    public var includesImportedLikes: Bool {
        get { importedLikesOptIn == true }
        set { importedLikesOptIn = newValue ? true : nil }
    }

    public init() {}

    /// Only metadata the listener actually saved under a canonical Yandex Liked link is a
    /// signal. A bookmark without rows, a similarly named playlist, or a disabled preference
    /// contributes nothing. No URL is fetched and no local favorite flags are changed.
    public func likedSeeds(from references: [YandexPlaylistReference]) -> [YandexTrackReference] {
        guard includesImportedLikes else { return [] }
        var result: [YandexTrackReference] = []
        for reference in references where !reference.tracks.isEmpty {
            let url = reference.url
            guard url.path.hasPrefix("/playlists/lk."),
                  url.baseURL == nil,
                  YandexPlaylistImport.canonicalURL(url.absoluteString)?.absoluteString == url.absoluteString
            else { continue }
            result.append(contentsOf: reference.tracks)
        }
        return result
    }

    public mutating func recordHeard(_ id: UUID, at date: Date) {
        guard learnsFromListening else { return }
        var record = records[id] ?? ListeningRecord()
        if record.qualifiedPlays < Int.max { record.qualifiedPlays += 1 }
        record.lastHeard = date
        record.skipUntil = nil
        records[id] = record
    }

    public mutating func recordEarlySkip(_ id: UUID, at date: Date) {
        guard learnsFromListening else { return }
        var record = records[id] ?? ListeningRecord()
        record.skipUntil = date.addingTimeInterval(3 * 24 * 60 * 60)
        records[id] = record
    }

    public mutating func forget(_ id: UUID) {
        records[id] = nil
        excluded.remove(id)
    }

    /// Rank only local files. Explicit seeds come first, then their artist/album neighbors.
    /// Favorites and qualified listens add artist affinity and a smaller same-artist album
    /// bonus. Supplied likes are explicit artist/title metadata (not audio similarity): a row
    /// can identify an artist even without a local match, but can identify an album only via
    /// an unambiguous local recording. Pass likedSeeds(from:) for the saved opt-in sources.
    public func recommendations(tracks: [Track], seed: UUID? = nil, now: Date = Date(),
                                omitting: Set<UUID> = [], likedReferences: [YandexTrackReference] = []) -> [Track] {
        let entries = tracks.map(Candidate.init)
        // Do not immediately resurface the same recording under a duplicate local file ID.
        let hidden = Set(entries.filter { excluded.contains($0.track.id) }.map(\.version))
        let omitted = Set(entries.filter { omitting.contains($0.track.id) }.map(\.version))
        let cooling = Set(entries.filter { (records[$0.track.id]?.skipUntil ?? .distantPast) > now }.map(\.version))
        let eligible = entries.filter {
            !hidden.contains($0.version) && !omitted.contains($0.version)
                && ($0.track.id == seed || !cooling.contains($0.version))
        }
        let source = seed.flatMap { id in eligible.first { $0.track.id == id } }

        let liked = Set(likedReferences.compactMap { Credit(Self.key($0.artist), Self.key($0.title)) })
        var localVersions: [Credit: Set<Version>] = [:]
        var localWeight: [Version: Int] = [:]
        var artists: [String: Int] = [:], albums: [Credit: Int] = [:]
        for entry in entries {
            if let song = entry.song, liked.contains(song) {
                localVersions[song, default: []].insert(entry.version)
            }
            guard !entry.artist.isEmpty, !hidden.contains(entry.version), !cooling.contains(entry.version) else { continue }
            let plays = min(5, max(0, records[entry.track.id]?.qualifiedPlays ?? 0))
            let weight = (entry.track.isFavorite ? 4 : 0) + plays
            // A second copy does not double the evidence from one recording.
            let previous = localWeight[entry.version] ?? 0
            guard weight > previous else { continue }
            localWeight[entry.version] = weight
            let gain = weight - previous
            artists[entry.artist] = min(40, (artists[entry.artist] ?? 0) + gain)
            if let album = entry.album { albums[album] = min(16, (albums[album] ?? 0) + gain) }
        }

        var likedArtists: [String: Int] = [:], likedAlbums: [Credit: Int] = [:]
        var exactLikes = Set<Version>()
        for song in liked {
            if let versions = localVersions[song] {
                guard versions.contains(where: { !hidden.contains($0) && !cooling.contains($0) }) else { continue }
                if versions.count == 1, let version = versions.first {
                    exactLikes.insert(version)
                    if case let .recording(_, album?, _) = version {
                        likedAlbums[album] = min(12, (likedAlbums[album] ?? 0) + 4)
                    }
                }
            }
            likedArtists[song.artist] = min(12, (likedArtists[song.artist] ?? 0) + 4)
        }

        func score(_ entry: Candidate) -> Int {
            var value = (artists[entry.artist] ?? 0) + (likedArtists[entry.artist] ?? 0)
            if let album = entry.album { value += (albums[album] ?? 0) + (likedAlbums[album] ?? 0) }
            if entry.track.isFavorite { value += 3 }
            if exactLikes.contains(entry.version) { value += 8 }
            if let source {
                if !entry.artist.isEmpty && entry.artist == source.artist { value += 100 }
                if let album = entry.album, album == source.album { value += 30 }
                if entry.track.id == source.track.id { value += 1_000 }
            }
            return value
        }
        let ranked = eligible.map { (entry: $0, score: score($0)) }.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            let left = $0.entry.track, right = $1.entry.track
            let leftDate = records[left.id]?.lastHeard ?? .distantPast
            let rightDate = records[right.id]?.lastHeard ?? .distantPast
            if leftDate != rightDate { return leftDate < rightDate }
            if left.addedAt != right.addedAt { return left.addedAt > right.addedAt }
            return left.id.uuidString < right.id.uuidString
        }
        var seen = Set<Version>()
        return ranked.compactMap { seen.insert($0.entry.version).inserted ? $0.entry.track : nil }
    }

    // Match canonical text without flattening accents, е/ё, punctuation or version suffixes.
    private static let locale = Locale(identifier: "en_US_POSIX")
    private static func key(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .precomposedStringWithCanonicalMapping.lowercased(with: locale)
    }

    private struct Credit: Hashable {
        let artist: String, name: String
        init?(_ artist: String, _ name: String) {
            guard !artist.isEmpty, !name.isEmpty else { return nil }
            self.artist = artist
            self.name = name
        }
    }

    private enum Version: Hashable {
        // Distinguish same-title versions on different releases or of different lengths.
        case recording(Credit, Credit?, Double?)
        case unidentified(UUID)
    }

    private struct Candidate {
        let track: Track, artist: String, song: Credit?, album: Credit?, version: Version
        init(_ track: Track) {
            self.track = track
            let artist = WaveState.key(track.artist)
            let song = Credit(artist, WaveState.key(track.title))
            let album = Credit(artist, WaveState.key(track.album ?? ""))
            let length = track.duration.isFinite && track.duration > 0 ? track.duration.rounded() : nil
            self.artist = artist
            self.song = song
            self.album = album
            self.version = song.map { .recording($0, album, length) } ?? .unidentified(track.id)
        }
    }
}

/// Accumulate only plausible, forward, actually playing media-clock deltas. Explicit seeks,
/// pause, buffering and item replacement break continuity; advancing the slider cannot train
/// the recommendations. Measured from the media clock plus wall time, not track position.
public struct ListeningMeter: Sendable {
    public private(set) var seconds: Double = 0
    public private(set) var qualified = false
    private var last: (position: Double, date: Date)?

    public init() {}

    public mutating func breakContinuity() { last = nil }

    public mutating func observe(position: Double, at date: Date, playing: Bool) {
        guard playing, position.isFinite, position >= 0 else {
            breakContinuity()
            return
        }
        defer { last = (position, date) }
        guard let last else { return }
        let elapsed = date.timeIntervalSince(last.date)
        let advance = position - last.position
        guard elapsed > 0, advance > 0, elapsed.isFinite, advance <= elapsed + 0.3 else { return }
        seconds += min(advance, elapsed)
    }

    /// Short recordings qualify at their real end, only if actually heard (within 1 second).
    /// Returns true once per play session, even if a later checkpoint/natural end repeats it.
    public mutating func takeQualification(duration: Double, ended: Bool = false) -> Bool {
        guard !qualified else { return false }
        let shortComplete = ended && duration.isFinite && duration > 0 && duration < 45
            && seconds >= max(duration * 0.85, duration - 1)
        guard seconds >= 45 || shortComplete else { return false }
        qualified = true
        return true
    }

    public var isEarlySkip: Bool { !qualified && seconds > 0 && seconds < 15 }
}
