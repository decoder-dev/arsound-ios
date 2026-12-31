import ArsoundCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Text matching is local, accent-insensitive, and allows different words to match different fields.
/// Sorting falls back to a persistent identifier rather than changing order across launches.
enum LibraryTrackOrder: String, CaseIterable, Identifiable {
    case recent, title, artist
    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .recent: return "Recently Added"
        case .title: return "Title"
        case .artist: return "Artist"
        }
    }

    func arranged(_ tracks: [Track]) -> [Track] {
        tracks.sorted { a, b in
            if self == .recent, a.addedAt != b.addedAt { return a.addedAt > b.addedAt }
            if self == .artist {
                let artists = a.artist.localizedStandardCompare(b.artist)
                if artists != .orderedSame { return artists == .orderedAscending }
            }
            let titles = a.title.localizedStandardCompare(b.title)
            if titles != .orderedSame { return titles == .orderedAscending }
            let artists = a.artist.localizedStandardCompare(b.artist)
            if artists != .orderedSame { return artists == .orderedAscending }
            return a.id.uuidString < b.id.uuidString
        }
    }

    static func matching(_ tracks: [Track], query: String) -> [Track] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return tracks }
        return tracks.filter { track in
            let fields = [track.title, track.artist, track.album ?? ""]
            return terms.allSatisfy { term in fields.contains { $0.localizedStandardContains(term) } }
        }
    }
}

private struct LibrarySortMenu: View {
    @Binding var order: LibraryTrackOrder
    var body: some View {
        Menu {
            Picker("Sort Tracks By", selection: $order) {
                ForEach(LibraryTrackOrder.allCases) { option in Text(option.label).tag(option) }
            }
        } label: { Label("Sort Tracks", systemImage: "arrow.up.arrow.down") }
        .accessibilityValue(Text(order.label))
        .accessibilityIdentifier("library.sort")
    }
}

/// The document picker is the only import surface. An ordinary picker cancellation isn't an error.
private struct LocalAudioImporter: ViewModifier {
    @Binding var presented: Bool
    @EnvironmentObject private var library: LibraryStore

    func body(content: Content) -> some View {
        content.fileImporter(isPresented: $presented, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                Task { await library.importFiles(urls) }
            case .failure(let error):
                let error = error as NSError
                guard error.domain != NSCocoaErrorDomain || error.code != NSUserCancelledError else { return }
                library.error = error.localizedDescription
            }
        }
    }
}

private struct LibraryEmptyState: View {
    let importing: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // ContentUnavailableView's internal size limits clipped text on AX5.
        // This layout grows naturally and scrolls, including its action, on small screens.
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 14) {
                    if !typeSize.isAccessibilitySize {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 36, weight: .medium))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Text("Your library starts here")
                        .font(.title2.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text("Choose audio from Files to keep a copy in Arsound and listen offline.")
                        .font(.body)
                        .foregroundStyle(Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if importing {
                        ProgressView("Importing audio…")
                    } else {
                        Button(action: action) {
                            Group {
                                if typeSize.isAccessibilitySize {
                                    Text("Import Audio")
                                } else {
                                    Label("Import Audio", systemImage: "square.and.arrow.down")
                                }
                            }
                            .font(.body.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .frame(minHeight: 44)
                            .background(Color("ActionFill"), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("library.empty.import")
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
                .padding(.bottom, typeSize.isAccessibilitySize ? 24 : 0)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct LibrarySongRows: View {
    let tracks: [Track]
    @EnvironmentObject private var player: PlaybackController

    var body: some View {
        ForEach(tracks) { track in
            TrackRow(track: track, play: {
                let ids = tracks.map(\.id)
                guard let index = ids.firstIndex(of: track.id) else { return }
                player.play(trackIDs: ids, startingAt: index)
            })
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("library.trackOrder") private var order: LibraryTrackOrder = .recent
    @State private var showImporter = false

    var body: some View {
        Group {
            if library.isLoading {
                ProgressView("Opening library…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if library.tracks.isEmpty {
                LibraryEmptyState(importing: library.isImporting) { showImporter = true }
            } else {
                List {
                    Section {
                        NavigationLink { FavoriteTracksView() } label: {
                            Group {
                                if typeSize.isAccessibilitySize {
                                    // At AX sizes the label gets the full width; an inline SF Symbol
                                    // would steal enough space to split even a single short word.
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Favorites").fixedSize(horizontal: false, vertical: true)
                                        Text(library.tracks.lazy.filter(\.isFavorite).count, format: .number)
                                            .font(.subheadline.monospacedDigit())
                                            .foregroundStyle(Color.primary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                } else {
                                    LabeledContent {
                                        Text(library.tracks.lazy.filter(\.isFavorite).count, format: .number).monospacedDigit()
                                    } label: {
                                        Label("Favorites", systemImage: "heart.fill")
                                    }
                                }
                            }
                            .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("library.favorites")
                    }
                    Section("Tracks") { LibrarySongRows(tracks: order.arranged(library.tracks)) }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !library.tracks.isEmpty { LibrarySortMenu(order: $order) }
                if library.isImporting {
                    ProgressView().accessibilityLabel("Importing audio")
                } else {
                    Button { showImporter = true } label: { Label("Import Audio", systemImage: "square.and.arrow.down") }
                        .disabled(library.isLoading).accessibilityIdentifier("library.import")
                }
            }
        }
        .modifier(LocalAudioImporter(presented: $showImporter))
    }
}

private struct FavoriteTracksView: View {
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("library.trackOrder") private var order: LibraryTrackOrder = .recent

    var body: some View {
        let favorites = library.tracks.filter(\.isFavorite)
        Group {
            if favorites.isEmpty {
                ContentUnavailableView("No Favorites Yet", systemImage: "heart", description: Text("Choose Add to Favorites from a track’s menu to keep it here."))
            } else {
                List { LibrarySongRows(tracks: order.arranged(favorites)) }.listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Favorites")
        .toolbar { if !favorites.isEmpty { ToolbarItem(placement: .topBarTrailing) { LibrarySortMenu(order: $order) } } }
    }
}

struct SearchView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var query = ""
    @State private var showImporter = false

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        Group {
            if library.isLoading {
                ProgressView("Opening library…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if library.tracks.isEmpty {
                LibraryEmptyState(importing: library.isImporting) { showImporter = true }
            } else if text.isEmpty {
                List {
                    Section("Recently Added") {
                        LibrarySongRows(tracks: Array(LibraryTrackOrder.recent.arranged(library.tracks).prefix(10)))
                    }
                }
                .listStyle(.insetGrouped)
            } else {
                let matches = LibraryTrackOrder.title.arranged(LibraryTrackOrder.matching(library.tracks, query: text))
                if matches.isEmpty {
                    ContentUnavailableView.search(text: text)
                } else {
                    List { Section("Tracks") { LibrarySongRows(tracks: matches) } }.listStyle(.insetGrouped)
                }
            }
        }
        .navigationTitle("Search")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Tracks, artists, or albums")
        .modifier(LocalAudioImporter(presented: $showImporter))
    }
}

/// Local-only analogue of Arsound My Wave. Never imply that a finite offline collection
/// can discover a remote catalog. The queue retains its identity when switching tabs.
@MainActor
struct WaveView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlaybackController
    @Environment(\.dynamicTypeSize) private var waveTextSize
    @State private var showsPlaylistName = false
    @State private var showsFavoriteConfirmation = false
    @State private var playlistName = ""
    @State private var capturedIDs: [UUID] = []
    @State private var isSavingWave = false
    @State private var waveSaved = false
    @State private var showsWaveTracks = false

    private var recommendations: [Track] {
        library.wave.recommendations(tracks: library.tracks)
    }

    private var displayedIDs: [UUID] {
        player.isWaveQueue ? player.queue.entries.map(\.trackID) : recommendations.map(\.id)
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    if !waveTextSize.isAccessibilitySize {
                        Image(systemName: "waveform")
                            .font(.largeTitle).foregroundStyle(Color("AccentColor"))
                            .accessibilityHidden(true)
                    }
                    // At accessibility sizes the navigation title already identifies the wave.
                    // Keep the explanatory copy compact so the main action fits without scrolling
                    // a long paragraph underneath the translucent navigation bar.
                    if waveTextSize.isAccessibilitySize {
                        Text("A mix from your library.")
                            .font(.body).foregroundStyle(Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Music for You").font(.title2.bold()).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                        Text("A personal mix from your imported music, based on favorites and listening.")
                            .font(.body).foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
                    }
                    if player.isWaveQueue && player.currentTrack != nil {
                        Button {
                            player.toggle()
                        } label: {
                            waveActionLabel(player.wantsPlayback ? "Pause Wave" : "Resume Wave",
                                            symbol: player.wantsPlayback ? "pause.fill" : "play.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("wave.toggle")
                    } else {
                        Button { player.startWave() } label: {
                            waveActionLabel("Play My Wave", symbol: "play.fill", enabled: !recommendations.isEmpty)
                        }
                        .buttonStyle(.plain)
                        .disabled(recommendations.isEmpty)
                        .accessibilityIdentifier("wave.play")
                    }
                    if player.isWaveQueue && !waveTextSize.isAccessibilitySize {
                        Button("Start New Wave") { player.startWave() }
                            .disabled(recommendations.isEmpty)
                            .accessibilityIdentifier("wave.restart")
                    }
                }
                .padding(.vertical, 8)
            }
            if waveTextSize.isAccessibilitySize {
                // Keep the main screen usable at AX sizes: the full track list has
                // its own native navigation destination and batch actions are in a
                // native menu. Nothing is hidden or rendered underneath the tab bar.
                Section {
                    Button { showsWaveTracks = true } label: {
                        HStack(spacing: 12) {
                            Text("Tracks")
                                .font(.body)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.forward")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(Color.primary)
                        .padding(.vertical, 4)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("wave.tracks")
                }
            } else {
                if !displayedIDs.isEmpty {
                    Section {
                        Button(action: preparePlaylist) {
                            Label("Save Wave as Playlist", systemImage: "plus.rectangle.on.rectangle")
                        }
                        .disabled(isSavingWave)
                        .accessibilityIdentifier("wave.savePlaylist")
                        Button(action: prepareFavorites) {
                            Label("Favorite All Tracks", systemImage: "heart")
                        }
                        .disabled(isSavingWave)
                        .accessibilityIdentifier("wave.favoriteAll")
                    }
                }
                waveTrackSections
            }
        }
        .navigationTitle("My Wave")
        .navigationBarTitleDisplayMode(waveTextSize.isAccessibilitySize ? .inline : .automatic)
        .navigationDestination(isPresented: $showsWaveTracks) {
            List { waveTrackSections }
                .navigationTitle("Tracks")
                .navigationBarTitleDisplayMode(.inline)
        }
        .alert("Save Wave as Playlist", isPresented: $showsPlaylistName) {
            TextField("Playlist Name", text: $playlistName)
            Button("Save") {
                let ids = capturedIDs, name = playlistName
                isSavingWave = true
                Task {
                    defer { isSavingWave = false }
                    do { try await library.saveNewPlaylist(name: name, trackIDs: ids); waveSaved = true }
                    catch { library.error = error.localizedDescription }
                }
            }
            .disabled(playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Favorite All Tracks?", isPresented: $showsFavoriteConfirmation, titleVisibility: .visible) {
            Button("Add to Favorites") {
                let ids = Set(capturedIDs)
                isSavingWave = true
                Task {
                    defer { isSavingWave = false }
                    do { try await library.favoriteAll(ids) }
                    catch { library.error = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Add the current wave’s tracks to your local favorites.") }
        .alert("Playlist Saved", isPresented: $waveSaved) { Button("OK", role: .cancel) {} }
        .toolbar {
            if waveTextSize.isAccessibilitySize && (!displayedIDs.isEmpty || player.isWaveQueue) {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        if player.isWaveQueue {
                            Button("Start New Wave", systemImage: "arrow.clockwise") { player.startWave() }
                                .disabled(recommendations.isEmpty)
                        }
                        if !displayedIDs.isEmpty {
                            Button("Save Wave as Playlist", systemImage: "plus.rectangle.on.rectangle", action: preparePlaylist)
                                .disabled(isSavingWave)
                            Button("Favorite All Tracks", systemImage: "heart", action: prepareFavorites)
                                .disabled(isSavingWave)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel("Wave Actions")
                    }
                    .accessibilityIdentifier("wave.actions")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                NavigationLink { WaveSettingsView() } label: {
                    Image(systemName: "gearshape").accessibilityLabel("My Wave Settings")
                }
                .accessibilityIdentifier("wave.settings")
            }
        }
    }
    private func preparePlaylist() {
        capturedIDs = displayedIDs
        playlistName = String(localized: "My Wave")
        showsPlaylistName = true
    }

    private func prepareFavorites() {
        capturedIDs = displayedIDs
        showsFavoriteConfirmation = true
    }

    @ViewBuilder private var waveTrackSections: some View {
        if player.isWaveQueue && !player.queue.entries.isEmpty {
            Section("Wave Queue") {
                ForEach(player.queue.entries) { entry in
                    if let track = library.track(id: entry.trackID) {
                        TrackRow(track: track, play: { player.select(entryID: entry.id) })
                            .accessibilityAddTraits(player.queue.current?.id == entry.id ? .isSelected : [])
                    }
                }
            }
        } else if recommendations.isEmpty {
            Section {
                Text("No eligible tracks. Import music or restore excluded tracks in My Wave settings.")
                    .foregroundStyle(.secondary)
            }
        } else {
            Section(waveTextSize.isAccessibilitySize ? LocalizedStringKey("For You") : LocalizedStringKey("Recommended Tracks")) {
                ForEach(recommendations) { track in
                    TrackRow(track: track, play: { player.startWave(startingTrack: track.id) })
                }
            }
        }
    }

    private func waveActionLabel(_ title: LocalizedStringKey, symbol: String, enabled: Bool = true) -> some View {
        Group {
            if waveTextSize.isAccessibilitySize { Text(title) }
            else { Label(title, systemImage: symbol) }
        }
        .font(.body.weight(.semibold))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(enabled ? Color.white : Color.secondary)
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .background(enabled ? Color("ActionFill") : Color(uiColor: .tertiarySystemFill), in: Capsule())
        .contentShape(Capsule())
    }

}

@MainActor
struct WaveSettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var confirmClear = false
    @State private var saving = false
    var body: some View {
        Form {
            Section {
                Toggle("Learn From Listening", isOn: Binding(
                    get: { library.wave.learnsFromListening },
                    set: { enabled in
                        saving = true
                        Task {
                            defer { saving = false }
                            do { try await library.setWaveLearning(enabled) }
                            catch { library.error = error.localizedDescription }
                        }
                    }
                ))
                .disabled(saving)
                .accessibilityIdentifier("wave.learning")
                NavigationLink { ListeningHistoryView() } label: { Text("Listening History") }
                Button("Clear Listening History", role: .destructive) { confirmClear = true }
                    .disabled(library.wave.records.isEmpty)
            } footer: {
                Text("Listening history stays on this device. Turning learning off stops recording new listening and skips. Favorites and exclusions still work.")
            }
            Section("Not for Me") {
                let excluded = library.tracks.filter { library.wave.excluded.contains($0.id) }
                if excluded.isEmpty {
                    Text("No excluded tracks").foregroundStyle(.secondary)
                } else {
                    ForEach(excluded) { track in
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: track.title).font(.body)
                                if !track.artist.isEmpty { Text(verbatim: track.artist).font(.subheadline).foregroundStyle(.secondary) }
                            }
                            Spacer(minLength: 4)
                            Button {
                                Task {
                                    do { try await library.setExcluded(track.id, excluded: false) }
                                    catch { library.error = error.localizedDescription }
                                }
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Restore to My Wave")
                            .accessibilityValue(Text(verbatim: track.title))
                            .accessibilityIdentifier("wave.restore.\(track.id.uuidString)")
                        }
                    }
                }
            }
        }
        .navigationTitle("My Wave Settings")
        .confirmationDialog("Clear Listening History?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) {
                Task {
                    do { try await library.clearWaveHistory() }
                    catch { library.error = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Favorites, your music and excluded tracks are kept.") }
    }
}

@MainActor
struct ListeningHistoryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlaybackController

    private var heard: [Track] {
        library.tracks.filter { library.wave.records[$0.id]?.lastHeard != nil }.sorted {
            (library.wave.records[$0.id]?.lastHeard ?? .distantPast) >
            (library.wave.records[$1.id]?.lastHeard ?? .distantPast)
        }
    }

    var body: some View {
        List {
            if heard.isEmpty {
                Section {
                    Text("Your listening history will appear here after you listen to tracks.")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(heard) { track in
                    VStack(alignment: .leading, spacing: 2) {
                        TrackRow(track: track, play: { player.play(trackIDs: [track.id]) })
                        if let date = library.wave.records[track.id]?.lastHeard {
                            Text(date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Listening History")
    }
}
