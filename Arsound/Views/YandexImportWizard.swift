import ArsoundCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Read a single user-selected metadata document, not a zip, directory or network resource.
/// File providers may advertise a stale or unknown fileSize, so the byte limit is enforced
/// during the actual read too. Never retain a bookmark, pathname, or raw file after import.
enum YandexTrackListFileReader {
    enum ReadError: Error { case unavailable }

    static func read(_ url: URL) throws -> [YandexTrackReference] {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else {
            throw ReadError.unavailable
        }
        let ext = url.pathExtension.lowercased()
        guard ["txt", "csv", "tsv", "json"].contains(ext) else {
            throw YandexTrackListFileError.unsupportedFormat
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        var outcome: Result<[YandexTrackReference], Error>?
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinated in
            outcome = Result {
                let info = try coordinated.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else { throw ReadError.unavailable }
                let limit = YandexTrackListFileImport.maxFileBytes
                if let size = info.fileSize, size > limit { throw YandexTrackListFileError.fileTooLarge }
                let handle = try FileHandle(forReadingFrom: coordinated)
                defer { try? handle.close() }
                var data = Data()
                if let size = info.fileSize, size > 0 { data.reserveCapacity(min(size, limit)) }
                while true {
                    let remaining = limit + 1 - data.count
                    guard remaining > 0 else { throw YandexTrackListFileError.fileTooLarge }
                    guard let next = try handle.read(upToCount: min(64 * 1024, remaining)), !next.isEmpty else { break }
                    data.append(next)
                    guard data.count <= limit else { throw YandexTrackListFileError.fileTooLarge }
                }
                return try YandexTrackListFileImport.parse(data: data, fileExtension: ext)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else { throw ReadError.unavailable }
        return try outcome.get()
    }
}

@MainActor
struct YandexImportWizard: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    private let initial: YandexPlaylistReference?
    let onComplete: () -> Void

    private enum Step: Hashable {
        case tracks
        case review(YandexPlaylistReference)
    }
    private enum Source: Equatable { case undecided, file, text }
    private enum Field: Hashable { case url, title, tracks }

    @State private var path: [Step] = []
    @State private var address: String
    @State private var title: String
    @State private var originalURL: URL?
    @State private var source = Source.undecided
    @State private var trackText = ""
    @State private var fileTracks: [YandexTrackReference] = []
    @State private var fileName: String?
    @State private var showsFilePicker = false
    @State private var readingFile = false
    @State private var readToken: UUID?
    @State private var reader: Task<Void, Never>?
    @State private var errorText: LocalizedStringKey?
    @State private var showDiscard = false
    @State private var changedLink: URL?
    @FocusState private var focus: Field?

    init(initial: YandexPlaylistReference? = nil, onComplete: @escaping () -> Void) {
        self.initial = initial
        self.onComplete = onComplete
        _path = State(initialValue: initial == nil ? [] : [.tracks])
        _address = State(initialValue: initial?.url.absoluteString ?? "")
        _title = State(initialValue: initial?.title ?? "")
        _originalURL = State(initialValue: initial?.url)
    }

    private var hasDraft: Bool {
        address != (initial?.url.absoluteString ?? "") || title != (initial?.title ?? "")
            || !trackText.isEmpty || !fileTracks.isEmpty
    }
    private var canReview: Bool {
        switch source {
        case .file: return !fileTracks.isEmpty
        case .text: return !trackText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .undecided: return false
        }
    }
    private var pickerTypes: [UTType] {
        [.plainText, .commaSeparatedText, .tabSeparatedText, .json]
    }

    var body: some View {
        NavigationStack(path: $path) {
            linkStep
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .tracks: tracksStep
                    case .review(let reference):
                        YandexImportPreview(reference: reference, onComplete: onComplete)
                    }
                }
        }
        .interactiveDismissDisabled(hasDraft || readingFile)
        .onDisappear { invalidateRead() }
        .confirmationDialog("Discard Import?", isPresented: $showDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        } message: { Text("Your original playlist and files will not change.") }
    }

    private var linkStep: some View {
        Form {
            Section {
                TextField("Public Yandex Music URL", text: $address, axis: .vertical)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .lineLimit(1...4).focused($focus, equals: .url)
                    .accessibilityIdentifier("yandex.url")
                PasteButton(supportedContentTypes: [.url, .plainText], payloadAction: pasteLink)
                .accessibilityIdentifier("yandex.pasteLink")
            } header: {
                Text("1 of 3 · Playlist link")
            } footer: {
                Text("In Yandex Music, open your playlist or album and choose Share → Copy Link. No account login is needed here.")
            }
            if let errorText { errorRow(errorText) }
            Section {
                if focus != .url { continueButton }
            } footer: {
                Text("A link identifies the original playlist. Next, add its track names to find them in online catalogs. A link alone saves a bookmark.")
            }
        }
        .navigationTitle("Import from Yandex Music")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close", action: requestClose) }
            if focus == .url { ToolbarItem(placement: .confirmationAction) { continueButton } }
        }
        .onChange(of: address) { _, _ in errorText = nil }
        .confirmationDialog("Use a Different Playlist?", isPresented: Binding(
            get: { changedLink != nil }, set: { if !$0 { changedLink = nil } }
        ), titleVisibility: .visible, presenting: changedLink) { destination in
            Button("Use New Link", role: .destructive) {
                clearMetadata()
                beginMetadata(at: destination)
            }
            Button("Keep Editing", role: .cancel) {}
        } message: { _ in Text("Selected track names belong to the previous link and will be cleared from this draft.") }
    }

    private var continueButton: some View {
        Button("Continue", action: advanceFromLink)
            .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("yandex.continue")
    }

    // Both Safari-style URL items and plain text work. Only the system PasteButton's
    // explicitly provided item is read; the app never inspects UIPasteboard itself.
    private func pasteLink(_ providers: [NSItemProvider]) {
        guard let provider = providers.first else { return }
        let previous = address
        if provider.canLoadObject(ofClass: NSURL.self) {
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                let value = (object as? URL)?.absoluteString
                Task { @MainActor in acceptPaste(value, replacing: previous) }
            }
        } else if provider.canLoadObject(ofClass: NSString.self) {
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                let value = object as? String
                Task { @MainActor in acceptPaste(value, replacing: previous) }
            }
        } else {
            errorText = "Enter a Public Yandex Music Playlist Link."
        }
    }

    private func acceptPaste(_ value: String?, replacing old: String) {
        guard path.isEmpty, address == old else { return }
        guard let value, let url = YandexPlaylistImport.canonicalURL(value) else {
            errorText = "Enter a Public Yandex Music Playlist Link."
            return
        }
        address = url.absoluteString
        focus = nil
        errorText = nil
    }

    private var tracksStep: some View {
        Form {
            Section {
                Button {
                    focus = nil
                    errorText = nil
                    showsFilePicker = true
                } label: {
                    Label(fileName == nil ? LocalizedStringKey("Choose Track List File") : LocalizedStringKey("Choose Another File"),
                          systemImage: "doc.badge.plus")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .disabled(readingFile).accessibilityIdentifier("yandex.file")
                Button {
                    source = .text
                    errorText = nil
                    focus = .tracks
                } label: { Label("Paste Track Names", systemImage: "text.alignleft") }
                .disabled(readingFile).accessibilityIdentifier("yandex.pasteMode")
            } header: {
                Text("2 of 3 · Track names")
            } footer: {
                Text("Choose one metadata file, or paste one artist — title per line. You don’t need downloaded songs to search providers.")
            }
            if readingFile {
                Section { ProgressView("Reading track list…").accessibilityIdentifier("yandex.reading") }
            } else if source == .file, let fileName {
                Section("Selected File") {
                    Text(verbatim: fileName).fixedSize(horizontal: false, vertical: true)
                    LabeledContent("Track Names", value: fileTracks.count.formatted())
                }
            } else if source == .text {
                Section {
                    TextEditor(text: $trackText)
                        .frame(minHeight: 100).focused($focus, equals: .tracks)
                        .accessibilityLabel("Track Names")
                        .accessibilityIdentifier("yandex.tracks")
                } header: { Text("Artist — Title") }
            }
            if let errorText { errorRow(errorText) }
            Section("Playlist Name") {
                TextField("Playlist Name", text: $title)
                    .focused($focus, equals: .title).accessibilityIdentifier("yandex.name")
            }
            Section {
                if canReview {
                    Button("Preview Import") { preview(linkOnly: false) }
                        .disabled(readingFile).accessibilityIdentifier("yandex.preview")
                } else {
                    Button("Continue With Link Only") { preview(linkOnly: true) }
                        .disabled(readingFile || (source == .text && !trackText.isEmpty))
                        .accessibilityIdentifier("yandex.linkOnly")
                }
            }
            helpSection
        }
        .navigationTitle("Add Track Names")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Preview") { preview(linkOnly: false) }
                    .disabled(!canReview || readingFile)
                    .accessibilityIdentifier("yandex.previewToolbar")
            }
        }
        .onChange(of: trackText) { _, _ in errorText = nil }
        .onChange(of: title) { _, _ in errorText = nil }
        .onDisappear { focus = nil; invalidateRead() }
        .fileImporter(isPresented: $showsFilePicker, allowedContentTypes: pickerTypes,
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { loadFile(url) }
            case .failure(let error):
                let ns = error as NSError
                if ns.domain != NSCocoaErrorDomain || ns.code != NSUserCancelledError {
                    errorText = "Couldn’t read this file. Select a downloaded track-list document in Files."
                }
            }
        }
    }

    private var helpSection: some View {
        Section {
            DisclosureGroup("Which file should I choose?") {
                Text("TXT: one artist — title per line. CSV or TSV: a header row with artist and title columns. JSON: an array of track objects with artist and title strings.")
                Text("In Yandex ID, request data for Music only. Unpack the archive yourself and choose a compatible track-list file. Do not share the archive or its password. A list of likes may not be included.")
                Link("Yandex’s Data Export Guide", destination: URL(string: "https://yandex.ru/support/id/ru/data#download-data")!)
            }
        }
    }

    private func errorRow(_ message: LocalizedStringKey) -> some View {
        Section { Label(message, systemImage: "exclamationmark.circle").accessibilityIdentifier("yandex.error") }
    }

    private func requestClose() {
        if hasDraft { showDiscard = true } else { dismiss() }
    }

    private func advanceFromLink() {
        focus = nil
        guard let url = YandexPlaylistImport.canonicalURL(address) else {
            errorText = "Enter a Public Yandex Music Playlist Link."
            return
        }
        if let originalURL, originalURL != url, !trackText.isEmpty || !fileTracks.isEmpty {
            changedLink = url
        } else {
            beginMetadata(at: url)
        }
    }

    private func beginMetadata(at url: URL) {
        let changed = originalURL != url
        originalURL = url
        address = url.absoluteString
        if changed || title.isEmpty {
            title = library.yandexReferences.first(where: { $0.url == url })?.title
                ?? (url.lastPathComponent.hasPrefix("lk.") ? String(localized: "Liked Tracks") : String(localized: "Yandex Music Playlist"))
        }
        errorText = nil
        path.append(.tracks)
    }

    private func clearMetadata() {
        invalidateRead()
        fileTracks = []; fileName = nil; trackText = ""; source = .undecided
    }

    private func invalidateRead() {
        readToken = nil
        reader?.cancel()
        reader = nil
        readingFile = false
    }

    private func loadFile(_ url: URL) {
        invalidateRead()
        let token = UUID()
        readToken = token; readingFile = true; errorText = nil
        reader = Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try YandexTrackListFileReader.read(url) }
            }.value
            guard !Task.isCancelled, readToken == token else { return }
            readingFile = false; readToken = nil; reader = nil
            switch result {
            case .success(let tracks):
                fileTracks = tracks; fileName = url.lastPathComponent; source = .file
                preview(linkOnly: false)
            case .failure(let error):
                errorText = yandexFileMessage(error)
            }
        }
    }

    private func preview(linkOnly: Bool) {
        focus = nil
        do {
            let reference: YandexPlaylistReference
            if linkOnly {
                reference = try YandexPlaylistImport.makeReference(title: title, urlText: address, tracks: [])
            } else if source == .file && !fileTracks.isEmpty {
                reference = try YandexPlaylistImport.makeReference(title: title, urlText: address, tracks: fileTracks)
            } else {
                let ref = try YandexPlaylistImport.makeReference(title: title, urlText: address, trackText: trackText)
                guard !ref.tracks.isEmpty else { throw YandexTrackListFileError.empty }
                reference = ref
            }
            errorText = nil
            path.append(.review(reference))
        } catch {
            errorText = error is YandexTrackListFileError ? yandexFileMessage(error) : yandexImportMessage(error)
        }
    }
}

private func yandexFileMessage(_ error: Error) -> LocalizedStringKey {
    guard let issue = error as? YandexTrackListFileError else {
        return "Couldn’t read this file. Select a downloaded track-list document in Files."
    }
    switch issue {
    case .unsupportedFormat: return "Choose a TXT, CSV, TSV or JSON track list, not an archive."
    case .fileTooLarge: return "Choose a file no larger than 2 MiB."
    case .invalidEncoding: return "Save the track list as UTF-8 and try again."
    case .empty: return "This list contains no track names."
    case .invalidHeader: return "The header must identify one artist column and one title column."
    case .malformedRow(let row): return "Check Artist and Title on Line \(row)."
    case .invalidJSON: return "This JSON is not a supported track list. Use artist and title fields or export as CSV."
    case .tooManyTracks: return "Import at most 1,000 track names at a time."
    case .metadataTooLarge: return "The Track List Is Too Large."
    }
}
