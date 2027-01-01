import ArsoundCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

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
    case new, rename(Playlist), yandex
    var id: String {
        switch self {
        case .new: return "new"
        case .rename(let playlist): return playlist.id.uuidString
        case .yandex: return "yandex"
        }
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
            } else {
                List {
                    Section {
                        Button { editor = .yandex } label: {
                            Label("Import from Yandex Music", systemImage: "square.and.arrow.down")
                                .font(.body.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("playlists.yandex")
                    }

                    SavedYandexReferencesSection()

                    if library.playlists.isEmpty {
                        Section {
                            Button { editor = .new } label: {
                                Label("Create Playlist", systemImage: "plus").frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("playlists.empty.new")
                        } header: { Text("Local Playlists") }
                          footer: { Text("Group songs from your on-device audio library.") }
                    } else {
                        Section("Local Playlists") {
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
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Playlists")
        .toolbar {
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
            case .yandex:
                YandexImportWizard { editor = nil }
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

// MARK: - Import references (metadata, never media files)

@MainActor
private struct SavedYandexReferencesSection: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var deleting: YandexPlaylistReference?
    @State private var failure = false

    var body: some View {
        if !library.yandexReferences.isEmpty {
            Section("Saved Imports") {
                ForEach(library.yandexReferences) { reference in
                    NavigationLink { YandexReferenceDetail(reference: reference) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: reference.title).font(.headline)
                            if reference.tracks.isEmpty { Text("Link Only").font(.subheadline).foregroundStyle(.secondary) }
                            else {
                                numberOfTracks(reference.tracks.count).font(.subheadline).foregroundStyle(.secondary)
                                if let mapping = library.yandexProviderMapping(for: reference) {
                                    Text("\(mapping.selections.count) provider links").font(.caption).foregroundStyle(Color(uiColor: .secondaryLabel))
                                }
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("yandex.reference.\(reference.id.uuidString)")
                    .swipeActions(allowsFullSwipe: false) { Button("Delete", role: .destructive) { deleting = reference } }
                }
            }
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
            } message: { _ in Text("The saved link, track names and catalog matches will be removed. Local audio files and local playlists are kept.") }
            .alert("Couldn’t Save Changes", isPresented: $failure) { Button("OK", role: .cancel) {} }
        }
    }
}

@MainActor
struct YandexImportPreview: View {
    @EnvironmentObject private var library: LibraryStore
    let reference: YandexPlaylistReference
    let onComplete: () -> Void
    @State private var saving = false
    @State private var confirmCreate = false
    @State private var confirmReplace = false
    @State private var showsLocal = false
    @State private var expected: [UUID] = []
    @State private var previewError: LocalizedStringKey?

    var body: some View {
        List {
            Section {
                Text(verbatim: reference.title).font(.headline)
                if reference.tracks.isEmpty {
                    Label("Link Only", systemImage: "link").accessibilityIdentifier("yandex.bookmarkOnly")
                } else {
                    YandexSourceListLink(tracks: reference.tracks)
                }
            } header: {
                Text("3 of 3 · Review")
            }
            if !reference.tracks.isEmpty {
                Section {
                    NavigationLink { YandexProviderMatchView(reference: reference, onComplete: onComplete) } label: {
                        Label("Match With Music Catalogs", systemImage: "magnifyingglass")
                            .font(.body.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("yandex.onlineMatch")
                } footer: {
                    Text("Find online recordings by artist and title. Nothing is downloaded to your audio library.")
                }
            }
            Section {
                Button(reference.tracks.isEmpty ? LocalizedStringKey("Save Link Only") : LocalizedStringKey("Save Without Matching")) {
                    if replacesTrackList { confirmReplace = true } else { persist(create: false) }
                }
                .disabled(saving)
                .accessibilityIdentifier("yandex.saveReference")
            } footer: {
                if reference.tracks.isEmpty { Text("No track list was added. This saves a bookmark; names previously saved for this link are kept.") }
                else { Text("Keep the link and track names. You can match them later from Saved Imports.") }
            }
            if !reference.tracks.isEmpty {
                localOptions
            }
            if let previewError { Section { Label(previewError, systemImage: "exclamationmark.circle") } }
        }
        .navigationTitle("Import Preview")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .navigationBarBackButtonHidden(saving)
        .confirmationDialog("Create Playlist From Matches?", isPresented: $confirmCreate, titleVisibility: .visible) {
            Button("Create Local Playlist") { persist(create: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            if replacesTrackList { Text("Only reviewed files will be included. The new list will replace the track names saved for this link.") }
            else { Text("Only the reviewed matches already on this device will be included.") }
        }
        .confirmationDialog("Replace Saved Track Names?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Replace Track Names") { persist(create: false) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The saved metadata for this link will be updated. Local audio files are not changed.") }
    }

    private var replacesTrackList: Bool {
        guard !reference.tracks.isEmpty, let old = library.yandexReferences.first(where: { $0.url == reference.url }) else { return false }
        return !old.tracks.isEmpty && old.tracks != reference.tracks
    }

    @ViewBuilder private var localOptions: some View {
        Section {
            Button {
                showsLocal.toggle()
            } label: {
                Label("Match On-Device Files Instead", systemImage: "iphone")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("yandex.localOptions")
        }
        if showsLocal {
            let report = YandexPlaylistImport.match(reference.tracks, library: library.tracks)
            YandexMatchSections(reference: reference, report: report, showDetails: false)
            if !report.matchedTrackIDs.isEmpty {
                Section {
                    Button("Create Local Playlist") { expected = report.matchedTrackIDs; confirmCreate = true }
                        .disabled(saving).accessibilityIdentifier("yandex.createLocal")
                }
            }
            YandexMatchSections(reference: reference, report: report, showSummary: false)
        }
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
    @Environment(\.dismiss) private var dismiss
    let reference: YandexPlaylistReference
    @State private var expected: [UUID] = []
    @State private var confirmCreate = false
    @State private var saving = false
    @State private var success = false
    @State private var failure: LocalizedStringKey?
    @EnvironmentObject private var providerSession: ProviderSession
    @State private var showEditor = false
    @State private var showsLocal = false

    private var current: YandexPlaylistReference {
        library.yandexReferences.first(where: { $0.id == reference.id }) ?? reference
    }

    var body: some View {
        let reference = current
        List {
            if !reference.tracks.isEmpty {
                Section {
                    NavigationLink { YandexProviderMatchView(reference: reference, onComplete: { dismiss() }) } label: {
                        Label("Match With Music Catalogs", systemImage: "magnifyingglass")
                            .font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("yandex.detail.onlineMatch")
                    YandexSourceListLink(tracks: reference.tracks)
                }
            }
            Section {
                Button("Add or Update Track Names", systemImage: "text.badge.plus") { showEditor = true }
                    .accessibilityIdentifier("yandex.detail.edit")
                if YandexPlaylistImport.canonicalURL(reference.url.absoluteString) == reference.url {
                    Link("Open Original Playlist", destination: reference.url)
                        .accessibilityIdentifier("yandex.openOriginal")
                }
            } footer: { Text("Playback and the full online list stay on Yandex Music.") }
            if let mapping = library.yandexProviderMapping(for: reference) {
                Section {
                    ForEach(mapping.selections, id: \.input) { choice in
                        let bookmark = choice.bookmark
                        if choice.isValid {
                            ProviderListeningLink(source: bookmark.source, pageURL: bookmark.pageURL, title: choice.input.title) {
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: bookmark.title).font(.headline).foregroundStyle(.primary)
                                        Text(verbatim: bookmark.artist).font(.subheadline).foregroundStyle(.secondary)
                                        Text(verbatim: bookmark.source.name).font(.subheadline)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.right.square").accessibilityHidden(true)
                                }
                                .frame(minHeight: 44)
                            }
                            .accessibilityHint("Shows listening options on the provider’s official page.")
                            .accessibilityIdentifier("yandex.mapped.\(bookmark.id)")
                        }
                    }
                } header: {
                    Text("Saved Catalog Matches").accessibilityIdentifier("yandex.detail.savedMatches")
                } footer: {
                    Text("Each saved link opens provider-controlled listening options. Availability can change.")
                }
            }
            if !reference.tracks.isEmpty {
                Section {
                    Button("Match On-Device Files Instead", systemImage: "iphone") { showsLocal.toggle() }
                        .accessibilityIdentifier("yandex.detail.localOptions")
                }
            }
            if showsLocal {
            let report = YandexPlaylistImport.match(reference.tracks, library: library.tracks)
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
                            CatalogBrowseView(source: nil, clientID: $providerSession.jamendoClientID, initialQuery: "\(track.artist) \(track.title)")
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
            }
            if let failure { Section { Label(failure, systemImage: "exclamationmark.circle") } }
        }
        .navigationTitle(Text(verbatim: reference.title))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showEditor) {
            YandexImportWizard(initial: reference) { showEditor = false }
        }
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

private struct YandexSourceListLink: View {
    let tracks: [YandexTrackReference]
    var body: some View {
        NavigationLink {
            List(tracks) { track in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: track.title).font(.headline)
                    Text(verbatim: track.artist).font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            .navigationTitle("Track Names").navigationBarTitleDisplayMode(.inline)
        } label: {
            LabeledContent("Track Names", value: tracks.count.formatted())
        }
        .accessibilityIdentifier("yandex.sourceTracks")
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
        Section("On-Device Matches") {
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

func yandexImportMessage(_ error: Error) -> LocalizedStringKey {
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
