import ArsoundCore
import SafariServices
import SwiftUI

/// A row action is still a native button: it opens attribution first. Safari itself is
/// created only after the listener makes a second, explicit choice of provider route.
struct ProviderListeningLink<LabelContent: View>: View {
    private let route: ProviderPlaybackRoute?
    private let title: String?
    private let label: () -> LabelContent
    @State private var showingOptions = false

    init(source: CatalogSource, pageURL: URL, title: String? = nil,
         @ViewBuilder label: @escaping () -> LabelContent) {
        route = ProviderPlaybackRoute(source: source, pageURL: pageURL)
        self.title = title
        self.label = label
    }

    var body: some View {
        Button {
            if route != nil { showingOptions = true }
        } label: {
            label().frame(minHeight: 44)
        }
        .buttonStyle(.borderless)
        .disabled(route == nil)
        .sheet(isPresented: $showingOptions) {
            if let route {
                ProviderListeningSheet(route: route, title: title)
            }
        }
    }
}

private struct ProviderListeningSheet: View {
    let route: ProviderPlaybackRoute
    let title: String?
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: PlaybackController
    @State private var openedPage: BrowserPage?

    private struct BrowserPage: Identifiable {
        let url: URL
        var id: URL { url }
    }

    /// Simulated catalog entries are metadata fixtures, never real provider media or web
    /// requests. This guard is compiled out of release builds along with other test fixtures.
    private var allowsProviderNavigation: Bool {
        #if DEBUG
        return !ProcessInfo.processInfo.arguments.contains("-ui-testing")
        #else
        return true
        #endif
    }

    var body: some View {
        NavigationStack {
            List {
                attribution
                actions
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text("Listen with Provider", tableName: "ProviderListening"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: { dismiss() }) {
                        Text("Close", tableName: "ProviderListening")
                    }
                    .accessibilityIdentifier("provider.listening.close")
                }
            }
        }
        .sheet(item: $openedPage) { page in
            ProviderBrowser(url: page.url) { openedPage = nil }
                .ignoresSafeArea()
        }
    }

    private var attribution: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "play.circle")
                    .font(.largeTitle.weight(.medium))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(verbatim: title)
                        .font(.title2.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                Text(verbatim: route.source.name)
                    .font(title?.isEmpty == false ? .headline : .title2.weight(.semibold))
                    .accessibilityIdentifier("provider.listening.source")
                Text("Playback and availability are controlled by this provider. The app does not download the track or add it to your offline queue.",
                     tableName: "ProviderListening")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 6)
        }
    }

    private var actions: some View {
        Section {
            if let player = route.embeddedPlayerURL {
                Button(action: { open(player) }) {
                    Label {
                        Text("Open Provider Player", tableName: "ProviderListening")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "play.circle")
                    }
                    .frame(minHeight: 44, alignment: .leading)
                }
                .disabled(!allowsProviderNavigation)
                .accessibilityIdentifier("provider.listening.openPlayer")
            }
            Button(action: { open(route.originalPage) }) {
                Label {
                    Text("Open Original Page", tableName: "ProviderListening")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "safari")
                }
                .frame(minHeight: 44, alignment: .leading)
            }
            .disabled(!allowsProviderNavigation)
            .accessibilityIdentifier("provider.listening.openOriginal")
        } header: {
            Text("Provider Options", tableName: "ProviderListening")
        } footer: {
            Text("This opens a provider-hosted page in Safari. The provider may require sign-in, restrict access or show its own controls.",
                 tableName: "ProviderListening")
        }
    }

    private func open(_ url: URL) {
        // Only the two validated routes from this sheet can be opened, and only on a tap.
        guard allowsProviderNavigation, url == route.originalPage || url == route.embeddedPlayerURL else { return }
        // Do not mix local audio with the provider-controlled session. Preserve the local queue
        // and position; returning from the provider never automatically resumes sound.
        if player.wantsPlayback { player.toggle() }
        openedPage = BrowserPage(url: url)
    }
}

/// SafariServices, not a scripted web view or an app-managed AVPlayer. The official page
/// remains responsible for authorization, region restrictions and user playback controls.
private struct ProviderBrowser: UIViewControllerRepresentable {
    let url: URL
    let onClose: () -> Void

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let onClose: () -> Void
        init(onClose: @escaping () -> Void) { self.onClose = onClose }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { onClose() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onClose: onClose) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        let browser = SFSafariViewController(url: url, configuration: configuration)
        browser.dismissButtonStyle = .close
        browser.delegate = context.coordinator
        return browser
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
