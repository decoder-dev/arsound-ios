import ArsoundCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private var model: ShareModel?
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel(context: extensionContext)
        self.model = model
        let host = UIHostingController(rootView: SharePreview(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
        model.load()
    }
}

@MainActor
private final class ShareModel: ObservableObject {
    @Published var reference: YandexPlaylistReference?
    @Published var loading = true
    @Published var copied = false
    private weak var context: NSExtensionContext?

    init(context: NSExtensionContext?) { self.context = context }
    func load() {
        let providers = (context?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) }) else {
            loading = false
            return
        }
        // Safari's documented preprocessing key. Ignore all other input items.
        provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier, options: nil) { [weak self] item, _ in
            let outer = item as? [String: Any]
            let result = outer?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any]
            let payload = result?["payload"] as? String
            let ref = payload.flatMap { try? SafariPlaylistTransfer.decodeJSON($0) }
            Task { @MainActor [weak self] in
                self?.reference = ref
                self?.loading = false
            }
        }
    }
    func copy() {
        guard let reference, let text = try? SafariPlaylistTransfer.encode(reference) else { return }
        // Explicit user action only; no background reads or sync to other devices.
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]],
                                     options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
        copied = true
    }
    func close() { context?.completeRequest(returningItems: nil, completionHandler: nil) }
}

private struct SharePreview: View {
    @ObservedObject var model: ShareModel
    var body: some View {
        NavigationStack {
            List {
                if model.loading {
                    ProgressView("Reading visible track names…")
                } else if let ref = model.reference {
                    Section {
                        Text(verbatim: ref.title).font(.headline)
                        LabeledContent("Track Names", value: ref.tracks.count.formatted())
                        Text("Only rendered track rows are included. This may not be the whole playlist. Review before copying.")
                            .foregroundStyle(.secondary)
                        Button { model.copy() } label: { Label("Copy Playlist", systemImage: "doc.on.doc") }
                        if model.copied {
                            Text("Copied. Open Crossound → Playlists → Import from Yandex Music → Paste.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section("Track Names") {
                        ForEach(ref.tracks) { track in
                            VStack(alignment: .leading) {
                                Text(verbatim: track.title).font(.body)
                                Text(verbatim: track.artist).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    ContentUnavailableView("No Visible Track Rows Found", systemImage: "music.note.list",
                        description: Text("Open a Yandex Music playlist directly in Safari and wait for its track list to appear. Only rendered artist and title links are supported."))
                }
            }
            .navigationTitle("Crossound")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(model.copied ? LocalizedStringKey("Done") : LocalizedStringKey("Close")) { model.close() } } }
        }
    }
}
