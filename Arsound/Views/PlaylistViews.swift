import ArsoundCore
import Foundation
import SwiftUI

private func orderedPlaylists(_ playlists: [Playlist]) -> [Playlist] {
    playlists.sorted {
        let comparison = $0.name.localizedStandardCompare($1.name)
        return comparison == .orderedSame ? $0.id.uuidString < $1.id.uuidString : comparison == .orderedAscending
    }
}

private func numberOfTracks(_ count: Int) -> Text {
    count == 1 ? Text("1 track") : Text("\(count) tracks")
}

private enum PlaylistEditor: Identifiable {
    case new, rename(Playlist)
    var id: String {
        switch self { case .new: return "new"; case .rename(let playlist): return playlist.id.uuidString }
    }
}

struct PlaylistsView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var editor: PlaylistEditor?
    @State private var toDelete: Playlist?

    var body: some View {
        Group {
            if library.isLoading {
                ProgressView("Opening playlists…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if library.playlists.isEmpty {
                ContentUnavailableView {
                    Label("No Playlists Yet", systemImage: "music.note.list")
                } description: {
                    Text("Group your tracks for a run, a quiet evening, or any other moment.")
                } actions: {
                    Button { editor = .new } label: { Label("Create Playlist", systemImage: "plus") }
                        .arsoundPrimaryAction().controlSize(.large).accessibilityIdentifier("playlists.empty.new")
                }
            } else {
                List {
                    ForEach(orderedPlaylists(library.playlists)) { playlist in
                        NavigationLink { PlaylistDetailView(playlistID: playlist.id) } label: {
                            PlaylistSummary(playlist: playlist)
                        }
                        .accessibilityIdentifier("playlists.open.\(playlist.id.uuidString)")
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { toDelete = playlist } label: { Label("Delete", systemImage: "trash") }
                            Button { editor = .rename(playlist) } label: { Label("Rename", systemImage: "pencil") }
                        }
                        .contextMenu {
                            Button { editor = .rename(playlist) } label: { Label("Rename Playlist", systemImage: "pencil") }
                            Button(role: .destructive) { toDelete = playlist } label: { Label("Delete Playlist", systemImage: "trash") }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Playlists")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink { YandexImportView() } label: {
                    Image(systemName: "square.and.arrow.down").accessibilityLabel("Import from Yandex Music")
                }
                .accessibilityIdentifier("playlists.yandex")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { editor = .new } label: { Label("New Playlist", systemImage: "plus") }
                    .disabled(library.isLoading).accessibilityIdentifier("playlists.new")
            }
        }
        .sheet(item: $editor) { selection in
            switch selection {
            case .new:
                PlaylistNameEditor(title: "New Playlist") { try await library.saveNewPlaylist(name: $0) }
            case .rename(let playlist):
                PlaylistNameEditor(title: "Rename Playlist", initialName: playlist.name) { try await library.savePlaylistName(id: playlist.id, name: $0) }
            }
        }
        .confirmationDialog("Delete Playlist?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), titleVisibility: .visible, presenting: toDelete) { playlist in
            Button("Delete Playlist", role: .destructive) { library.deletePlaylist(id: playlist.id) }
            Button("Cancel", role: .cancel) {}
        } message: { playlist in Text("“\(playlist.name)” will be deleted. Its tracks stay in your library.") }
    }
}

private struct PlaylistSummary: View {
    let playlist: Playlist
    @Environment(\.dynamicTypeSize) private var textSize
    var body: some View {
        HStack(spacing: 12) {
            if !textSize.isAccessibilitySize {
                Image(systemName: "music.note.list").font(.title3.weight(.medium))
                    .foregroundStyle(.tint).frame(width: 42, height: 42)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: playlist.name).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                numberOfTracks(playlist.trackIDs.count).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 48).padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct PlaylistNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var name: String
    @State private var confirmDiscard = false
    @State private var isSaving = false
    @State private var saveError: String?
    private let originalName: String
    let title: LocalizedStringKey
    let onSave: (String) async throws -> Void

    init(title: LocalizedStringKey, initialName: String = "", onSave: @escaping (String) async throws -> Void) {
        self.title = title
        self.onSave = onSave
        self.originalName = initialName
        _name = State(initialValue: initialName)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isDirty: Bool { name != originalName }
    private func save() {
        guard !trimmed.isEmpty, !isSaving else { return }
        let value = trimmed
        isSaving = true
        Task { @MainActor in
            defer { isSaving = false }
            do { try await onSave(value); dismiss() }
            catch { saveError = error.localizedDescription }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Playlist name", text: $name)
                        .focused($focused).submitLabel(.done).onSubmit(save).accessibilityIdentifier("playlist.name")
                }
            }
            .disabled(isSaving)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if isDirty { confirmDiscard = true } else { dismiss() } }.disabled(isSaving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(trimmed.isEmpty || isSaving).accessibilityIdentifier("playlist.save")
                }
            }
            .onAppear { focused = true }
            .confirmationDialog("Discard Changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(isDirty || isSaving)
        .alert("Library Notice", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(verbatim: saveError ?? "") }
    }
}

private struct PlaylistDetailView: View {
    let playlistID: UUID
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlaybackController
    @Environment(\.dismiss) private var dismiss
    @State private var panel: Panel?
    @State private var confirmDelete = false

    private enum Panel: Int, Identifiable {
        case add, rename
        var id: Int { rawValue }
    }

    var body: some View {
        if let playlist = library.playlists.first(where: { $0.id == playlistID }) {
            let byID = Dictionary(library.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let tracks = playlist.trackIDs.compactMap { byID[$0] }
            Group {
                if tracks.isEmpty {
                    ContentUnavailableView {
                        Label("This Playlist Is Empty", systemImage: "text.badge.plus")
                    } description: {
                        Text("Add tracks from your library. You can change their order at any time.")
                    } actions: {
                        Button { panel = .add } label: { Label("Add Tracks", systemImage: "plus") }
                            .arsoundPrimaryAction().controlSize(.large).accessibilityIdentifier("playlist.empty.add")
                    }
                } else {
                    List {
                        Section {
                            Button { player.play(trackIDs: tracks.map(\.id), startingAt: 0) } label: {
                                Label("Play Playlist", systemImage: "play.fill").frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("playlist.play")
                        }
                        Section {
                            ForEach(tracks) { track in
                                TrackRow(track: track, play: {
                                    let ids = tracks.map(\.id)
                                    guard let index = ids.firstIndex(of: track.id) else { return }
                                    player.play(trackIDs: ids, startingAt: index)
                                }, removeFromPlaylist: {
                                    remove(ids: [track.id])
                                })
                            }
                            .onDelete { offsets in remove(ids: offsets.compactMap { tracks.indices.contains($0) ? tracks[$0].id : nil }) }
                            .onMove { offsets, target in move(visible: tracks, offsets: offsets, to: target) }
                        } header: { numberOfTracks(tracks.count) }
                        footer: { Text("Use Edit to reorder tracks. Removing a track here keeps it in your library.") }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle(playlist.name)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !tracks.isEmpty { EditButton() }
                    Button { panel = .add } label: { Label("Add Tracks", systemImage: "plus") }
                        .accessibilityIdentifier("playlist.addTracks")
                    Menu {
                        Button { panel = .rename } label: { Label("Rename Playlist", systemImage: "pencil") }
                        Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Playlist", systemImage: "trash") }
                    } label: { Label("Playlist Actions", systemImage: "ellipsis.circle") }
                }
            }
            .sheet(item: $panel) { panel in
                switch panel {
                case .add: PlaylistTrackPicker(playlistID: playlistID)
                case .rename:
                    PlaylistNameEditor(title: "Rename Playlist", initialName: playlist.name) { try await library.savePlaylistName(id: playlistID, name: $0) }
                }
            }
            .confirmationDialog("Delete “\(playlist.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Playlist", role: .destructive) { library.deletePlaylist(id: playlistID); dismiss() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The tracks stay in your library.") }
        } else {
            ContentUnavailableView("Playlist Not Found", systemImage: "music.note.list", description: Text("This playlist is no longer in your library."))
        }
    }

    private func remove(ids: [UUID]) {
        guard let current = library.playlists.first(where: { $0.id == playlistID }) else { return }
        let ids = Set(ids)
        let offsets = IndexSet(current.trackIDs.indices.filter { ids.contains(current.trackIDs[$0]) })
        guard !offsets.isEmpty else { return }
        library.removeTracks(from: playlistID, at: offsets)
    }

    /// Map visible song IDs and insertion boundary back to playlist membership. An unavailable
    /// or concurrently removed file must never make a drag move the next song by mistake.
    private func move(visible: [Track], offsets: IndexSet, to target: Int) {
        guard (0...visible.count).contains(target), let current = library.playlists.first(where: { $0.id == playlistID }) else { return }
        let moved = Set(offsets.compactMap { visible.indices.contains($0) ? visible[$0].id : nil })
        let source = IndexSet(current.trackIDs.indices.filter { moved.contains(current.trackIDs[$0]) })
        let anchor = visible.dropFirst(target).first { !moved.contains($0.id) }
        let destination = anchor.flatMap { current.trackIDs.firstIndex(of: $0.id) } ?? current.trackIDs.endIndex
        if !source.isEmpty { library.moveTracks(in: playlistID, from: source, to: destination) }
    }
}

private struct PlaylistTrackPicker: View {
    let playlistID: UUID
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var chosen = Set<UUID>()
    @State private var query = ""

    var body: some View {
        let existing = Set(library.playlists.first(where: { $0.id == playlistID })?.trackIDs ?? [])
        let available = LibraryTrackOrder.title.arranged(library.tracks.filter { !existing.contains($0.id) })
        let visible = LibraryTrackOrder.matching(available, query: query)
        let selected = available.filter { chosen.contains($0.id) }.map(\.id)
        NavigationStack {
            Group {
                if available.isEmpty {
                    if library.tracks.isEmpty {
                        ContentUnavailableView("No Tracks to Add", systemImage: "music.note", description: Text("Import audio from Files in the Library tab, then come back to this playlist."))
                    } else {
                        ContentUnavailableView("All Tracks Added", systemImage: "checkmark.circle", description: Text("This playlist already includes every track in your library."))
                    }
                } else if visible.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    List(visible) { track in
                        let isSelected = chosen.contains(track.id)
                        Button {
                            if isSelected { chosen.remove(track.id) } else { chosen.insert(track.id) }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: track.title).foregroundStyle(.primary)
                                    if !track.artist.isEmpty { Text(verbatim: track.artist).font(.subheadline).foregroundStyle(.secondary) }
                                }
                                .multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .imageScale(.large).foregroundStyle(isSelected ? Color.accentColor : Color.secondary).accessibilityHidden(true)
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("playlist.select.\(track.id.uuidString)")
                    }
                }
            }
            .navigationTitle("Add Tracks").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Search library")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { library.addTracks(selected, to: playlistID); dismiss() }
                        .disabled(selected.isEmpty).accessibilityValue(Text("\(selected.count) selected"))
                        .accessibilityIdentifier("playlist.confirmAdd")
                }
            }
        }
    }
}

/// Pick one playlist for a library track. Membership is visible and cannot accidentally duplicate.
struct AddTrackToPlaylistView: View {
    let track: Track
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var newPlaylist = false
    @State private var didCreate = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { newPlaylist = true } label: { Label("New Playlist", systemImage: "plus").frame(minHeight: 44) }
                }
                if !library.playlists.isEmpty {
                    Section("Your Playlists") {
                        ForEach(orderedPlaylists(library.playlists)) { playlist in
                            let added = playlist.trackIDs.contains(track.id)
                            Button {
                                library.addTracks([track.id], to: playlist.id)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(verbatim: playlist.name).foregroundStyle(.primary)
                                    Spacer()
                                    if added { Image(systemName: "checkmark").accessibilityHidden(true) }
                                }
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .disabled(added)
                            .accessibilityValue(added ? Text("Already added") : Text(""))
                        }
                    }
                }
            }
            .navigationTitle("Add to Playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .sheet(isPresented: $newPlaylist, onDismiss: { if didCreate { dismiss() } }) {
                PlaylistNameEditor(title: "New Playlist") { name in
                    try await library.saveNewPlaylist(name: name, trackIDs: [track.id])
                    didCreate = true
                }
            }
        }
    }
}

// MARK: - User-provided Yandex playlist reference and local metadata matching
@MainActor
private struct YandexImportView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var showsEditor = false
    @State private var deleting: YandexPlaylistReference?
    @State private var failure = false

    var body: some View {
        List {
            Section {
                Button("Add Playlist Reference", systemImage: "plus") { showsEditor = true }
                    .accessibilityIdentifier("yandex.add")
            } footer: {
                Text("Save a public Yandex Music playlist link and optionally paste its track list. Arsound matches names against your own imported files; it does not fetch Yandex audio or read private playlists.")
            }
            if library.yandexReferences.isEmpty {
                Section { Text("No Saved References").foregroundStyle(.secondary) }
            } else {
                Section("Saved References") {
                    ForEach(library.yandexReferences) { reference in
                        NavigationLink { YandexReferenceDetail(reference: reference) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: reference.title).font(.headline)
                                if reference.tracks.isEmpty { Text("Link Only").font(.subheadline).foregroundStyle(.secondary) }
                                else { numberOfTracks(reference.tracks.count).font(.subheadline).foregroundStyle(.secondary) }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityIdentifier("yandex.reference.\(reference.id.uuidString)")
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Delete", role: .destructive) { deleting = reference }
                        }
                    }
                }
            }
        }
        .navigationTitle("Import from Yandex Music")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsEditor) { YandexReferenceEditor { showsEditor = false } }
        .confirmationDialog("Remove Saved Reference?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { reference in
            Button("Remove", role: .destructive) {
                Task {
                    do { try await library.removeYandexReference(id: reference.id) }
                    catch { failure = true }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Local playlists and audio files are kept.")
        }
        .alert("Couldn’t Save Changes", isPresented: $failure) { Button("OK", role: .cancel) {} }
    }
}

@MainActor
private struct YandexReferenceEditor: View {
    @Environment(\.dismiss) private var dismiss
    let onComplete: () -> Void
    @State private var name = String(localized: "Yandex Music Playlist")
    @State private var address = ""
    @State private var trackText = ""
    @State private var staged: YandexPlaylistReference?
    @State private var showsPreview = false
    @State private var previewError: LocalizedStringKey?
    @FocusState private var focused: Field?
    private enum Field: Hashable { case name, url, tracks }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Playlist Name", text: $name)
                        .focused($focused, equals: .name)
                        .accessibilityIdentifier("yandex.name")
                    TextField("Public Yandex Music URL", text: $address, axis: .vertical)
                        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .focused($focused, equals: .url)
                        .accessibilityIdentifier("yandex.url")
                } footer: {
                    Text("Paste the public link copied from Share in Yandex Music. The link alone does not provide the track list.")
                }
                Section {
                    TextEditor(text: $trackText)
                        .frame(minHeight: 100)
                        .focused($focused, equals: .tracks)
                        .accessibilityIdentifier("yandex.tracks")
                    Button("Preview Import") { preview() }
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("yandex.preview")
                } header: {
                    Text("Track List (Optional)")
                } footer: {
                    Text("Paste one artist — title per line. Only unambiguous exact matches from your local library will be added to a playlist.")
                }
                if let previewError {
                    Section {
                        Label(previewError, systemImage: "exclamationmark.circle").foregroundStyle(.primary)
                    }
                    .accessibilityIdentifier("yandex.error")
                }
            }
            .navigationTitle("Add Playlist Reference")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Preview", action: preview)
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("yandex.previewToolbar")
                }
            }
            .onChange(of: name) { _, _ in invalidate() }
            .onChange(of: address) { _, _ in invalidate() }
            .onChange(of: trackText) { _, _ in invalidate() }
            .navigationDestination(isPresented: $showsPreview) {
                if let staged {
                    YandexImportPreview(reference: staged, onComplete: onComplete)
                }
            }
        }
    }

    private func invalidate() { staged = nil; showsPreview = false; previewError = nil }

    private func preview() {
        focused = nil
        do {
            staged = try YandexPlaylistImport.makeReference(title: name, urlText: address, trackText: trackText)
            previewError = nil
            showsPreview = true
        } catch {
            staged = nil
            previewError = yandexImportMessage(error)
        }
    }

}

@MainActor
private struct YandexImportPreview: View {
    @EnvironmentObject private var library: LibraryStore
    let reference: YandexPlaylistReference
    let onComplete: () -> Void
    @State private var saving = false
    @State private var confirmCreate = false
    @State private var expected: [UUID] = []
    @State private var previewError: LocalizedStringKey?

    var body: some View {
        let report = YandexPlaylistImport.match(reference.tracks, library: library.tracks)
        List {
            YandexMatchSections(reference: reference, report: report, showDetails: false)
            Section {
                Button("Save Reference") { persist(create: false) }
                    .disabled(saving)
                    .accessibilityIdentifier("yandex.saveReference")
                if !report.matchedTrackIDs.isEmpty {
                    Button("Create Local Playlist") {
                        expected = report.matchedTrackIDs
                        confirmCreate = true
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("yandex.createLocal")
                }
            } footer: {
                Text("A saved reference is a link and your pasted metadata, not imported audio.")
            }
            if let previewError { Section { Label(previewError, systemImage: "exclamationmark.circle") } }
            YandexMatchSections(reference: reference, report: report, showSummary: false)
        }
        .navigationTitle("Import Preview")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .navigationBarBackButtonHidden(saving)
        .confirmationDialog("Create Playlist From Matches?", isPresented: $confirmCreate, titleVisibility: .visible) {
            Button("Create Local Playlist") { persist(create: true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Only the reviewed matches already on this device will be included.") }
    }

    private func persist(create: Bool) {
        guard !saving else { return }
        saving = true
        let reviewed = expected
        Task {
            defer { saving = false }
            do {
                if create { try await library.createLocalPlaylist(from: reference, expectedTrackIDs: reviewed) }
                else { try await library.saveYandexReference(reference) }
                onComplete()
            } catch { previewError = yandexImportMessage(error) }
        }
    }
}

@MainActor
private struct YandexReferenceDetail: View {
    @EnvironmentObject private var library: LibraryStore
    let reference: YandexPlaylistReference
    @State private var expected: [UUID] = []
    @State private var confirmCreate = false
    @State private var saving = false
    @State private var success = false
    @State private var failure: LocalizedStringKey?
    @State private var jamendoClientID = ""

    var body: some View {
        let report = YandexPlaylistImport.match(reference.tracks, library: library.tracks)
        List {
            Section {
                if YandexPlaylistImport.canonicalURL(reference.url.absoluteString) == reference.url {
                    Link("Open Original Playlist", destination: reference.url)
                        .accessibilityIdentifier("yandex.openOriginal")
                }
            } footer: { Text("Playback and the full online list stay on Yandex Music.") }
            YandexMatchSections(reference: reference, report: report, showDetails: false)
            if !report.matchedTrackIDs.isEmpty {
                Section {
                    Button("Create Local Playlist") { expected = report.matchedTrackIDs; confirmCreate = true }
                        .disabled(saving)
                        .accessibilityIdentifier("yandex.detail.createLocal")
                }
            }
            if !report.unmatched.isEmpty {
                Section("Find Missing Tracks") {
                    ForEach(Array(report.unmatched.enumerated()), id: \.offset) { _, track in
                        NavigationLink {
                            CatalogBrowseView(source: nil, clientID: $jamendoClientID, initialQuery: "\(track.artist) \(track.title)")
                        } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: track.title).font(.headline)
                                Text(verbatim: track.artist).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            YandexMatchSections(reference: reference, report: report, showSummary: false, showMissing: false)
            if let failure { Section { Label(failure, systemImage: "exclamationmark.circle") } }
        }
        .navigationTitle(Text(verbatim: reference.title))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Create Playlist From Matches?", isPresented: $confirmCreate, titleVisibility: .visible) {
            Button("Create Local Playlist") {
                saving = true
                let reviewed = expected
                Task {
                    defer { saving = false }
                    do { try await library.createLocalPlaylist(from: reference, expectedTrackIDs: reviewed); success = true }
                    catch { failure = yandexImportMessage(error) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Only the reviewed matches already on this device will be included.") }
        .alert("Playlist Saved", isPresented: $success) { Button("OK", role: .cancel) {} }
    }
}

private struct YandexMatchSections: View {
    let reference: YandexPlaylistReference
    let report: YandexMatchReport
    var showSummary = true
    var showDetails = true
    var showMissing = true
    var body: some View {
        if showSummary {
        Section("Import Preview") {
            LabeledContent("Matched Local Tracks", value: report.matchedTrackIDs.count.formatted())
                .accessibilityIdentifier("yandex.matched")
            LabeledContent("Missing Tracks", value: report.unmatched.count.formatted())
                .accessibilityIdentifier("yandex.missing")
            LabeledContent("Ambiguous Matches", value: report.ambiguous.count.formatted())
                .accessibilityIdentifier("yandex.ambiguous")
            if reference.tracks.isEmpty { Text("Link Only").foregroundStyle(.secondary) }
        }
        }
        if showDetails && showMissing && !report.unmatched.isEmpty {
            Section("Missing Tracks") {
                ForEach(Array(report.unmatched.enumerated()), id: \.offset) { _, track in
                    VStack(alignment: .leading) {
                        Text(verbatim: track.title).font(.headline)
                        Text(verbatim: track.artist).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if showDetails && !report.ambiguous.isEmpty {
            Section("Ambiguous Matches") {
                ForEach(Array(report.ambiguous.enumerated()), id: \.offset) { _, track in
                    VStack(alignment: .leading) {
                        Text(verbatim: track.title).font(.headline)
                        Text(verbatim: track.artist).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private func yandexImportMessage(_ error: Error) -> LocalizedStringKey {
    guard let issue = error as? YandexImportError else { return "Couldn’t Save Changes" }
    switch issue {
    case .invalidURL: return "Enter a Public Yandex Music Playlist Link."
    case .invalidTitle: return "Enter a Valid Playlist Name."
    case .invalidLine(let line): return "Check Artist and Title on Line \(line)."
    case .tooManyTracks, .textTooLarge: return "The Track List Is Too Large."
    case .noMatches: return "No Unambiguous Local Matches."
    case .libraryChanged: return "The Library Changed. Review Matches Again."
    case .invalidReference: return "Invalid Playlist Reference."
    }
}
