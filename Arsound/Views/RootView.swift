import ArsoundCore
import SwiftUI
import UIKit

/// The ID is explicitly checked before write; it stays device-local in Keychain.
@MainActor
final class ProviderSession: ObservableObject {
    @Published var jamendoClientID = ""
    @Published private(set) var verifiedCount: Int?
    @Published private(set) var storageUnavailable = false
    private let store: ProviderCredentialStore

    init(store: ProviderCredentialStore? = nil) {
        var service = "dev.decoder.arsound.provider"
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-ui-testing"), let run = ProcessInfo.processInfo.environment["ARSOUND_UITEST_RUN_ID"],
           UUID(uuidString: run) != nil { service += "." + run }
        #endif
        self.store = store ?? ProviderCredentialStore(service: service)
        do {
            #if DEBUG
            if store == nil && ProcessInfo.processInfo.arguments.contains("-reset-ui-testing") {
                try self.store.remove()
            }
            #endif
            jamendoClientID = try self.store.read() ?? ""
        } catch { storageUnavailable = true }
    }

    var connectionTitle: LocalizedStringKey {
        if storageUnavailable { return "Secure Storage Unavailable" }
        if jamendoClientID.isEmpty { return "Jamendo Not Connected" }
        if verifiedCount != nil { return "Jamendo Connected" }
        return "Jamendo ID Saved · Not Checked"
    }

    func saveVerifiedID(_ value: String, count: Int) throws {
        guard let normalized = ProviderCredentialStore.canonicalID(value) else {
            throw ProviderCredentialStore.StoreError.invalidID
        }
        do {
            try store.write(normalized)
            jamendoClientID = normalized
            verifiedCount = count
            storageUnavailable = false
        } catch { storageUnavailable = true; throw error }
    }

    func markVerified(_ value: String, count: Int) {
        if value == jamendoClientID { verifiedCount = count }
    }

    func markUnchecked(_ value: String) {
        if value == jamendoClientID { verifiedCount = nil }
    }

    func removeID() throws {
        do {
            try store.remove()
            jamendoClientID = ""
            verifiedCount = nil
            storageUnavailable = false
        } catch { storageUnavailable = true; throw error }
    }
}

/// Each tab is a stable navigation root. Opening or dismissing the player does
/// not rebuild the tabs, discard a search query, or pop a playlist detail.
@MainActor
struct RootView: View {
    @ObservedObject var library: LibraryStore
    // The mini-player subscribes to position/transport changes itself. Keeping a
    // plain reference here avoids rerendering four navigation stacks on every tick.
    let player: PlaybackController
    @ObservedObject var startup: AppStartup

    @StateObject private var providerSession = ProviderSession()
    @State private var selectedTab: Destination = .library
    @State private var presentsPlayer = false
    @State private var notices: [AppNotice] = []
    @AppStorage("appearanceMode") private var appearanceMode = "system"

    private enum Destination: Hashable { case library, wave, playlists, search, settings }

    var body: some View {
        Group {
            switch startup.phase {
            case .idle, .loading:
                ProgressView("Opening library…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("startup.loading")
            case .unavailable(let reason):
                ScrollView {
                    ContentUnavailableView {
                        Label("Library Unavailable", systemImage: "externaldrive.badge.exclamationmark")
                    } description: {
                        Text(verbatim: reason)
                            .textSelection(.enabled)
                    } actions: {
                        Button("Try Again") {
                            Task { await startup.open(library: library, player: player, retry: true) }
                        }
                        .arsoundPrimaryAction()
                        .accessibilityIdentifier("startup.retry")
                    }
                }
            case .ready:
                tabs
            }
        }
        .environmentObject(providerSession)
        .task { await startup.open(library: library, player: player) }
        .onChange(of: library.tracks) { _, _ in
            guard startup.phase == .ready else { return }
            player.reconcileLibrary()
        }
        .onReceive(library.$error) { message in
            if let message { enqueue(.library, message) }
        }
        .onReceive(player.$error) { message in
            if let message { enqueue(.playback, message) }
        }
        .onChange(of: startup.phase) { _, phase in
            guard phase == .ready else { return }
            // A restore warning may be published just before the gate opens.
            if let message = library.error { enqueue(.library, message) }
            if let message = player.error { enqueue(.playback, message) }
        }
        .sheet(isPresented: $presentsPlayer) {
            NowPlayingView()
                .safeAreaInset(edge: .bottom, spacing: 0) { noticeBar }
        }
        .preferredColorScheme(preferredAppearance)
    }

    private var preferredAppearance: ColorScheme? {
        switch appearanceMode {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    private var tabs: some View {
        TabView(selection: $selectedTab) {
            tab { LibraryView() }
                .tabItem { Label("Library", systemImage: "music.note.house") }
                .tag(Destination.library)
            tab { WaveView() }
                .tabItem { Label("My Wave", systemImage: "waveform") }
                .tag(Destination.wave)
            tab { PlaylistsView() }
                .tabItem { Label("Playlists", systemImage: "music.note.list") }
                .tag(Destination.playlists)
            tab { SearchView() }
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
                .tag(Destination.search)
            tab { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Destination.settings)
        }
    }

    private func tab<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack { content() }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    noticeBar
                    MiniPlayer { presentsPlayer = true }
                }
            }
    }

    /// Persistent, user-dismissible notices do not compete with Files, an editor,
    /// or the sheet presentation chain. Full error text is always available on tap.
    @ViewBuilder private var noticeBar: some View {
        if let first = notices.first {
            AppNoticeBar(notice: first) {
                notices.removeAll { $0.id == first.id }
                switch first.source {
                case .library:
                    if library.error == first.text { library.error = nil }
                case .playback:
                    if player.error == first.text { player.error = nil }
                }
            }
            .id(first.id)
        }
    }

    private func enqueue(_ source: AppNotice.Source, _ message: String) {
        guard startup.phase == .ready, !message.isEmpty,
              !notices.contains(where: { $0.source == source && $0.text == message }) else { return }
        notices.append(AppNotice(source: source, text: message))
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }
}

private struct AppNotice: Identifiable {
    enum Source: Equatable { case library, playback }
    let id = UUID()
    let source: Source
    let text: String
    var title: LocalizedStringKey { source == .library ? "Library Notice" : "Playback Notice" }
}

private struct AppNoticeBar: View {
    let notice: AppNotice
    let dismiss: () -> Void
    @State private var showsDetails = false

    var body: some View {
        HStack(spacing: 4) {
            Button { showsDetails = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
                    Text(verbatim: notice.text)
                        .font(.subheadline)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(notice.title))
            .accessibilityValue(Text(verbatim: notice.text))
            .accessibilityHint("Shows the full message.")
            .accessibilityIdentifier("notice.details")
            Button(action: dismiss) {
                Image(systemName: "xmark.circle")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Dismiss Notice")
            .accessibilityIdentifier("notice.dismiss")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .background(Color(uiColor: .secondarySystemBackground))
        .overlay(alignment: .top) { Divider().accessibilityHidden(true) }
        .alert(notice.title, isPresented: $showsDetails) {
            Button("Done") { dismiss() }
        } message: { Text(verbatim: notice.text) }
    }
}
