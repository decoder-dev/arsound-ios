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

    public init() {}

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

    /// Deliberately finite and deterministic: only local files, no fictitious endless catalogue.
    /// Rank artist affinity from favorites and actually heard tracks, then favor variety (least
    /// recently heard). Deduplicate by artist/title metadata; remixes/speed variants remain
    /// distinct. An explicit seed may bypass the temporary cooldown, never a permanent exclusion.
    public func recommendations(tracks: [Track], seed: UUID? = nil, now: Date = Date(),
                                omitting: Set<UUID> = []) -> [Track] {
        let eligible = tracks.filter {
            !excluded.contains($0.id) && !omitting.contains($0.id)
                && ($0.id == seed || !(records[$0.id]?.skipUntil.map { $0 > now } ?? false))
        }
        let source = seed.flatMap { id in eligible.first { $0.id == id } }
        var affinity: [String: Int] = [:]
        for track in tracks where !excluded.contains(track.id) {
            let artist = Self.key(track.artist)
            guard !artist.isEmpty else { continue }
            let weight = (track.isFavorite ? 4 : 0) + min(5, max(0, records[track.id]?.qualifiedPlays ?? 0))
            affinity[artist, default: 0] += weight
        }
        let seedArtist = source.map { Self.key($0.artist) }
        func score(_ track: Track) -> Int {
            let artist = Self.key(track.artist)
            return (track.id == source?.id ? 1_000_000 : 0)
                + ((!artist.isEmpty && artist == seedArtist) ? 100 : 0)
                + min(40, affinity[artist] ?? 0) + (track.isFavorite ? 3 : 0)
        }
        let ranked = eligible.sorted {
            let lhs = score($0), rhs = score($1)
            if lhs != rhs { return lhs > rhs }
            let leftDate = records[$0.id]?.lastHeard ?? .distantPast
            let rightDate = records[$1.id]?.lastHeard ?? .distantPast
            if leftDate != rightDate { return leftDate < rightDate }
            if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        var seen = Set<String>()
        return ranked.filter {
            let artist = Self.key($0.artist), title = Self.key($0.title)
            // Missing artist metadata cannot establish that two recordings are the same.
            let identity = artist.isEmpty || title.isEmpty ? $0.id.uuidString : artist + "\u{1F}" + title
            return seen.insert(identity).inserted
        }
    }

    private static func key(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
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
            && seconds >= min(duration * 0.9, max(0.1, duration - 1))
        guard seconds >= 45 || shortComplete else { return false }
        qualified = true
        return true
    }

    public var isEarlySkip: Bool { !qualified && seconds > 0 && seconds < 15 }
}
