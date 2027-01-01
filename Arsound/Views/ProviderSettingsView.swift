import ArsoundCore
import Foundation
import Security
import SwiftUI

/// A developer identifier is confidential application configuration, not a user account token.
/// Store it only on this device after an explicit successful connection check; never in a
/// playlist, defaults, source code, a release artifact or iCloud Keychain.
struct ProviderCredentialStore {
    let service: String
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "jamendo-client-id",
         kSecAttrSynchronizable as String: false]
    }

    enum StoreError: Error { case unavailable, invalidID }

    static func canonicalID(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 128,
              value.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return value
    }

    func read() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8), let canonical = Self.canonicalID(value) else {
            throw StoreError.unavailable
        }
        return canonical
    }

    func write(_ value: String) throws {
        guard let value = Self.canonicalID(value) else { throw StoreError.invalidID }
        let data = Data(value.utf8)
        let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw StoreError.unavailable }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw StoreError.unavailable }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StoreError.unavailable }
    }
}

@MainActor
struct ProviderConnectionLink: View {
    @EnvironmentObject private var providerSession: ProviderSession
    var jamendoOnly = false
    var body: some View {
        NavigationLink {
            ProviderSettingsView()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(jamendoOnly ? LocalizedStringKey("Jamendo Connection") : "Music Providers")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Text(providerSession.connectionTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 44, alignment: .leading)
        }
    }
}

/// One setup route, reachable from Search, Settings and the import matcher. No secrets
/// or saved identifier values appear in titles, status messages, screenshots or logs.
@MainActor
struct ProviderSettingsView: View {
    @EnvironmentObject private var providerSession: ProviderSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ""
    @State private var editing = false
    @State private var checking = false
    @State private var result: LocalizedStringKey?
    @State private var task: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var confirmRemove = false
    @FocusState private var focused: Bool
    private var configured: Bool { ProviderCredentialStore.canonicalID(providerSession.jamendoClientID) != nil }

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    Text(providerSession.connectionTitle).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("providers.jamendo.status")
                if !configured || editing {
                    SecureField("Developer Client ID", text: $draft)
                        .keyboardType(.asciiCapable).textContentType(nil)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .focused($focused)
                        .accessibilityIdentifier("providers.clientID")
                    Text("Paste the Client ID from Jamendo’s developer dashboard, not the Client Secret.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("Check and Save", systemImage: "checkmark.shield") {
                        if let value = ProviderCredentialStore.canonicalID(draft) { check(value, save: true) }
                    }
                    .disabled(checking || ProviderCredentialStore.canonicalID(draft) == nil)
                    .accessibilityIdentifier("providers.checkSave")
                    if configured {
                        Button("Cancel Edit") { editing = false; draft = ""; result = nil; focused = false }
                            .disabled(checking)
                    }
                } else {
                    Button("Check Connection", systemImage: "arrow.clockwise") {
                        check(providerSession.jamendoClientID, save: false)
                    }
                    .disabled(checking)
                    .accessibilityIdentifier("providers.check")
                    Button("Change Client ID") { editing = true; draft = ""; result = nil }
                        .disabled(checking)
                        .accessibilityIdentifier("providers.change")
                    Button("Remove Connection", role: .destructive) { confirmRemove = true }
                        .disabled(checking)
                        .accessibilityIdentifier("providers.remove")
                }
                if checking {
                    ProgressView("Checking Jamendo…").accessibilityIdentifier("providers.checking")
                    Button("Cancel Lookup", role: .cancel) { cancel() }
                } else if let result {
                    Label(result, systemImage: "info.circle")
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("providers.result")
                }
                if providerSession.storageUnavailable {
                    Label("Couldn’t Access Secure Storage.", systemImage: "exclamationmark.circle")
                        .accessibilityIdentifier("providers.storageError")
                }
                Link("Get a Jamendo Client ID", destination: URL(string: "https://devportal.jamendo.com/")!)
            } header: {
                Text("Jamendo")
            } footer: {
                Text("Read-only access is enough. Checking sends one catalog request to Jamendo. A verified ID is stored in this device’s Keychain and never included in the app or your playlists.")
            }
            Section("Other Providers") {
                LabeledContent("Audius", value: String(localized: "No Account Needed"))
                LabeledContent("ListenBrainz", value: String(localized: "Recommendations Only"))
                LabeledContent("Yandex Music", value: String(localized: "Playlist Import"))
                LabeledContent("SoundCloud", value: String(localized: "Links Only"))
                LabeledContent("Openverse", value: String(localized: "No Account Needed"))
                LabeledContent("Radio Browser", value: String(localized: "Station Directory"))
                NavigationLink("More Music Services") { AdditionalServiceDirectoryView() }
            }
            Section {
                Text("Online search uses available public catalogs. They may not contain the recording you want. Listening opens the selected provider’s official page; imported audio plays in Crossound.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Music Providers")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { cancel(); draft = "" }
        .onChange(of: scenePhase) { _, phase in if phase != .active { cancel() } }
        .confirmationDialog("Remove Jamendo Connection?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Connection", role: .destructive) {
                do { try providerSession.removeID(); editing = false; draft = ""; result = nil }
                catch { result = "Couldn’t Access Secure Storage." }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your saved playlists and provider links stay unchanged.") }
    }

    private func cancel() {
        generation = UUID()
        task?.cancel(); task = nil; checking = false
    }

    private func check(_ input: String, save: Bool) {
        guard !checking, let value = ProviderCredentialStore.canonicalID(input) else { return }
        focused = false
        result = nil
        checking = true
        let token = UUID()
        generation = token
        // Explicit foreground-only metadata request. No audio or account credentials.
        task = Task { @MainActor in
            defer { if generation == token { checking = false; task = nil } }
            do {
                let rows = try await JamendoCatalog(clientID: value, http: discoveryHTTP()).trending()
                try Task.checkCancellation()
                guard generation == token else { return }
                if save {
                    try providerSession.saveVerifiedID(value, count: rows.count)
                    editing = false
                    draft = ""
                } else {
                    providerSession.markVerified(value, count: rows.count)
                }
                result = "Jamendo responded successfully: \(rows.count) tracks."
            } catch {
                guard !Task.isCancelled, generation == token else { return }
                if !save { providerSession.markUnchecked(value) }
                if error is ProviderCredentialStore.StoreError {
                    result = "Couldn’t Access Secure Storage."
                } else {
                    result = jamendoConnectionError(error)
                }
            }
        }
    }
}

func jamendoConnectionError(_ error: Error) -> LocalizedStringKey {
    if let issue = error as? JamendoCatalogError {
        switch issue {
        case .missingClientID, .invalidClientID, .providerRejected(code: 5):
            return "Jamendo Did Not Accept This Client ID."
        case .providerRejected(code: 6):
            return "Too Many Requests. Try Again Later."
        case .providerRejected(code: 11):
            return "Jamendo Has Suspended This Application."
        case .providerRejected:
            return "Jamendo Rejected the Request. Check the Developer Dashboard."
        default:
            return "Jamendo Returned an Unreadable Response."
        }
    }
    if let transport = error as? CatalogHTTPError {
        switch transport {
        case .rateLimited: return "Too Many Requests. Try Again Later."
        case .status(401), .status(403), .status(451): return "Provider Denied Access. Try Another Catalog."
        case .invalidResponse, .excessiveResponse: return "Jamendo Returned an Unreadable Response."
        default: break
        }
    }
    return "Couldn’t Connect to Jamendo. Check Your Internet Connection."
}
