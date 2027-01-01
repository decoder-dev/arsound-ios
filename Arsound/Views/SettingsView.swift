import ArsoundCore
import SwiftUI
import UIKit

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("appearanceMode") private var appearance = "system"
    @State private var storedBytes: Int64?
    @State private var unavailableFiles = 0

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Color Scheme", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .accessibilityIdentifier("settings.appearance")
                // iOS owns per-app language selection and reloads all localized resources.
                Link(destination: URL(string: UIApplication.openSettingsURLString)!) {
                    LabeledContent("App Language", value: Bundle.main.preferredLocalizations.first == "ru" ? "Русский" : "English")
                }
                .accessibilityHint("Opens iOS Settings to change the app language.")
                .accessibilityIdentifier("settings.language")
            }
            Section("Your Library") {
                LabeledContent("Tracks", value: library.tracks.count.formatted())
                LabeledContent("Playlists", value: library.playlists.count.formatted())
                if let storedBytes {
                    LabeledContent("Imported File Storage", value: ByteCountFormatter.string(fromByteCount: storedBytes, countStyle: .file))
                    if unavailableFiles > 0 {
                        Text("Unavailable library files: \(unavailableFiles)").foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView("Calculating Storage…")
                }
                NavigationLink {
                    PublicBookmarksView()
                } label: {
                    Label("SoundCloud Bookmarks", systemImage: "bookmark")
                }
                .accessibilityIdentifier("settings.bookmarks")
            }
            Section("Online Music") {
                ProviderConnectionLink()
                    .accessibilityIdentifier("settings.providers")
            }
            Section("Listening") {
                NavigationLink { WaveSettingsView() } label: {
                    Label("My Wave", systemImage: "waveform")
                }
                NavigationLink { ListeningHistoryView() } label: {
                    Label("Listening History", systemImage: "clock")
                }
            }
            Section("Privacy") {
                Text("Crossound stores imported audio, lyrics and playlists on this device. It doesn’t upload your library or require an account.")
                Text("Bookmarks open outside Crossound only when you choose one. They don’t add audio to your library.")
                Text("Online Discovery sends only requests you submit to your selected provider. It does not upload local files or listening history.")
            }
            Section("About") {
                LabeledContent("App", value: "Crossound").accessibilityIdentifier("settings.appName")
                LabeledContent("Developer", value: "decoder-dev").accessibilityIdentifier("settings.developer")
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    LabeledContent("Version", value: version)
                }
                Text("An independent player for your own audio files and public music discovery. Not affiliated with online providers.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Settings")
        .task(id: library.tracks.map(\.fileName)) {
            let storage = await library.managedStorageSize()
            guard !Task.isCancelled else { return }
            storedBytes = storage.bytes
            unavailableFiles = storage.unavailable
        }
    }
}

private struct BookmarkEditorItem: Identifiable {
    let id: UUID
    let existing: SoundCloudBookmark?
    init(_ existing: SoundCloudBookmark? = nil) {
        self.existing = existing
        id = existing?.id ?? UUID()
    }
}

@MainActor
private struct PublicBookmarksView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.openURL) private var openURL
    @State private var editor: BookmarkEditorItem?
    @State private var pendingDeletion: SoundCloudBookmark?
    @State private var openFailed = false

    var body: some View {
        List {
            if library.bookmarks.isEmpty {
                ContentUnavailableView {
                    Label("No Bookmarks", systemImage: "bookmark")
                } description: {
                    Text("Save public SoundCloud links here. They open outside the player.")
                } actions: {
                    Button("Add Bookmark") { editor = BookmarkEditorItem() }
                        .arsoundPrimaryAction()
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(library.bookmarks) { bookmark in
                        HStack(spacing: 8) {
                            Button {
                                // Recheck stored data, not just text entered in this editor.
                                guard SoundCloudBookmark.isValidURL(bookmark.url) else {
                                    openFailed = true
                                    return
                                }
                                openURL(bookmark.url) { accepted in
                                    if !accepted { openFailed = true }
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: bookmark.title)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                                        Image(systemName: "arrow.up.right.square")
                                            .accessibilityHidden(true)
                                        Text(verbatim: bookmark.url.absoluteString)
                                            .lineLimit(2)
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: bookmark.title))
                            .accessibilityValue(Text(verbatim: bookmark.url.absoluteString))
                            .accessibilityHint("Opens this public link outside Crossound.")
                            .accessibilityAddTraits(.isLink)
                            Menu {
                                Button("Edit Bookmark", systemImage: "pencil") { editor = BookmarkEditorItem(bookmark) }
                                Button("Delete Bookmark", systemImage: "trash", role: .destructive) { pendingDeletion = bookmark }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Bookmark Actions")
                            .accessibilityValue(Text(verbatim: bookmark.title))
                        }
                    }
                } footer: {
                    Text("These are links, not audio files. Opening a link leaves Crossound.")
                }
            }
        }
        .navigationTitle("SoundCloud Bookmarks")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Bookmark", systemImage: "plus") { editor = BookmarkEditorItem() }
                    .accessibilityIdentifier("bookmarks.add")
            }
        }
        .sheet(item: $editor) { item in
            BookmarkEditor(item: item)
        }
        .confirmationDialog("Delete Bookmark?", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), titleVisibility: .visible, presenting: pendingDeletion) { bookmark in
            Button("Delete Bookmark", role: .destructive) {
                library.updateBookmarks(library.bookmarks.filter { $0.id != bookmark.id })
            }
            Button("Cancel", role: .cancel) {}
        } message: { bookmark in
            Text("Remove “\(bookmark.title)” from this device?")
        }
        .alert("Couldn’t Open Bookmark", isPresented: $openFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Crossound can only open public SoundCloud track and playlist links.")
        }
    }
}

@MainActor
private struct BookmarkEditor: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let item: BookmarkEditorItem
    @State private var title: String
    @State private var address: String
    @State private var confirmDiscard = false
    @State private var isSaving = false
    @State private var saveFailed = false

    init(item: BookmarkEditorItem) {
        self.item = item
        _title = State(initialValue: item.existing?.title ?? "")
        _address = State(initialValue: item.existing?.url.absoluteString ?? "")
    }

    private var validatedURL: URL? {
        let clean = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.utf8.count <= 2_048,
              let url = URL(string: clean, encodingInvalidCharacters: false),
              SoundCloudBookmark.isValidURL(url) else { return nil }
        return url
    }
    private var isDirty: Bool {
        title != (item.existing?.title ?? "") || address != (item.existing?.url.absoluteString ?? "")
    }
    private var canSave: Bool { !isSaving && validatedURL != nil && title.utf8.count <= 512 && isDirty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name (optional)", text: $title)
                        .accessibilityIdentifier("bookmarks.name")
                    TextField("Public SoundCloud URL", text: $address, axis: .vertical)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("bookmarks.url")
                } footer: {
                    if !address.isEmpty && validatedURL == nil {
                        Label("Enter a full HTTPS track or playlist link without a private token, query or fragment.",
                              systemImage: "exclamationmark.circle")
                    } else if title.utf8.count > 512 {
                        Label("Use a shorter name.", systemImage: "exclamationmark.circle")
                    } else {
                        Text("Use the full soundcloud.com link, not a short link. Nothing is opened or downloaded when you save.")
                    }
                }
            }
            .disabled(isSaving)
            .navigationTitle(item.existing == nil ? Text("Add Bookmark") : Text("Edit Bookmark"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if isDirty { confirmDiscard = true } else { dismiss() } }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(!canSave)
                        .accessibilityIdentifier("bookmarks.save")
                }
            }
        }
        .interactiveDismissDisabled(isDirty || isSaving)
        .alert("Bookmark Notice", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        } message: { Text("Your changes couldn’t be saved. Your draft is still here.") }
        .confirmationDialog("Discard Changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
    }

    private func save() {
        guard canSave, let url = validatedURL else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let bookmark = SoundCloudBookmark(id: item.id, title: name.isEmpty ? url.lastPathComponent : name, url: url)
        var revised = library.bookmarks
        if let index = revised.firstIndex(where: { $0.id == item.id }) {
            revised[index] = bookmark
        } else if item.existing == nil {
            revised.append(bookmark)
        } else {
            // A deleted bookmark is not recreated by a stale editor.
            saveFailed = true
            return
        }
        isSaving = true
        library.updateBookmarks(revised)
        Task {
            await library.flushPendingWrites()
            isSaving = false
            guard library.bookmarks.first(where: { $0.id == bookmark.id }) == bookmark else {
                saveFailed = true
                return
            }
            dismiss()
        }
    }
}
