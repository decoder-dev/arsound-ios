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
                    Text("Choose audio from Files to keep a copy in Crossound and listen offline.")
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
    @EnvironmentObject private var providerSession: ProviderSession
    @State private var query = ""
    @State private var showImporter = false

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = LibraryTrackOrder.title.arranged(LibraryTrackOrder.matching(library.tracks, query: text))
        List {
            Section {
                NavigationLink {
                    CatalogBrowseView(source: nil, clientID: $providerSession.jamendoClientID, initialQuery: text)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Search Online", systemImage: "magnifyingglass")
                            .font(.body.weight(.semibold))
                        Text("Automatically choose an available catalog.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                }
                .accessibilityIdentifier("search.automatic")
                ProviderConnectionLink()
                    .accessibilityIdentifier("search.providers")
                NavigationLink { OnlineDiscoveryView(initialQuery: text) } label: {
                    Label("Browse Catalogs and Recommendations", systemImage: "globe")
                        .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                }
                .accessibilityIdentifier("search.online")
            } header: {
                Text("Online Music")
            } footer: {
                Text("Search public catalogs; listen on official provider pages. The local library below is separate.")
            }
            if library.isLoading {
                Section { ProgressView("Opening library…") }
            } else if library.tracks.isEmpty {
                Section("On-Device Library") {
                    Text("No Local Audio Yet").foregroundStyle(.secondary)
                    Button("Import Audio", systemImage: "square.and.arrow.down") { showImporter = true }
                        .disabled(library.isImporting)
                }
            } else if text.isEmpty {
                Section("Recently Added") {
                    LibrarySongRows(tracks: Array(LibraryTrackOrder.recent.arranged(library.tracks).prefix(10)))
                }
            } else if matches.isEmpty {
                Section("On-Device Library") { Text("No Local Results").foregroundStyle(.secondary) }
            } else {
                Section("Tracks") { LibrarySongRows(tracks: matches) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Search")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Local Tracks")
        .modifier(LocalAudioImporter(presented: $showImporter))
    }
}

/// Local-only analogue of Arsound My Wave. Never imply that a finite offline collection
/// can discover a remote catalog. The queue retains its identity when switching tabs.
@MainActor
struct WaveView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var providerSession: ProviderSession
    @EnvironmentObject private var player: PlaybackController
    @Environment(\.dynamicTypeSize) private var waveTextSize
    @State private var showsPlaylistName = false
    @State private var showsFavoriteConfirmation = false
    @State private var playlistName = ""
    @State private var capturedIDs: [UUID] = []
    @State private var isSavingWave = false
    @State private var waveSaved = false
    @State private var showsWaveTracks = false
    @State private var showsWaveSettings = false
    @State private var showsOnlineWave = false

    private var recommendations: [Track] {
        let wave = library.wave
        return wave.recommendations(tracks: library.tracks, likedReferences: wave.likedSeeds(from: library.yandexReferences))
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
                    if waveTextSize.isAccessibilitySize {
                        // Same scalable standalone button layout as playback; the
                        // secondary action opens the complete native track list.
                        Button { showsWaveTracks = true } label: {
                            waveActionLabel("View Tracks", symbol: "music.note.list", secondary: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("wave.tracks")
                    } else if player.isWaveQueue {
                        Button("Start New Wave") { player.startWave() }
                            .disabled(recommendations.isEmpty)
                            .accessibilityIdentifier("wave.restart")
                    }
                }
                .padding(.vertical, 8)
            }
            if !waveTextSize.isAccessibilitySize {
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
            if !waveTextSize.isAccessibilitySize {
                Section {
                    NavigationLink { FavoriteDiscoveryView(clientID: $providerSession.jamendoClientID) } label: {
                        Label("Discover Online From Favorites", systemImage: "sparkles")
                            .foregroundStyle(Color.primary)
                            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("wave.online")
                } footer: {
                    Text("Search related tracks from your favorites and enabled imported likes. Providers control listening.")
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                }
            }
        }
        .navigationTitle("My Wave")
        .navigationBarTitleDisplayMode(waveTextSize.isAccessibilitySize ? .inline : .automatic)
        .navigationDestination(isPresented: $showsWaveTracks) {
            List { waveTrackSections }
                .navigationTitle("Tracks")
                .navigationBarTitleDisplayMode(.inline)
        }
        .navigationDestination(isPresented: $showsWaveSettings) { WaveSettingsView() }
        .navigationDestination(isPresented: $showsOnlineWave) {
            FavoriteDiscoveryView(clientID: $providerSession.jamendoClientID)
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
            if waveTextSize.isAccessibilitySize {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Discover Online From Favorites", systemImage: "sparkles") { showsOnlineWave = true }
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
                Button { showsWaveSettings = true } label: {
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

    private func waveActionLabel(_ title: LocalizedStringKey, symbol: String, enabled: Bool = true, secondary: Bool = false) -> some View {
        Group {
            if waveTextSize.isAccessibilitySize { Text(title) }
            else { Label(title, systemImage: symbol) }
        }
        .font(.body.weight(.semibold))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(enabled ? (secondary ? Color.primary : Color.white) : Color.secondary)
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .background(enabled && !secondary ? Color("ActionFill") : Color(uiColor: .tertiarySystemFill), in: Capsule())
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
                Toggle("Use Imported Yandex Likes", isOn: Binding(
                    get: { library.wave.includesImportedLikes },
                    set: { enabled in
                        saving = true
                        Task {
                            defer { saving = false }
                            do { try await library.setImportedLikesLearning(enabled) }
                            catch { library.error = error.localizedDescription }
                        }
                    }
                ))
                .disabled(saving)
                .accessibilityIdentifier("wave.yandexLikes")
                NavigationLink { ListeningHistoryView() } label: { Text("Listening History") }
                Button("Clear Listening History", role: .destructive) { confirmClear = true }
                    .disabled(library.wave.records.isEmpty)
            } footer: {
                Text("Listening history stays on this device. Turning learning off stops recording new listening and skips. Imported Yandex likes affect recommendations only when enabled; no history is uploaded.")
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

// MARK: - Official public discovery (separate from the imported music library)

@MainActor
private struct OnlineDiscoveryView: View {
    @EnvironmentObject private var providerSession: ProviderSession
    var initialQuery = ""
    var body: some View {
        List {
            Section {
                ProviderConnectionLink()
                    .accessibilityIdentifier("discovery.providers")
            }
            Section {
                NavigationLink { CatalogBrowseView(source: nil, clientID: $providerSession.jamendoClientID, initialQuery: initialQuery) } label: {
                    Label("Automatic", systemImage: "arrow.triangle.branch")
                }
                .accessibilityIdentifier("discovery.auto")
                NavigationLink { CatalogBrowseView(source: .audius, clientID: $providerSession.jamendoClientID, initialQuery: initialQuery) } label: {
                    Label("Audius", systemImage: "waveform")
                }
                .accessibilityIdentifier("discovery.audius")
                NavigationLink { CatalogBrowseView(source: .jamendo, clientID: $providerSession.jamendoClientID, initialQuery: initialQuery) } label: {
                    Label("Jamendo", systemImage: "music.note.list")
                }
                .accessibilityIdentifier("discovery.jamendo")
                NavigationLink { ListenBrainzView(clientID: $providerSession.jamendoClientID) } label: {
                    Label("ListenBrainz", systemImage: "sparkles")
                }
                .accessibilityIdentifier("discovery.listenbrainz")
            } header: {
                Text("Online Sources")
            } footer: {
                Text("Search public catalogs and explore recommendations. Listening uses the provider’s official player or page. Imported files stay in your library.")
            }
            Section {
                NavigationLink { FavoriteDiscoveryView(clientID: $providerSession.jamendoClientID) } label: {
                    Label("Discover From Favorites", systemImage: "heart.text.square")
                }
                .accessibilityIdentifier("discovery.favorites")
                NavigationLink { ProviderAudioQualityView() } label: {
                    Label("Audio Quality by Service", systemImage: "waveform.path")
                }
            }
            Section("More Discovery") {
                NavigationLink { AdditionalDiscoveryView(source: .openverse, initialQuery: initialQuery) } label: {
                    Label("Openverse", systemImage: "magnifyingglass")
                }
                .accessibilityIdentifier("discovery.openverse")
                NavigationLink { AdditionalDiscoveryView(source: .radio) } label: {
                    Label("Radio Browser", systemImage: "radio")
                }
                .accessibilityIdentifier("discovery.radio")
                NavigationLink { AdditionalServiceDirectoryView() } label: {
                    Label("More Music Services", systemImage: "globe")
                }
                .accessibilityIdentifier("discovery.moreServices")
            }
        }
        .navigationTitle("Online Discovery")
    }
}

@MainActor
private struct FavoriteDiscoveryView: View {
    @EnvironmentObject private var library: LibraryStore
    @Binding var clientID: String

    private var seeds: [YandexTrackReference] {
        func key(_ artist: String, _ title: String) -> String {
            (artist + "\u{1F}" + title).folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
        let local = library.tracks.filter { $0.isFavorite && !$0.artist.isEmpty && !library.wave.excluded.contains($0.id) }
            .map { YandexTrackReference(artist: $0.artist, title: $0.title) }
        let liked = library.wave.likedSeeds(from: library.yandexReferences)
        let blocked = Set(library.tracks.filter { library.wave.excluded.contains($0.id) }.map { key($0.artist, $0.title) })
        var seen = Set<String>()
        return Array((local + liked).filter {
            let identity = key($0.artist, $0.title)
            return !blocked.contains(identity) && seen.insert(identity).inserted
        }.prefix(50))
    }

    var body: some View {
        List {
            if seeds.isEmpty {
                ContentUnavailableView("No Favorite Seeds", systemImage: "heart",
                    description: Text("Favorite a local track with artist metadata, or import Yandex likes and enable them in My Wave settings."))
            } else {
                Section {
                    ForEach(Array(seeds.enumerated()), id: \.offset) { _, seed in
                        NavigationLink {
                            CatalogBrowseView(source: nil, clientID: $clientID, initialQuery: "\(seed.artist) \(seed.title)")
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: seed.title).font(.headline)
                                Text(verbatim: seed.artist).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } footer: {
                    Text("Choose a favorite as a discovery seed. Its text is only sent when you submit a catalog search. Similar recordings found by a provider are not guaranteed to be the same recording.")
                }
            }
        }
        .navigationTitle("Discover From Favorites")
    }
}

private struct ProviderAudioQualityView: View {
    var body: some View {
        List {
            Section("Local Audio") {
                Text("Crossound keeps your imported file unchanged. Actual codec, sample rate and bitrate depend on the file and device output.")
            }
            Section("Audius") {
                Text("Audius describes streaming at 320 kbps and 48 kHz. Availability and playback are controlled by Audius.")
                Link("Official Audio Quality Information", destination: URL(string: "https://help.audius.co/product/supported-files")!)
            }
            Section("Jamendo") {
                Text("Jamendo’s API documents MP3 96 kbps, variable bitrate MP3, Ogg and FLAC formats. Availability varies by track.")
                Link("Official Audio Quality Information", destination: URL(string: "https://developer.jamendo.com/v3.0/tracks/file")!)
            }
            Section("Yandex Music") {
                Text("Yandex Music offers lossless FLAC when available with Plus and Excellent quality selected.")
                Link("Official Audio Quality Information", destination: URL(string: "https://yandex.ru/support/music/ru/listening-and-settings/player-functions")!)
            }
            Section("ListenBrainz") {
                Text("ListenBrainz provides recommendation metadata, not audio.")
            }
        }
        .navigationTitle("Audio Quality by Service")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
struct CatalogBrowseView: View {
    let source: CatalogSource?
    @Binding var clientID: String
    @State private var query: String
    @State private var chosenSource: CatalogSource?
    @State private var usedFallback = false
    @State private var partialFailure = false
    @State private var showingSimilar = false
    @State private var similarSeedArtist: String?
    @State private var tracks: [CatalogTrack] = []
    @State private var loading = false
    @State private var completed = false
    @State private var failure: LocalizedStringKey?
    @State private var request: Task<Void, Never>?
    @State private var generation = UUID()
    private enum Field: Hashable { case query }
    @FocusState private var focused: Field?

    init(source: CatalogSource?, clientID: Binding<String>, initialQuery: String = "") {
        self.source = source
        _clientID = clientID
        _query = State(initialValue: initialQuery)
    }

    private var configured: Bool {
        source != .jamendo || !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            if source == .jamendo || source == nil { jamendoSetup }

            Section {
                TextField("Track or Artist", text: $query)
                    .focused($focused, equals: .query)
                    .accessibilityIdentifier("catalog.query")
                    .submitLabel(.search)
                    .onSubmit { if canSearch { load(trending: false) } }
                Button("Search Catalog") { load(trending: false) }
                    .disabled(!canSearch)
                    .accessibilityIdentifier("catalog.search")
                Button("Trending Tracks") { load(trending: true) }
                    .disabled(!configured || loading)
                    .accessibilityIdentifier("catalog.trending")
            } footer: {
                if source == nil {
                    Text("Automatic may send your submitted query to both configured catalogs. Listening opens the provider’s official player or page.")
                } else {
                    Text("Only the search terms you submit are sent to this service. Listening opens its official player or page.")
                }
            }

            if loading {
                Section {
                    ProgressView("Searching Catalog…")
                    Button("Cancel") { stop() }
                }
            } else if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.primary)
                        .accessibilityIdentifier("catalog.error")
                    if source == .audius {
                        NavigationLink { CatalogBrowseView(source: .jamendo, clientID: $clientID, initialQuery: query) } label: {
                            Text("Try Jamendo")
                        }
                        .accessibilityIdentifier("catalog.tryJamendo")
                    }
                }
            } else if completed && tracks.isEmpty {
                Section {
                    if showingSimilar, let similarSeedArtist {
                        Text("No Similar Tracks Returned").foregroundStyle(.secondary)
                        Button("Search This Artist Instead") {
                            query = similarSeedArtist
                            load(trending: false)
                        }
                        .accessibilityIdentifier("catalog.similarArtist")
                    } else {
                        Text("No Results in This Catalog").foregroundStyle(.secondary)
                    }
                    if partialFailure {
                        Text("Some catalogs could not be reached.").foregroundStyle(.secondary)
                    }
                }
            } else if !tracks.isEmpty {
                Section(showingSimilar ? LocalizedStringKey("Similar Tracks") : LocalizedStringKey("Results")) {
                    if source == nil, let chosenSource {
                        LabeledContent("Selected Source", value: chosenSource.name)
                            .accessibilityIdentifier("catalog.selectedSource")
                        if usedFallback {
                            Text("Switched to an available catalog.").foregroundStyle(.secondary)
                                .accessibilityIdentifier("catalog.fallback")
                        }
                    }
                    ForEach(tracks) { track in
                        if track.hasValidPage {
                            VStack(alignment: .leading, spacing: 4) {
                                ProviderListeningLink(source: track.source, pageURL: track.pageURL, title: track.title) {
                                    VStack(alignment: .leading, spacing: 5) {
                                    Text(verbatim: track.title).font(.headline).foregroundStyle(Color.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(verbatim: track.artist).font(.subheadline).foregroundStyle(Color(uiColor: .secondaryLabel))
                                        .fixedSize(horizontal: false, vertical: true)
                                    Label {
                                        Text(verbatim: track.source.name)
                                    } icon: { Image(systemName: "arrow.up.right.square").accessibilityHidden(true) }
                                        .font(.subheadline)
                                }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                }
                                .accessibilityHint("Shows listening options on the provider’s official page.")
                                .accessibilityIdentifier("catalog.track.\(track.id)")
                                if track.source == .jamendo && !clientID.isEmpty {
                                    Button("Find Similar Tracks", systemImage: "sparkles") {
                                        load(trending: false, similarID: track.remoteID)
                                    }
                                    .buttonStyle(.borderless)
                                    .frame(minHeight: 44, alignment: .leading)
                                    .accessibilityIdentifier("catalog.similar.\(track.id)")
                                }
                            }
                        }
                    }
                }
            }
            Section("Provider Information") {
                if source == nil || source == .audius {
                    Link("Audius API Terms", destination: URL(string: "https://redirect.audius.co/documents/ApiTerms.pdf")!)
                    Link("Audius Privacy Policy", destination: URL(string: "https://redirect.audius.co/documents/PrivacyPolicy.pdf")!)
                }
                if source == nil || source == .jamendo {
                    Link("Jamendo API Terms", destination: URL(string: "https://devportal.jamendo.com/api_terms_of_use")!)
                    Link("Jamendo", destination: URL(string: "https://www.jamendo.com/")!)
                }
            }
        }
        .navigationTitle(source.map { Text(verbatim: $0.name) } ?? Text("Automatic"))
        .onDisappear { stop(); tracks = []; completed = false }
    }

    private var jamendoSetup: some View {
        Section {
            ProviderConnectionLink(jamendoOnly: true)
                .accessibilityIdentifier("catalog.configure")
        } footer: {
            if source == nil {
                Text("Automatic checks Jamendo first when connected, then Audius if needed.")
            } else if !configured {
                Text("Connect Jamendo before searching or opening its charts.")
            }
        }
    }

    private var canSearch: Bool {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return configured && !loading && !clean.isEmpty && clean.utf8.count <= 256
    }

    private func stop() {
        request?.cancel()
        request = nil
        generation = UUID()
        loading = false
    }

    private func load(trending: Bool, similarID: String? = nil) {
        stop()
        let submitted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard configured, similarID != nil || trending || (!submitted.isEmpty && submitted.utf8.count <= 256) else { return }
        focused = nil
        let currentID = generation
        let key = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        loading = true
        completed = false
        failure = nil
        chosenSource = nil
        usedFallback = false
        partialFailure = false
        showingSimilar = similarID != nil
        similarSeedArtist = similarID.flatMap { seed in tracks.first(where: { $0.remoteID == seed })?.artist }
        tracks = []
        request = Task {
            do {
                let found: [CatalogTrack]
                let http = discoveryHTTP()
                var automatic: AutomaticCatalogResult?
                if let similarID {
                    found = try await JamendoCatalog(clientID: key, http: http).similar(to: similarID)
                } else {
                switch source {
                case nil:
                    let client = AutomaticCatalog(jamendoClientID: key, http: http)
                    let result = try await (trending ? client.trending() : client.search(submitted))
                    found = result.tracks
                    automatic = result
                case .audius?:
                    let client = AudiusCatalog(http: http)
                    found = try await (trending ? client.trending() : client.search(submitted))
                case .jamendo?:
                    let client = JamendoCatalog(clientID: key, http: http)
                    found = try await (trending ? client.trending() : client.search(submitted))
                }
                }
                guard !Task.isCancelled, generation == currentID else { return }
                chosenSource = similarID == nil ? automatic?.selectedSource : .jamendo
                usedFallback = (automatic?.attemptedSources.count ?? 0) > 1
                partialFailure = !(automatic?.failedSources.isEmpty ?? true)
                var seen = Set<String>()
                tracks = found.filter { $0.hasValidPage && seen.insert($0.id).inserted }
                completed = true
            } catch {
                guard !Task.isCancelled, generation == currentID else { return }
                failure = (source == .jamendo || similarID != nil) ? jamendoConnectionError(error) : discoveryError(error)
            }
            if generation == currentID { loading = false; request = nil }
        }
    }
}

@MainActor
private struct ListenBrainzView: View {
    @Binding var clientID: String
    @State private var username = ""
    @State private var results: [ListenBrainzRecommendation] = []
    @State private var loading = false
    @State private var completed = false
    @State private var failure: LocalizedStringKey?
    @State private var request: Task<Void, Never>?
    @State private var generation = UUID()
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("ListenBrainz Username", text: $username)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($focused)
                    .accessibilityIdentifier("listenbrainz.username")
                    .submitLabel(.search)
                    .onSubmit { if canLoad { load() } }
                Button("Find Recommendations") { load() }
                    .disabled(!canLoad)
                    .accessibilityIdentifier("listenbrainz.load")
            } footer: {
                Text("Enter a public ListenBrainz username. Crossound does not submit your library or listening history.")
            }
            if loading {
                Section {
                    ProgressView("Loading Recommendations…")
                    Button("Cancel") { stop() }
                }
            } else if let failure {
                Section { Label(failure, systemImage: "exclamationmark.circle") }
            } else if completed && results.isEmpty {
                Section {
                    Text("No Recommendations Yet")
                    Text("The public profile may not have enough listening history.").foregroundStyle(.secondary)
                }
            } else if !results.isEmpty {
                Section {
                    ForEach(results) { track in
                        NavigationLink {
                            CatalogBrowseView(source: nil, clientID: $clientID, initialQuery: "\(track.artist) \(track.title)")
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: track.title).font(.headline)
                                Text(verbatim: track.artist).font(.subheadline).foregroundStyle(.secondary)
                                Text("Search Available Catalogs").font(.caption).foregroundStyle(.tint)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityIdentifier("listenbrainz.result.\(track.id)")
                    }
                } header: {
                    Text("Recommended Tracks")
                } footer: {
                    Text("Suggestions are from ListenBrainz. Search results may not contain the exact same recording.")
                }
            }
            Section("Provider Information") {
                Link("ListenBrainz", destination: URL(string: "https://listenbrainz.org/")!)
                Link("ListenBrainz Privacy", destination: URL(string: "https://metabrainz.org/gdpr")!)
            }
        }
        .navigationTitle("ListenBrainz")
        .onDisappear { stop() }
    }

    private var canLoad: Bool {
        let clean = username.trimmingCharacters(in: .whitespacesAndNewlines)
        return !loading && !clean.isEmpty && clean.utf8.count <= 128
    }

    private func stop() { request?.cancel(); request = nil; generation = UUID(); loading = false }

    private func load() {
        guard canLoad else { return }
        stop()
        focused = false
        let currentID = generation
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        loading = true; completed = false; failure = nil; results = []
        request = Task {
            do {
                let found = try await ListenBrainzRecommendations(http: discoveryHTTP()).recommendations(for: name)
                guard !Task.isCancelled, generation == currentID else { return }
                results = found
                completed = true
            } catch {
                guard !Task.isCancelled, generation == currentID else { return }
                failure = discoveryError(error)
            }
            if generation == currentID { loading = false; request = nil }
        }
    }
}

private func discoveryError(_ error: Error) -> LocalizedStringKey {
    if let automatic = error as? AutomaticCatalogError {
        switch automatic {
        case .denied: return "Provider Denied Access. Try Another Catalog."
        case .queryTooLong: return "Search Query Is Too Long."
        case .unavailable: return "No Configured Catalog Is Available."
        }
    }
    if (error as? CatalogHTTPError) == .rateLimited { return "Too Many Requests. Try Again Later." }
    if (error as? CatalogHTTPError) == .status(403) || (error as? CatalogHTTPError) == .status(451) {
        return "Provider Denied Access. Try Another Catalog."
    }
    // Never display raw transport errors containing a search URL or developer ID.
    return "Couldn’t Load Online Results. Check Your Connection and Settings."
}

func discoveryHTTP() -> any CatalogHTTPClient {
    #if DEBUG
    let args = ProcessInfo.processInfo.arguments
    if args.contains("-ui-testing") && args.contains("-catalog-fixtures") { return DiscoveryFixtureHTTP() }
    #endif
    return URLSessionCatalogHTTPClient()
}

#if DEBUG
private struct DiscoveryFixtureHTTP: CatalogHTTPClient {
    func data(for request: URLRequest) async throws -> Data {
        guard let url = request.url else { throw CatalogHTTPError.invalidRequest }
        // Synthetic metadata only. These pages are never opened in tests.
        let json: String
        switch url.host {
        case "api.audius.co":
            if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: {
                $0.name == "query" && $0.value == "all-denied"
            }) == true { throw CatalogHTTPError.status(403) }
            json = """
            {"data":[{"id":"F1xture","title":"Catalog Fixture","duration":180,"permalink":"/fixture/catalog-fixture","user":{"name":"Fixture Artist","handle":"fixture"},"is_streamable":true,"is_available":true,"is_unlisted":false,"is_delete":false,"is_stream_gated":false,"is_download_gated":false}]}
            """
        case "api.jamendo.com":
            if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: {
                $0.name == "client_id" && $0.value == "invalid-fixture"
            }) == true {
                return Data(#"{"headers":{"code":5,"status":"failed"},"results":[]}"#.utf8)
            }
            if url.path.contains("/tracks/similar") {
                return Data("""
                {"headers":{"code":0,"status":"success"},"results":[{"id":"1235","name":"Similar Fixture","artist_name":"Another Fixture Artist","duration":130}]}
                """.utf8)
            }
            if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: {
                $0.name == "search" && $0.value == "denied"
            }) == true { throw CatalogHTTPError.status(403) }
            json = """
            {"headers":{"code":0,"status":"success"},"results":[{"id":"1234","name":"Jamendo Fixture","artist_name":"Fixture Artist","duration":120}]}
            """
        case "api.openverse.org":
            json = """
            {"results":[{"id":"33333333-3333-4333-8333-333333333333","title":"Openverse Fixture","creator":"Fixture Creator","source":"jamendo","license":"by","license_version":"4.0","category":"music","mature":false}]}
            """
        case "all.api.radio-browser.info":
            json = """
            [{"name":"fixture1.api.radio-browser.info"}]
            """
        case "fixture1.api.radio-browser.info":
            json = """
            [{"stationuuid":"44444444-4444-4444-8444-444444444444","name":"Radio Fixture","countrycode":"RU","homepage":"https://radio-fixture.example.org/","codec":"MP3","bitrate":128}]
            """
        case "api.listenbrainz.org":
            if url.path.contains("/playlists/recommendations") {
                json = """
                {"playlists":[{"playlist":{"identifier":"https://listenbrainz.org/playlist/11111111-1111-4111-8111-111111111111"}}]}
                """
            } else {
                json = """
                {"playlist":{"track":[{"title":"Recommendation Fixture","creator":"Fixture Artist","identifier":["https://musicbrainz.org/recording/22222222-2222-4222-8222-222222222222"]}]}}
                """
            }
        default: throw CatalogHTTPError.invalidRequest
        }
        return Data(json.utf8)
    }
}
#endif
