import ArsoundCore
import Foundation
import SwiftUI
import UIKit

@main
@MainActor
struct ArsoundApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var library: LibraryStore
    @StateObject private var player: PlaybackController
    @StateObject private var startup: AppStartup
    private let preferences: UserDefaults

    init() {
        let configuration = ArsoundLaunchConfiguration()
        let store = LibraryStore(repository: LibraryRepository(root: configuration.root))
        preferences = configuration.preferences
        _library = StateObject(wrappedValue: store)
        _player = StateObject(wrappedValue: PlaybackController(store: store))
        _startup = StateObject(wrappedValue: AppStartup(configuration: configuration))
    }

    var body: some Scene {
        WindowGroup {
            RootView(library: library, player: player, startup: startup)
                .environmentObject(library)
                .environmentObject(player)
                .defaultAppStorage(preferences)
                .tint(Color("AccentColor"))
        }
        .onChange(of: scenePhase) { _, phase in
            // Scene-level phase is aggregate: backgrounding one iPad window must not
            // reinitialize, stop, or pause audio in a different visible window.
            guard phase == .background, startup.phase == .ready else { return }
            player.checkpoint()
            // Give the last atomic write a chance to finish if iOS suspends the
            // process. No audio session is started merely to persist a position.
            startup.finishPendingWrites(in: library)
        }
    }
}

@MainActor
final class AppStartup: ObservableObject {
    enum Phase: Equatable {
        case idle, loading, ready, unavailable(String)
    }

    @Published private(set) var phase: Phase = .idle
    private let configuration: ArsoundLaunchConfiguration
    private var prepared = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var backgroundGeneration = UUID()

    init(configuration: ArsoundLaunchConfiguration) {
        self.configuration = configuration
    }

    /// There is one startup gate for all windows. A corrupt library has a retry
    /// screen; it must never be treated as an empty successful first launch.
    func open(library: LibraryStore, player: PlaybackController, retry: Bool = false) async {
        switch phase {
        case .idle: break
        case .unavailable where retry: break
        default: return
        }
        phase = .loading
        do {
            if !prepared {
                try configuration.prepare()
                prepared = true
            }
            await library.load()
            guard library.hasLoaded else {
                phase = .unavailable(library.error ?? String(localized: "Your library could not be opened."))
                return
            }
            #if DEBUG
            try await configuration.seedIfRequested(library: library)
            #endif
            player.restore() // Restore queue and position, not playback.
            phase = .ready
        } catch {
            phase = .unavailable(error.localizedDescription)
        }
    }

    func finishPendingWrites(in library: LibraryStore) {
        // A second transition can happen before the first write has finished.
        // End only the token we created; an old completion must not end a newer task.
        endBackgroundTask()
        let generation = UUID()
        backgroundGeneration = generation
        let application = UIApplication.shared
        let token = application.beginBackgroundTask(withName: "Save playback position") { [weak self] in
            Task { @MainActor in
                guard let self, self.backgroundGeneration == generation else { return }
                self.endBackgroundTask()
            }
        }
        backgroundTask = token
        Task { @MainActor [weak self] in
            await library.flushPendingWrites()
            guard let self, self.backgroundGeneration == generation else { return }
            self.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        let previous = backgroundTask
        backgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(previous)
    }
}

/// Release builds have no process switch that can wipe, replace, or seed a library.
struct ArsoundLaunchConfiguration {
    let root: URL
    let preferences: UserDefaults
    #if DEBUG
    private let resetTesting: Bool
    private let seedTesting: Bool
    private let testingSuite: String?
    private let testingAppearance: String?
    #endif

    init(process: ProcessInfo = .processInfo) {
        let support = URL.applicationSupportDirectory
        #if DEBUG
        let args = Set(process.arguments)
        if args.contains("-ui-testing") {
            // Accept only an actual UUID, not a path or a user-supplied filename.
            let runID = UUID(uuidString: process.environment["ARSOUND_UITEST_RUN_ID"] ?? "") ?? UUID()
            root = support.appendingPathComponent("Arsound-UITests", isDirectory: true)
                .appendingPathComponent(runID.uuidString, isDirectory: true)
            let suiteName = "Arsound.UITests." + runID.uuidString
            testingSuite = suiteName
            let requestedAppearance = process.environment["ARSOUND_UITEST_APPEARANCE"]
            testingAppearance = ["light", "dark"].contains(requestedAppearance ?? "") ? requestedAppearance : nil
            preferences = UserDefaults(suiteName: suiteName) ?? .standard
            resetTesting = args.contains("-reset-ui-testing")
            seedTesting = args.contains("-seed-ui-testing")
            return
        }
        resetTesting = false
        seedTesting = false
        testingSuite = nil
        testingAppearance = nil
        #endif
        preferences = .standard
        root = support.appendingPathComponent("Arsound", isDirectory: true)
    }

    func prepare() throws {
        #if DEBUG
        if resetTesting, let testingSuite {
            if FileManager.default.fileExists(atPath: root.path) {
                try FileManager.default.removeItem(at: root)
            }
            preferences.removePersistentDomain(forName: testingSuite)
        }
        if testingSuite != nil, let testingAppearance {
            // Same persisted preference as Settings; only in an isolated Debug UI test suite.
            preferences.set(testingAppearance, forKey: "appearanceMode")
        }
        #endif
    }

    #if DEBUG
    @MainActor
    func seedIfRequested(library: LibraryStore) async throws {
        guard seedTesting, library.tracks.isEmpty else { return }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try await Task.detached(priority: .utility) {
            try Self.makeSilence(in: directory)
        }.value
        // No shortcuts through the store or AVFoundation validation. The UI tests
        // exercise the same staged copy and commit as an import from Files.
        await library.importFiles([url])
        guard !library.tracks.isEmpty else {
            throw NSError(domain: "Arsound.UITests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: library.error ?? "Could not import the silent test fixture."
            ])
        }
    }

    private static func makeSilence(in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        // 90 seconds of zero-valued signed PCM mono at 8 kHz, long enough for a
        // slow simulator to explore Now Playing without the queue ending mid-test.
        let sampleRate: UInt32 = 8_000
        let payload = sampleRate * 90 * 2
        var wav = Data()
        wav.reserveCapacity(44 + Int(payload))
        func tag(_ value: String) { wav.append(contentsOf: value.utf8) }
        func number<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            Swift.withUnsafeBytes(of: &little) { wav.append(contentsOf: $0) }
        }
        tag("RIFF"); number(UInt32(36) + payload); tag("WAVE"); tag("fmt ")
        number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(sampleRate); number(sampleRate * 2); number(UInt16(2)); number(UInt16(16))
        tag("data"); number(payload); wav.append(Data(count: Int(payload)))
        let url = directory.appendingPathComponent("Silent Fixture.wav")
        try wav.write(to: url, options: .atomic)
        return url
    }
    #endif
}
