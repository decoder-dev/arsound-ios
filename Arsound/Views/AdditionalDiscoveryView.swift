import ArsoundCore
import SwiftUI

/// Separate discovery indexes do not silently become part of the track matcher,
/// the local library, or the Now Playing queue.
@MainActor
struct AdditionalDiscoveryView: View {
    enum Source { case openverse, radio
        var title: String { self == .openverse ? "Openverse" : "Radio Browser" }
    }
    let source: Source
    @State private var query: String
    @State private var russiaOnly = true
    @State private var state: ResultState = .idle
    @State private var task: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var station: RadioDirectoryStation?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    private enum ResultState {
        case idle, loading, music([OpenverseMusicResult]), radio([RadioDirectoryStation]), failed(LocalizedStringKey)
    }

    init(source: Source, initialQuery: String = "") {
        self.source = source
        _query = State(initialValue: source == .openverse ? initialQuery : "")
    }

    private var isLoading: Bool { if case .loading = state { return true }; return false }
    private var validQuery: Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.utf8.count <= 256 && term.count <= 200 && (source == .radio || !term.isEmpty)
    }

    var body: some View {
        List {
            Section {
                TextField(source == .radio ? LocalizedStringKey("Station Name (Optional)") : LocalizedStringKey("Search Openverse Music"),
                          text: $query)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { if validQuery && !isLoading { lookup() } }
                    .accessibilityIdentifier("extraDiscovery.query")
                if source == .radio {
                    Toggle("Russian Stations Only", isOn: $russiaOnly)
                        .accessibilityIdentifier("extraDiscovery.russia")
                }
                Button {
                    lookup()
                } label: {
                    Label(source == .radio ? "Find Stations" : "Find Music", systemImage: "magnifyingglass")
                        .frame(minHeight: 44)
                }
                .disabled(!validQuery || isLoading)
                .accessibilityIdentifier("extraDiscovery.submit")
            } footer: {
                Text(source == .radio
                     ? "Search the public station directory. Only HTTPS homepages are shown, not audio streams."
                     : "Search openly licensed music metadata. Verify the license and listen on the original service through Openverse.")
            }
            results
        }
        .navigationTitle(source.title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: query) { _, _ in reset() }
        .onChange(of: russiaOnly) { _, _ in reset() }
        .onDisappear { if isLoading { reset() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active && isLoading { reset() } }
        .alert("Open Station Website?", isPresented: Binding(
            get: { station != nil }, set: { if !$0 { station = nil } }),
            presenting: station) { selected in
                Button("Open Website") { openURL(selected.homepage) }
                Button("Cancel", role: .cancel) {}
            } message: { selected in
                Text("Radio Browser lists this community-provided website: \(selected.homepage.host ?? ""). Crossound has not verified it.")
            }
    }

    @ViewBuilder private var results: some View {
        switch state {
        case .idle:
            Section {
                Label(source == .radio ? "Choose a station name or browse by country." : "Enter an artist, title or genre, then search.",
                      systemImage: source == .radio ? "radio" : "music.note")
                    .foregroundStyle(.secondary)
            }
        case .loading:
            Section {
                ProgressView("Searching…")
                Button("Cancel Lookup", role: .cancel) { reset() }
            }
        case .failed(let reason):
            Section {
                Label(reason, systemImage: "exclamationmark.circle").foregroundStyle(.primary)
                    .accessibilityIdentifier("extraDiscovery.error")
                Button("Try Again") { lookup() }.disabled(!validQuery)
            }
        case .music(let rows):
            Section("Openverse Results") {
                if rows.isEmpty { Text("No Results").foregroundStyle(.secondary) }
                ForEach(rows) { row in
                    Link(destination: row.page) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: row.title).font(.body.weight(.medium))
                            Text(verbatim: row.creator).font(.subheadline)
                            Text(verbatim: row.source + " · " + row.license).font(.caption)
                            Label("Open on Openverse", systemImage: "arrow.up.right.square")
                                .font(.subheadline)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("extraDiscovery.music." + row.id.uuidString.lowercased())
                }
            }
        case .radio(let rows):
            Section("Station Websites") {
                if rows.isEmpty { Text("No HTTPS Station Websites Found").foregroundStyle(.secondary) }
                ForEach(rows) { row in
                    Button { station = row } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: row.name).font(.body.weight(.medium))
                            Text(verbatim: row.homepage.host ?? "").font(.subheadline).foregroundStyle(.secondary)
                            if let codec = row.codec, let bitrate = row.bitrate {
                                Text("\(codec) · \(bitrate) kbps (listed)").font(.caption).foregroundStyle(.secondary)
                            }
                            Label("Open Website", systemImage: "arrow.up.right.square").font(.subheadline)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("extraDiscovery.radio." + row.id.uuidString.lowercased())
                }
            }
        }
    }

    private func reset() {
        generation = UUID()
        task?.cancel(); task = nil; state = .idle
    }

    private func lookup() {
        guard validQuery, !isLoading else { return }
        focused = false
        let token = UUID(), term = query, onlyRU = russiaOnly
        generation = token; state = .loading
        task?.cancel()
        task = Task { @MainActor in
            defer { if generation == token { task = nil } }
            do {
                let http = discoveryHTTP()
                let result: ResultState
                switch source {
                case .openverse: result = .music(try await OpenverseMusicCatalog(http: http).search(term))
                case .radio: result = .radio(try await RadioDirectoryCatalog(http: http).search(term, russiaOnly: onlyRU))
                }
                try Task.checkCancellation()
                guard generation == token else { return }
                state = result
            } catch {
                guard !Task.isCancelled, generation == token else { return }
                if (error as? CatalogHTTPError) == .rateLimited {
                    state = .failed("Too Many Requests. Try Again Later.")
                } else if let issue = error as? CatalogHTTPError, case .status(let code) = issue,
                          [401, 403, 451].contains(code) {
                    state = .failed("Provider Denied Access. Try Another Catalog.")
                } else {
                    state = .failed("Couldn’t Load Online Results. Check Your Connection and Settings.")
                }
            }
        }
    }
}

/// No unverified external catalog APIs or misleading availability claims.
struct AdditionalServiceDirectoryView: View {
    private let sites: [(String, String)] = [
        ("PromoDJ", "https://promodj.com/"),
        ("RealMusic", "https://www.realrocks.ru/"),
        ("Зайцев.Нет", "https://zaycev.net/"),
        ("Ритм / ТОПОТ", "https://topot.im/music"),
        ("TerraMusic", "https://www.terramusic.ru/"),
        ("МузАртель", "https://myzartel.ru/"),
        ("SoundCloud", "https://soundcloud.com/")
    ]

    var body: some View {
        List {
            Section {
                ForEach(sites.indices, id: \.self) { index in
                    let site = sites[index]
                    Link(destination: URL(string: site.1)!) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(site.0, systemImage: "arrow.up.right.square")
                            Text("Official Website · Links Only").font(.caption).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("extraDiscovery.site.\(index)")
                }
            } footer: {
                Text("These services open in your browser. Catalog API access has not been established; their availability, login and listening terms are controlled by each service.")
            }
        }
        .navigationTitle("More Music Services")
        .navigationBarTitleDisplayMode(.inline)
    }
}
