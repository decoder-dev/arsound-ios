import ArsoundCore
import SwiftUI

/// Every row represents an occurrence, not a recording. Selecting, deleting or moving the
/// second copy of a track must never silently select, delete or move the first one instead.
struct QueueView: View {
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var tracksByID: [UUID: Track] = [:]

    var body: some View {
        NavigationStack {
            Group {
                if player.queue.entries.isEmpty {
                    ContentUnavailableView {
                        Label("The queue is empty", systemImage: "list.bullet")
                    } description: {
                        Text("Play a track from your library or add one to the queue.")
                    }
                } else {
                    entryList
                }
            }
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("queue.close")
                }
                if !player.queue.entries.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        EditButton().accessibilityIdentifier("queue.edit")
                    }
                }
            }
        }
        .onChange(of: store.tracks, initial: true) { _, tracks in
            tracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        .presentationDragIndicator(.visible)
    }

    private var entryList: some View {
        // The metadata index changes only with the library, not on every playback clock tick.
        let entries = player.queue.entries
        return List {
            ForEach(entries) { entry in
                row(entry, track: tracksByID[entry.trackID], selected: player.queue.current?.id == entry.id)
            }
            .onMove { offsets, destination in
                player.move(fromOffsets: offsets, toOffset: destination)
            }
            .onDelete { offsets in
                // Resolve *all* original offsets before the first removal mutates the queue.
                let ids = offsets.compactMap { entries.indices.contains($0) ? entries[$0].id : nil }
                for id in ids { player.remove(entryID: id) }
            }
        }
        .listStyle(.plain)
    }

    private func row(_ entry: QueueEntry, track: Track?, selected: Bool) -> some View {
        Button {
            player.select(entryID: entry.id)
        } label: {
            HStack(spacing: 12) {
                if !typeSize.isAccessibilitySize || selected {
                    Image(systemName: selected ? (player.isPlaying ? "speaker.wave.2.fill" : "pause.fill") : "music.note")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    if let track {
                        Text(verbatim: track.title).font(.body.weight(selected ? .semibold : .regular))
                        if !track.artist.isEmpty {
                            Text(verbatim: track.artist).font(.subheadline).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Unavailable track")
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if selected && !typeSize.isAccessibilitySize {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(track == nil)
        .accessibilityHint("Plays this occurrence in the queue.")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("queue.entry.\(entry.id.uuidString)")
        .contextMenu {
            Button("Move up", systemImage: "arrow.up") { move(entry.id, by: -1) }
                .disabled(player.queue.entries.first?.id == entry.id)
            Button("Move down", systemImage: "arrow.down") { move(entry.id, by: 1) }
                .disabled(player.queue.entries.last?.id == entry.id)
            Button("Remove from queue", systemImage: "trash", role: .destructive) {
                player.remove(entryID: entry.id)
            }
        }
        .accessibilityActions {
            if player.queue.entries.first?.id != entry.id {
                Button("Move up") { move(entry.id, by: -1) }
            }
            if player.queue.entries.last?.id != entry.id {
                Button("Move down") { move(entry.id, by: 1) }
            }
            Button("Remove from queue") { player.remove(entryID: entry.id) }
        }
    }

    private func move(_ id: UUID, by step: Int) {
        let entries = player.queue.entries
        guard let index = entries.firstIndex(where: { $0.id == id }),
              entries.indices.contains(index + step) else { return }
        // SwiftUI specifies the insertion gap in the original array, before the move.
        player.move(fromOffsets: IndexSet(integer: index), toOffset: step > 0 ? index + 2 : index - 1)
    }
}
