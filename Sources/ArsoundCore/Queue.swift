import Foundation

/// A playback cursor over *occurrences*. Two entries may reference the same track.
/// A nonempty queue always has a selected occurrence, even when playback is paused or ended.
public struct PlaybackQueue: Codable, Hashable, Sendable {
    public private(set) var entries: [QueueEntry]
    public private(set) var currentIndex: Int?
    public var repeatMode: RepeatMode
    public private(set) var shuffleEnabled: Bool

    // Occurrence IDs in unshuffled order. Only populated while shuffle is active.
    private var unshuffledOrder: [UUID]

    /// `entries` are in display/play order. Duplicate track IDs are intentional; repeated
    /// occurrence IDs in caller-supplied entries are given fresh IDs. Persisted corruption,
    /// by contrast, is rejected during decoding rather than silently rewriting the library.
    public init(
        entries: [QueueEntry] = [],
        currentIndex: Int? = nil,
        repeatMode: RepeatMode = .off,
        shuffleEnabled: Bool = false
    ) {
        var seen = Set<UUID>()
        var reserved = Set(entries.map(\.id))
        self.entries = entries.map { entry in
            guard !seen.insert(entry.id).inserted else { return entry }
            var replacement = QueueEntry(trackID: entry.trackID)
            while !reserved.insert(replacement.id).inserted {
                replacement = QueueEntry(trackID: entry.trackID)
            }
            return replacement
        }
        self.currentIndex = entries.isEmpty ? nil : min(max(0, currentIndex ?? 0), entries.count - 1)
        self.repeatMode = repeatMode
        self.shuffleEnabled = false
        self.unshuffledOrder = []
        if shuffleEnabled { setShuffle(true) }
    }

    public var current: QueueEntry? {
        currentIndex.map { entries[$0] }
    }

    /// Replaces the queue and selects a track by its original list index (clamped to bounds).
    /// Repeat and shuffle preferences survive a change of album or playlist.
    public mutating func setTracks(_ ids: [UUID], startingAt: Int = 0) {
        self = PlaybackQueue(
            entries: ids.map { QueueEntry(trackID: $0) },
            currentIndex: startingAt,
            repeatMode: repeatMode,
            shuffleEnabled: shuffleEnabled
        )
    }

    @discardableResult
    public mutating func append(trackID: UUID) -> QueueEntry {
        let entry = QueueEntry(trackID: trackID)
        entries.append(entry)
        if shuffleEnabled { unshuffledOrder.append(entry.id) }
        if currentIndex == nil { currentIndex = 0 }
        return entry
    }

    /// Inserts immediately after the selected occurrence in both play orders.
    @discardableResult
    public mutating func insertNext(trackID: UUID) -> QueueEntry {
        guard let index = currentIndex else { return append(trackID: trackID) }
        let anchor = entries[index].id
        let entry = QueueEntry(trackID: trackID)
        entries.insert(entry, at: index + 1)
        if shuffleEnabled, let naturalIndex = unshuffledOrder.firstIndex(of: anchor) {
            unshuffledOrder.insert(entry.id, at: naturalIndex + 1)
        }
        return entry
    }

    /// Unknown IDs (for example a stale row action) leave the cursor untouched.
    @discardableResult
    public mutating func select(entryID: UUID) -> QueueEntry? {
        guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return nil }
        currentIndex = index
        return entries[index]
    }

    public mutating func remove(entryID: UUID) {
        removeMatching { $0.id == entryID }
    }

    /// Removing a track from the library must remove all its queued occurrences.
    public mutating func removeTracks(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        removeMatching { ids.contains($0.trackID) }
    }

    private mutating func removeMatching(_ shouldRemove: (QueueEntry) -> Bool) {
        guard let index = currentIndex else { return }
        // Keep current if possible, otherwise select its first surviving successor.
        // If none survives, prefer the last remaining previous occurrence.
        let nextID = entries[index...].first { !shouldRemove($0) }?.id
        entries.removeAll(where: shouldRemove)
        currentIndex = nextID.flatMap { id in entries.firstIndex { $0.id == id } } ?? entries.indices.last
        if shuffleEnabled {
            let surviving = Set(entries.map(\.id))
            unshuffledOrder.removeAll { !surviving.contains($0) }
        }
    }

    /// Uses SwiftUI List move semantics: destination is a gap in the *original* array.
    /// Moving rows (including the selected one) never changes which occurrence is selected.
    public mutating func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        guard let first = offsets.first, let last = offsets.last,
              first >= 0, last < entries.count, (0...entries.count).contains(destination)
        else { return }
        let selected = current?.id
        let moved = offsets.map { entries[$0] }
        var remaining = entries.enumerated().compactMap { offsets.contains($0.offset) ? nil : $0.element }
        let insertion = destination - offsets.filter { $0 < destination }.count
        let followingID = insertion < remaining.count ? remaining[insertion].id : nil
        remaining.insert(contentsOf: moved, at: insertion)
        guard remaining != entries else { return }
        entries = remaining
        currentIndex = selected.flatMap { id in entries.firstIndex { $0.id == id } }
        if shuffleEnabled {
            // Keep an explicit drag when shuffle is turned back off. Anchor it to the
            // first untouched row following the moved block, or the end of the queue.
            let movedIDs = moved.map(\.id)
            let movedSet = Set(movedIDs)
            unshuffledOrder.removeAll { movedSet.contains($0) }
            let naturalIndex = followingID.flatMap { unshuffledOrder.firstIndex(of: $0) } ?? unshuffledOrder.count
            unshuffledOrder.insert(contentsOf: movedIDs, at: naturalIndex)
        }
    }

    /// Only a natural end-of-track obeys repeat-one. Manual Next always tries to skip.
    /// At the end with no wrap, returns nil and keeps the final occurrence selected.
    @discardableResult
    public mutating func advance(automatic: Bool) -> QueueEntry? {
        guard let index = currentIndex else { return nil }
        if automatic && repeatMode == .one { return current }
        if index + 1 < entries.count {
            currentIndex = index + 1
        } else if repeatMode == .all {
            currentIndex = 0
        } else {
            return nil
        }
        return current
    }

    /// The caller handles restarting a partially played track. Here, Previous means
    /// the previous queue occurrence (wrap only under repeat-all).
    @discardableResult
    public mutating func previous() -> QueueEntry? {
        guard let index = currentIndex else { return nil }
        if index > 0 {
            currentIndex = index - 1
        } else if repeatMode == .all {
            currentIndex = entries.count - 1
        } else {
            return nil
        }
        return current
    }

    public mutating func setShuffle(_ enabled: Bool) {
        var rng = SystemRandomNumberGenerator()
        setShuffle(enabled, using: &rng)
    }

    /// Shuffle only the upcoming suffix so the current item and listening history stay
    /// put. Disabling restores the original order, including edits made while shuffled.
    public mutating func setShuffle<R: RandomNumberGenerator>(_ enabled: Bool, using rng: inout R) {
        guard enabled != shuffleEnabled else { return }
        if enabled {
            unshuffledOrder = entries.map(\.id)
            if let index = currentIndex, index + 1 < entries.count {
                entries[(index + 1)...].shuffle(using: &rng)
            }
        } else {
            let selected = current?.id
            let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
            entries = unshuffledOrder.compactMap { byID[$0] }
            currentIndex = selected.flatMap { id in entries.firstIndex { $0.id == id } }
            unshuffledOrder = []
        }
        shuffleEnabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case entries, currentIndex, repeatMode, shuffleEnabled, unshuffledOrder
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try values.decode([QueueEntry].self, forKey: .entries)
        let ids = entries.map(\.id)
        let uniqueIDs = Set(ids)
        guard uniqueIDs.count == ids.count else {
            throw DecodingError.dataCorruptedError(forKey: .entries, in: values, debugDescription: "Duplicate queue occurrence ID")
        }
        let currentIndex = try values.decodeIfPresent(Int.self, forKey: .currentIndex)
        guard currentIndex.map(entries.indices.contains) ?? entries.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .currentIndex, in: values, debugDescription: "Invalid queue cursor")
        }
        let repeatMode = try values.decode(RepeatMode.self, forKey: .repeatMode)
        let shuffleEnabled = try values.decode(Bool.self, forKey: .shuffleEnabled)
        // Queues with no shuffle history on disk can still use their saved display order.
        let unshuffledOrder = try values.decodeIfPresent([UUID].self, forKey: .unshuffledOrder) ?? (shuffleEnabled ? ids : [])
        let validOrder = shuffleEnabled
            ? (unshuffledOrder.count == ids.count && Set(unshuffledOrder) == uniqueIDs)
            : unshuffledOrder.isEmpty
        guard validOrder else {
            throw DecodingError.dataCorruptedError(forKey: .unshuffledOrder, in: values, debugDescription: "Invalid saved queue order")
        }
        self.entries = entries
        self.currentIndex = currentIndex
        self.repeatMode = repeatMode
        self.shuffleEnabled = shuffleEnabled
        self.unshuffledOrder = unshuffledOrder
    }
}
