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
