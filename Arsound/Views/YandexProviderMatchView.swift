import ArsoundCore
import SwiftUI

/// The imported rows are names, not local tracks. A confirmed match saves only a
/// user-selected bookmark to a canonical provider page; it never creates playable media.
private func providerText(_ key: LocalizedStringKey) -> Text {
    Text(key, tableName: "ProviderMatch")
}

@MainActor
struct YandexProviderMatchView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var providerSession: ProviderSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    let reference: YandexPlaylistReference
    let onComplete: () -> Void

    @State private var mode: YandexProviderMode = .automatic
    @State private var editingClientID = false
    @State private var showSetup = false
    @FocusState private var focusedClient: Bool

    @State private var initialized = false
    @State private var comparingSavedPlaylist = false
    @State private var checkUnlinkedOnly = false
    @State private var hasStarted = false
    @State private var running = false
    @State private var saving = false
    @State private var nextIndex = 0
    @State private var stopReason: YandexProviderStopReason?
    @State private var hasError = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var rows: [Int: YandexProviderMatchRow] = [:]
    @State private var original: [YandexTrackReference: YandexProviderBookmark] = [:]
    @State private var chosen: [YandexTrackReference: YandexProviderBookmark] = [:]
    @State private var choice: Choice?
    @State private var confirmRestart = false
    @State private var confirmExit = false
    @State private var saveFailed = false

    private struct Choice: Identifiable {
        let id: Int
        let input: YandexTrackReference
        let options: [YandexProviderBookmark]
    }

    private enum GroupKind { case exact, ambiguous, missing, unavailable }
    private var matchingTracks: [YandexTrackReference] {
        checkUnlinkedOnly ? reference.tracks.filter { original[$0] == nil } : reference.tracks
    }
    private var count: Int { matchingTracks.count }
    private var client: String { providerSession.jamendoClientID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var clientIsValid: Bool {
        !client.isEmpty && client.utf8.count <= 128 && client.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
    private var canStart: Bool {
        !running && !saving && (1...YandexPlaylistImport.maxTracks).contains(count)
            && (mode == .audius || (mode == .automatic && client.isEmpty) || clientIsValid)
    }
    private var dirty: Bool { hasStarted && !rows.isEmpty }
    private var reviewed: [YandexProviderSelection] {
        reference.tracks.compactMap { input in
            guard let bookmark = chosen[input], bookmark.isValid(for: input) else { return nil }
            return YandexProviderSelection(input: input, bookmark: bookmark)
        }
    }

    var body: some View {
        List {
            if reference.tracks.isEmpty {
                Section {
                    Label { providerText("No track names to match") } icon: { Image(systemName: "text.badge.plus") }
                } footer: {
                    providerText("Return to the import and choose a names file or paste artist and title rows. A link alone is a bookmark.")
                }
            } else if hasStarted {
                activitySection
                if !running { saveSection }
                matchSections
            } else if !original.isEmpty && !comparingSavedPlaylist {
                Section {
                    LabeledContent { Text(verbatim: original.count.formatted()) } label: { providerText("Provider links") }
                    if original.count < reference.tracks.count {
                        Button {
                            checkUnlinkedOnly = true
                            comparingSavedPlaylist = true
                        } label: { providerText("Find links for remaining tracks") }
                        .accessibilityIdentifier("provider.match.unlinked")
                    }
                    Button {
                        checkUnlinkedOnly = false
                        comparingSavedPlaylist = true
                    } label: { providerText("Compare with a catalog again") }
                        .accessibilityIdentifier("provider.match.recheck")
                } header: { Text(verbatim: reference.title) }
                savedSection
            } else {
                sourceSection
                if mode != .audius { clientSection }
                startSection
            }
        }
        .navigationTitle(providerText("Match with a provider"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { restoreOnce() }
        .onDisappear { pause() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { pause() } }
        .onChange(of: mode) { _, selectedMode in
            if selectedMode == .jamendo && !clientIsValid { showSetup = true }
        }
        .onChange(of: focusedClient) { _, isFocused in if !isFocused { editingClientID = false } }
        .interactiveDismissDisabled(running || saving || dirty)
        .navigationBarBackButtonHidden(saving || running || dirty)
        .toolbar {
            if !saving && (running || dirty) {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        pause()
                        if dirty { confirmExit = true } else { dismiss() }
                    } label: { Label { providerText("Back") } icon: { Image(systemName: "chevron.backward") } }
                }
            }
        }
        .confirmationDialog(String(localized: "Discard this comparison?", table: "ProviderMatch"), isPresented: $confirmExit,
                            titleVisibility: .visible) {
            Button(role: .destructive) { dismiss() } label: { providerText("Discard comparison") }
            Button(role: .cancel) {} label: { providerText("Keep reviewing") }
        } message: { providerText("Saved links stay unchanged. Only unsaved results will be lost.") }
        .confirmationDialog(String(localized: "Change catalog and start over?", table: "ProviderMatch"), isPresented: $confirmRestart,
                            titleVisibility: .visible) {
            Button(role: .destructive) { resetDraft() } label: { providerText("Change catalog") }
            Button(role: .cancel) {} label: { providerText("Keep reviewing") }
        } message: { providerText("Saved links stay unchanged. Only unsaved results will be lost.") }
        .sheet(item: $choice) { selection in choiceSheet(selection) }
        .alert(String(localized: "Couldn’t save provider links", table: "ProviderMatch"), isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        } message: { providerText("Your results are still here. Try saving again.") }
    }

    private var sourceSection: some View {
        Section {
            Picker(selection: $mode) {
                providerText("Automatic").tag(YandexProviderMode.automatic)
                Text(verbatim: "Jamendo").tag(YandexProviderMode.jamendo)
                Text(verbatim: "Audius").tag(YandexProviderMode.audius)
            } label: { providerText("Catalog") }
            .accessibilityIdentifier("provider.match.mode")
            LabeledContent { Text(verbatim: count.formatted()) } label: {
                if checkUnlinkedOnly { providerText("Track names without a link") }
                else { providerText("Imported track names") }
            }
        } header: { Text(verbatim: reference.title) }
    }

    private var clientSection: some View {
        Section {
            Button {
                showSetup.toggle()
                if !showSetup { focusedClient = false; editingClientID = false }
            } label: {
                HStack {
                    providerText("Jamendo setup")
                    Spacer()
                    Image(systemName: showSetup ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold)).accessibilityHidden(true)
                }.frame(minHeight: 44)
            }
            .accessibilityValue(showSetup ? providerText("Expanded") : providerText("Collapsed"))
            .accessibilityIdentifier("provider.match.setup")
            if showSetup {
                if editingClientID || client.isEmpty || focusedClient {
                    TextField(String(localized: "Developer Client ID"), text: $providerSession.jamendoClientID)
                        .accessibilityLabel(providerText("Jamendo Client ID"))
                        .keyboardType(.asciiCapable).textContentType(nil).autocorrectionDisabled()
                        .textInputAutocapitalization(.never).focused($focusedClient).submitLabel(.done)
                        .onSubmit { focusedClient = false; editingClientID = false }
                        .accessibilityIdentifier("provider.match.clientID")
                } else {
                    LabeledContent { providerText("Configured") } label: { providerText("Jamendo Client ID") }
                    Button {
                        editingClientID = true
                        focusedClient = true
                    } label: { providerText("Edit Client ID") }
                }
                if !client.isEmpty && !clientIsValid {
                    providerText("Use the registered ID from Jamendo’s developer portal.")
                        .foregroundStyle(.secondary)
                }
                if let url = URL(string: "https://devportal.jamendo.com/") {
                    Link(destination: url) { providerText("Jamendo developer portal") }
                }
            }
        } footer: {
            if mode == .jamendo {
                providerText("A registered Jamendo Client ID is required. It’s shared with Search for this app session and is never saved with your playlist.")
            } else if !clientIsValid {
                providerText("Without a Jamendo Client ID, Automatic searches Audius only. An unavailable catalog does not mean your songs are missing.")
            } else {
                providerText("Automatic checks Jamendo first and may try Audius. Your Jamendo ID is never sent to Audius.")
            }
        }
    }

    private var startSection: some View {
        Section {
            Button { startOrResume() } label: {
                Label { providerText("Match all tracks") } icon: { Image(systemName: "magnifyingglass") }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .arsoundPrimaryAction()
            .disabled(!canStart)
            .accessibilityIdentifier("provider.match.start")
        } header: {
            providerText("Online comparison")
        } footer: {
            providerText("When you tap Match, Crossound sends each artist and title to the selected catalogs. Jamendo also receives its Client ID if configured. Your listening history, local files and Yandex link stay private. No audio is downloaded.")
        }
    }

    private var savedSection: some View {
        Section {
            ForEach(reference.tracks) { input in
                if let saved = original[input], saved.isValid(for: input) {
                    pageLink(saved, input: input, prefix: "provider.match.saved.")
                }
            }
        } header: { providerText("Saved provider links") }
        footer: { providerText("These links are stored on this device. Opening one takes you to the provider’s official page.") }
    }

    private var activitySection: some View {
        Section {
            LabeledContent { Text(verbatim: "\(min(nextIndex, count))/\(count)") }
                label: { providerText("Track names checked") }
                .accessibilityIdentifier("provider.match.count")
            if running {
                ProgressView(value: Double(min(nextIndex, count)), total: Double(max(1, count)))
                    .accessibilityLabel(providerText("Catalog comparison progress"))
                Button { pause() } label: { providerText("Pause comparison") }
                    .accessibilityIdentifier("provider.match.cancel")
            } else {
                if let reason = stopReason {
                    switch reason {
                    case .denied: providerText("The provider denied access. That is not a missing track.")
                    case .rateLimited: providerText("The provider asked for a pause. Try again later; no automatic retries will be made.")
                    case .unavailable: providerText("The provider could not be reached. Your checked tracks are kept here.")
                    }
                } else if hasError {
                    providerText("The comparison could not continue. Check the catalog setup, then try again.")
                } else if nextIndex < count {
                    providerText("Comparison paused. Your checked tracks are kept here.")
                }
                if nextIndex < count {
                    Button { startOrResume() } label: { providerText("Resume comparison") }
                        .disabled(!canStart)
                        .accessibilityIdentifier("provider.match.continue")
                }
                Button {
                    if dirty { confirmRestart = true } else { resetDraft() }
                } label: { providerText("Change catalog") }
                .disabled(saving)
            }
        } header: { providerText("Comparison progress") }
    }

    private var saveSection: some View {
        Section {
            LabeledContent { Text(verbatim: reviewed.count.formatted()) }
                label: { providerText("Provider links selected") }
            Button { save() } label: {
                if saving { ProgressView() }
                else if reviewed.isEmpty { providerText("Save track names only") }
                else { providerText("Save provider playlist") }
            }
            .disabled(saving || rows.isEmpty)
            .accessibilityIdentifier("provider.match.save")
        } footer: {
            if nextIndex < count {
                providerText("Some tracks haven’t been checked. Resume to check the rest, or save just the links selected so far.")
            } else {
                providerText("Save keeps the imported names and your selected provider links. Unmatched songs stay listed; nothing is added to Downloads.")
            }
        }
    }

    @ViewBuilder private var matchSections: some View {
        resultSection(kind: .exact, title: "Exact matches")
        resultSection(kind: .ambiguous, title: "Choose a recording")
        resultSection(kind: .missing, title: "No exact matches returned")
        resultSection(kind: .unavailable, title: "Not fully checked")
    }

    @ViewBuilder private func resultSection(kind: GroupKind, title: LocalizedStringKey) -> some View {
        let indices = rows.keys.sorted().filter { index in
            guard let row = rows[index] else { return false }
            switch (kind, row.status) {
            case (.exact, .exact(_)), (.ambiguous, .ambiguous(_)), (.missing, .notFound): return true
            case (.unavailable, .incomplete), (.unavailable, .unavailable), (.unavailable, .denied),
                 (.unavailable, .rateLimited), (.unavailable, .invalidQuery): return true
            default: return false
            }
        }
        if !indices.isEmpty {
            Section {
                ForEach(indices, id: \.self) { index in
                    if let row = rows[index] { resultRow(row, index: index) }
                }
            } header: {
                HStack { providerText(title); Spacer(); Text(verbatim: indices.count.formatted()) }
                    .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private func resultRow(_ row: YandexProviderMatchRow, index: Int) -> some View {
        switch row.status {
        case .exact(let item):
            if item.isValid(for: row.input) {
                HStack(alignment: .center) {
                    pageLink(item, input: row.input, prefix: "provider.match.exact.")
                    // A distinct action from opening the provider: text equality is not a
                    // guarantee this is the recording the listener wanted.
                    if original[row.input] == nil {
                        let selected = chosen[row.input] != nil
                        Button {
                            chosen[row.input] = selected ? nil : item
                        } label: {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.borderless).disabled(running || saving)
                        .accessibilityLabel(selected ? providerText("Exclude this recording") : providerText("Include this recording"))
                        .accessibilityValue(Text(verbatim: row.input.title))
                        .accessibilityIdentifier("provider.match.include." + item.id)
                    }
                }
            }
        case .ambiguous(let options):
            Button { choice = Choice(id: index, input: row.input, options: options) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    trackTitle(row.input)
                    if let picked = chosen[row.input] {
                        if picked.remoteID.isEmpty {
                            Label { Text(verbatim: picked.source.name) } icon: { Image(systemName: "bookmark") }
                                .font(.subheadline)
                        } else {
                            Text(verbatim: "\(picked.source.name) · \(picked.remoteID)").font(.subheadline)
                        }
                    } else { providerText("Review exact candidates").font(.subheadline) }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .disabled(running || saving)
            .accessibilityIdentifier("provider.match.ambiguous.\(index)")
        case .notFound:
            VStack(alignment: .leading, spacing: 5) {
                trackTitle(row.input)
                keptLinkNote(for: row.input)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("provider.match.missing.\(index)")
        case .incomplete, .unavailable, .denied, .rateLimited, .invalidQuery:
            VStack(alignment: .leading, spacing: 5) {
                trackTitle(row.input)
                issueText(row).font(.subheadline).foregroundStyle(.secondary)
                keptLinkNote(for: row.input)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("provider.match.issue.\(index)")
        }
    }

    @ViewBuilder private func keptLinkNote(for input: YandexTrackReference) -> some View {
        if original[input] != nil {
            Label { providerText("The previously saved link is kept") } icon: { Image(systemName: "bookmark") }
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func issueText(_ row: YandexProviderMatchRow) -> Text {
        switch row.status {
        case .incomplete: return providerText("No exact result in the available catalog; another catalog did not answer.")
        case .denied: return providerText("Access denied")
        case .rateLimited: return providerText("Rate limited")
        case .invalidQuery: return providerText("Name too long for a catalog search")
        default: return providerText("Catalog unavailable")
        }
    }

    private func trackTitle(_ input: YandexTrackReference) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: input.title).font(.body.weight(.medium)).foregroundStyle(.primary)
            Text(verbatim: input.artist).font(.subheadline).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func pageLink(_ bookmark: YandexProviderBookmark, input: YandexTrackReference,
                          prefix: String) -> some View {
        ProviderListeningLink(source: bookmark.source, pageURL: bookmark.pageURL, title: input.title) {
            VStack(alignment: .leading, spacing: 4) {
                trackTitle(input)
                Label { Text(verbatim: bookmark.source.name) } icon: {
                    Image(systemName: "arrow.up.right.square").accessibilityHidden(true)
                }.font(.subheadline)
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .accessibilityHint(providerText("Shows listening options on the provider’s official page."))
        .accessibilityIdentifier(prefix + bookmark.id)
    }

    private func choiceSheet(_ selection: Choice) -> some View {
        NavigationStack {
            List {
                Section {
                    trackTitle(selection.input)
                } footer: { providerText("These recordings have the same artist and title. Open a provider page to check the recording, then choose its ID.") }
                ForEach(selection.options.filter { $0.isValid(for: selection.input) }, id: \.id) { candidate in
                    Section {
                        Button {
                            chosen[selection.input] = candidate
                            choice = nil
                        } label: {
                            HStack {
                                providerText("Choose this recording")
                                Spacer()
                                if let saved = chosen[selection.input], saved.source == candidate.source,
                                   saved.pageURL == candidate.pageURL {
                                    Image(systemName: "checkmark").accessibilityLabel(providerText("Selected"))
                                }
                            }.frame(minHeight: 44)
                        }.accessibilityIdentifier("provider.match.choose." + candidate.id)
                        Link(destination: candidate.pageURL) {
                            Label { providerText("Open provider page") } icon: { Image(systemName: "arrow.up.right.square") }
                        }.accessibilityIdentifier("provider.match.inspect." + candidate.id)
                    } header: { Text(verbatim: "\(candidate.source.name) · \(candidate.remoteID)") }
                }
                Section {
                    Button {
                        // Skipping new candidates must not erase a previously saved link.
                        chosen[selection.input] = original[selection.input]
                        choice = nil
                    } label: {
                        if original[selection.input] != nil { providerText("Keep saved link") }
                        else { providerText("Skip this track") }
                    }
                    .accessibilityIdentifier("provider.match.skip")
                }
            }
            .navigationTitle(providerText("Choose a recording")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { choice = nil } } }
        }
    }

    private func restoreOnce() {
        guard !initialized else { return }
        initialized = true
        var restored: [YandexTrackReference: YandexProviderBookmark] = [:]
        if let mapping = library.yandexProviderMapping(for: reference) {
            for pair in mapping.selections where pair.bookmark.isValid(for: pair.input) {
                restored[pair.input] = pair.bookmark
            }
        }
        original = restored
        chosen = restored
    }

    private func resetDraft() {
        pause()
        nextIndex = 0
        hasStarted = false
        comparingSavedPlaylist = true
        hasError = false
        rows.removeAll()
        stopReason = nil
        chosen = original
    }

    /// The caller initiates a foreground-only run covering the whole list. The matcher
    /// internally paces independent catalogs; no retry is made at a provider stop.
    private func startOrResume() {
        guard canStart, nextIndex < count else { return }
        focusedClient = false
        editingClientID = false
        let token = UUID(), start = nextIndex, tracks = matchingTracks, selectedMode = mode
        let indexByInput = Dictionary(tracks.enumerated().map { ($0.element, $0.offset) },
                                      uniquingKeysWith: { first, _ in first })
        let matcher = YandexProviderMatcher(jamendoClientID: client, http: discoveryHTTP())
        generation = token
        running = true
        hasStarted = true
        stopReason = nil
        hasError = false
        job = Task { @MainActor in
            defer { if generation == token { running = false; job = nil } }
            var cursor = start
            do {
                while cursor < tracks.count {
                    try Task.checkCancellation()
                    let batch = try await matcher.match(tracks, startingAt: cursor, mode: selectedMode,
                        onRow: { row in
                            await MainActor.run {
                                guard generation == token, let index = indexByInput[row.input] else { return }
                                accept(row, at: index)
                            }
                        })
                    try Task.checkCancellation()
                    guard generation == token else { return }
                    nextIndex = batch.nextIndex
                    if let reason = batch.stopReason { stopReason = reason; return }
                    // A malformed adapter must not busy-loop or claim entries were checked.
                    guard batch.nextIndex > cursor else { hasError = true; return }
                    cursor = batch.nextIndex
                }
            } catch {
                guard !Task.isCancelled, generation == token else { return }
                hasError = true // no URLs, account IDs, response messages, or private input in errors
            }
        }
    }

    private func accept(_ row: YandexProviderMatchRow, at index: Int) {
        rows[index] = row
        switch row.status {
        case .exact(let bookmark):
            if bookmark.isValid(for: row.input) { chosen[row.input] = bookmark }
        case .ambiguous(let candidates):
            // Keep a saved link if a new provider reports several candidates. Do
            // not automatically choose the first candidate or delete the old link.
            if let old = chosen[row.input], !candidates.contains(old) {
                chosen[row.input] = original[row.input]
            }
        default: break // transport failures must not erase a previously saved link
        }
        switch row.status {
        case .unavailable, .denied, .rateLimited: nextIndex = index
        default: nextIndex = index + 1
        }
    }

    private func pause() {
        guard running || job != nil else { return }
        generation = UUID()
        job?.cancel()
        job = nil
        running = false
    }

    private func save() {
        guard !running, !saving, !rows.isEmpty else { return }
        let selections = reviewed
        let mapping = YandexProviderPlaylistMapping(referenceID: reference.id, selections: selections)
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                if selections.isEmpty {
                    try await library.saveYandexReference(reference)
                } else {
                    // Persist the reviewed subset atomically with the source metadata.
                    try await library.saveYandexProviderMatches(reference: reference, mapping: mapping)
                }
                onComplete()
            } catch { saveFailed = true }
        }
    }
}
