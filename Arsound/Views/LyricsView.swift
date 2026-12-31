import ArsoundCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LyricsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let trackID: UUID
    @State private var showEditor = false
    @State private var document: LyricsDocument?
    @State private var readError: String?

    private var track: Track? { library.track(id: trackID) }
    private var source: String { track?.lyrics ?? "" }

    var body: some View {
        NavigationStack {
            Group {
                if let track {
                    if source.isEmpty {
                        ContentUnavailableView {
                            Label("No Lyrics", systemImage: "text.quote")
                        } description: {
                            Text("Add your own text or import a timed LRC file for this track.")
                        } actions: {
                            Button("Add Lyrics") { showEditor = true }.arsoundPrimaryAction()
                        }
                    } else if let readError {
                        ContentUnavailableView {
                            Label("Can’t Display Lyrics", systemImage: "text.badge.xmark")
                        } description: {
                            Text(verbatim: readError)
                        } actions: {
                            Button("Edit Lyrics") { showEditor = true }.arsoundPrimaryAction()
                        }
                    } else if let document {
                        if document.cues.isEmpty {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 16) {
                                    Text(verbatim: track.title).font(.headline).foregroundStyle(.secondary)
                                    Text(verbatim: document.plainText)
                                        .font(.title3)
                                        .lineSpacing(5)
                                        .textSelection(.enabled)
                                }
                                .frame(maxWidth: 620, alignment: .leading)
                                .frame(maxWidth: .infinity)
                                .padding()
                            }
                        } else {
                            TimedLyricsView(trackID: trackID, title: track.title, document: document)
                        }
                    } else {
                        ProgressView("Reading Lyrics")
                    }
                } else {
                    ContentUnavailableView("Track Unavailable", systemImage: "music.note",
                                           description: Text("This track is no longer in your library."))
                }
            }
            .navigationTitle("Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("lyrics.done")
                }
                if track != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Edit Lyrics", systemImage: "pencil") { showEditor = true }
                            .accessibilityIdentifier("lyrics.edit")
                    }
                }
            }
        }
        .task(id: source) {
            let text = source
            document = nil
            readError = nil
            guard !text.isEmpty else { return }
            do {
                let parsed = try await Task.detached(priority: .userInitiated) { try LyricsDocument(parsing: text) }.value
                guard !Task.isCancelled else { return }
                document = parsed
            } catch {
                guard !Task.isCancelled else { return }
                readError = lyricsIssue(error)
            }
        }
        .sheet(isPresented: $showEditor) {
            LyricsEditor(trackID: trackID, initial: source)
        }
    }
}

@MainActor
private struct TimedLyricsView: View {
    @EnvironmentObject private var player: PlaybackController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let trackID: UUID
    let title: String
    let document: LyricsDocument
    @State private var follow = true

    private var canSeek: Bool { player.currentTrack?.id == trackID }
    private var activeCue: LyricsDocument.Cue? {
        guard canSeek, let range = document.activeRange(at: player.position) else { return nil }
        return document.cues[range.lowerBound]
    }

    var body: some View {
        let active = activeCue
        ScrollViewReader { proxy in
            List {
                Section {
                    Text(verbatim: title).font(.headline)
                    if !canSeek {
                        Text("Play this track to follow or seek to a timed line.").foregroundStyle(.secondary)
                    }
                }
                Section("Timed Lyrics") {
                    ForEach(document.cues) { cue in
                        cueRow(cue, active: active?.milliseconds == cue.milliseconds)
                            .id(cue.id)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .safeAreaInset(edge: .top, spacing: 0) {
                if canSeek && !voiceOver {
                    // Keep the switch reachable even when follow mode scrolls a
                    // long document past its header. Never move VoiceOver focus.
                    Toggle("Follow Playback", isOn: $follow)
                        .padding(.horizontal)
                        .frame(minHeight: 44)
                        .background(.bar)
                        .accessibilityHint("Scrolls to the current timed line. Automatic scrolling is paused while VoiceOver is on.")
                }
            }
            .onChange(of: active?.id, initial: true) { _, id in
                guard !voiceOver, follow, let id else { return }
                scroll(proxy, to: id)
            }
            .onChange(of: follow) { _, enabled in
                guard enabled, !voiceOver, let id = active?.id else { return }
                scroll(proxy, to: id)
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: Int) {
        if reduceMotion { proxy.scrollTo(id, anchor: .center) }
        else { withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(id, anchor: .center) } }
    }

    @ViewBuilder private func cueRow(_ cue: LyricsDocument.Cue, active: Bool) -> some View {
        let caption = cue.text.isEmpty ? Text("Instrumental") : Text(verbatim: cue.text)
        let totalSeconds = cue.milliseconds / 1_000
        let stamp = String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
        let content = VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if active {
                    Image(systemName: "speaker.wave.2.fill").accessibilityHidden(true)
                }
                Text(verbatim: stamp).monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            caption
                .font(.body.weight(active ? .bold : .regular))
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        if canSeek {
            Button { if player.currentTrack?.id == trackID { player.seek(to: cue.time) } } label: { content }
                .buttonStyle(.plain)
                .accessibilityLabel(caption)
                .accessibilityValue(Text(verbatim: Self.spokenTime(cue.time)))
                .accessibilityHint("Seeks playback to this line.")
                .accessibilityAddTraits(active ? .isSelected : [])
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    private static let timeFormatter: DateComponentsFormatter = {
        let fmt = DateComponentsFormatter()
        fmt.unitsStyle = .full
        fmt.allowedUnits = [.hour, .minute, .second]
        fmt.zeroFormattingBehavior = .dropAll
        return fmt
    }()
    private static func spokenTime(_ seconds: TimeInterval) -> String {
        guard seconds >= 1, let text = timeFormatter.string(from: seconds.rounded(.down)), !text.isEmpty else {
            return String(localized: "0 seconds")
        }
        return text
    }
}

@MainActor
private struct LyricsEditor: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let trackID: UUID
    let initial: String
    @State private var draft: String
    @State private var picking = false
    @State private var confirmDiscard = false
    @State private var errorText: String?
    @State private var isWorking = false
    @State private var isSaving = false
    @State private var work: Task<Void, Never>?

    init(trackID: UUID, initial: String) {
        self.trackID = trackID
        self.initial = initial
        _draft = State(initialValue: initial)
    }
    private var dirty: Bool { draft != initial }
    private var editorText: Binding<String> {
        Binding(get: { draft }, set: { value in
            guard value.utf8.count <= LyricsDocument.maximumBytes else {
                errorText = lyricsIssue(LyricsDocument.ParseError.tooLarge)
                return
            }
            draft = value
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Import Text File", systemImage: "square.and.arrow.down") { picking = true }
                        .accessibilityIdentifier("lyrics.import")
                } footer: {
                    Text("Choose an LRC or TXT file up to 1 MiB. Imported text replaces this draft only; tap Save to keep it.")
                }
                Section("Lyrics Text") {
                    TextEditor(text: editorText)
                        .font(.body)
                        .frame(minHeight: 220)
                        .accessibilityLabel("Lyrics Text")
                        .accessibilityIdentifier("lyrics.text")
                }
                if isWorking { ProgressView("Reading Lyrics") }
            }
            .disabled(isWorking)
            .navigationTitle("Edit Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if dirty { confirmDiscard = true } else { dismiss() } }
                        .disabled(isSaving).disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(!dirty || isWorking)
                        .accessibilityIdentifier("lyrics.save")
                }
            }
        }
        .interactiveDismissDisabled(dirty || isSaving)
        .onDisappear { work?.cancel() }
        .fileImporter(isPresented: $picking, allowedContentTypes: LyricsFileReader.allowedTypes, allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { read(url) }
            case .failure(let error):
                if (error as NSError).domain != NSCocoaErrorDomain || (error as NSError).code != NSUserCancelledError {
                    errorText = lyricsIssue(error)
                }
            }
        }
        .confirmationDialog("Discard Changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .alert("Lyrics Notice", isPresented: Binding(
            get: { errorText != nil }, set: { if !$0 { errorText = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(verbatim: errorText ?? "") }
    }

    private func read(_ url: URL) {
        guard !isWorking else { return }
        isWorking = true
        work = Task {
            defer { isWorking = false }
            do {
                let text = try await Task.detached(priority: .userInitiated) {
                    let source = try LyricsFileReader.read(url)
                    _ = try LyricsDocument(parsing: source)
                    return source
                }.value
                guard !Task.isCancelled else { return }
                draft = text
            } catch {
                if !Task.isCancelled { errorText = lyricsIssue(error) }
            }
        }
    }

    private func save() {
        guard !isWorking, dirty else { return }
        let text = draft
        isWorking = true
        isSaving = true
        work = Task {
            defer { isWorking = false; isSaving = false }
            do {
                if !text.isEmpty {
                    _ = try await Task.detached(priority: .userInitiated) { try LyricsDocument(parsing: text) }.value
                }
                guard !Task.isCancelled else { return }
                try await library.updateLyrics(trackID: trackID, lyrics: text.isEmpty ? nil : text)
                dismiss()
            } catch {
                if !Task.isCancelled { errorText = lyricsIssue(error) }
            }
        }
    }
}

private enum LyricsFileReader {
    enum Failure: Error { case unreadable, wrongType }
    static let allowedTypes: [UTType] = [
        .plainText, UTType(filenameExtension: "lrc") ?? UTType(importedAs: "org.arsound.lrc", conformingTo: .plainText)
    ]

    /// Runs away from the main actor. Scope is balanced on success, provider
    /// failure and oversize. Size metadata is an optimization, not the limit:
    /// the actual read never consumes more than one byte above the cap.
    static func read(_ url: URL) throws -> String {
        guard url.isFileURL, ["lrc", "txt"].contains(url.pathExtension.lowercased()) else { throw Failure.wrongType }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var reading: Result<String, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &error) { file in
            reading = Result {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.unreadable }
                if let size = values.fileSize, size > LyricsDocument.maximumBytes { throw LyricsDocument.ParseError.tooLarge }
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                var bytes = Data()
                while true {
                    let remaining = LyricsDocument.maximumBytes + 1 - bytes.count
                    let chunk = try handle.read(upToCount: min(65_536, remaining)) ?? Data()
                    if chunk.isEmpty { break }
                    bytes.append(chunk)
                    guard bytes.count <= LyricsDocument.maximumBytes else { throw LyricsDocument.ParseError.tooLarge }
                }
                return try LyricsDocument.decodeFile(bytes)
            }
        }
        if let error { throw error }
        guard let reading else { throw Failure.unreadable }
        return try reading.get()
    }
}

private func lyricsIssue(_ error: Error) -> String {
    if let issue = error as? LyricsDocument.ParseError {
        switch issue {
        case .tooLarge: return String(localized: "Lyrics must be 1 MiB or smaller.")
        case .tooManyLines: return String(localized: "This file has too many lines. Choose a shorter text file.")
        case .tooManyCues: return String(localized: "This LRC file has too many timestamps.")
        case .cueTooLong: return String(localized: "A timed line is too long. Split it into shorter lines.")
        case .unsupportedEncoding: return String(localized: "Use UTF-8 text or a UTF-16 file with a byte-order mark.")
        case .unsupportedText: return String(localized: "Choose a text file, not binary data.")
        }
    }
    if let issue = error as? LyricsFileReader.Failure {
        switch issue {
        case .wrongType: return String(localized: "Choose a file ending in .lrc or .txt.")
        case .unreadable: break
        }
    }
    return String(localized: "The text file couldn’t be read. Check that it is available in Files and try again.")
}
