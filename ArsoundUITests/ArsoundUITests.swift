import Foundation
import UIKit
import XCTest

/// These tests use an actual launched application. A new UUID isolates each test's library;
/// for restoration, keep that UUID but remove *both* the reset and seed flags. The only seed is
/// a temporary 90 s, all-zero PCM WAV fed through the same importer as Files. No account,
/// network, preloaded simulator media, photos permission or signed track is required.
final class ArsoundUITests: XCTestCase {
    private let title = "Silent Fixture"
    private let timeout: TimeInterval = 15

    @MainActor
    private func launch(runID: UUID = UUID(), reset: Bool = true, seed: Bool = false,
                        size: UIContentSizeCategory? = nil, language: String = "en", appearance: String? = nil, catalog: Bool = false, publicPlaylist: Bool = false, publicRegionBlocked: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        var args = ["-ui-testing", "-AppleLanguages", "(\(language))", "-AppleLocale", language == "ru" ? "ru_RU" : "en_US"]
        if reset { args.append("-reset-ui-testing") }
        if seed { args.append("-seed-ui-testing") }
        if catalog { args.append("-catalog-fixtures") }
        if publicPlaylist { args.append("-yandex-public-fixture") }
        if publicRegionBlocked { args.append("-yandex-public-region-denied") }
        if let size { args += ["-UIPreferredContentSizeCategoryName", size.rawValue] }
        app.launchArguments += args
        app.launchEnvironment["ARSOUND_UITEST_RUN_ID"] = runID.uuidString
        if let appearance { app.launchEnvironment["ARSOUND_UITEST_APPEARANCE"] = appearance }
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: timeout))
        return app
    }

    @MainActor
    private func buttons(_ app: XCUIApplication, prefix: String) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    @discardableResult
    @MainActor
    private func expect(_ control: XCUIElement, _ description: String,
                        file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(control.waitForExistence(timeout: timeout), "Missing \(description)", file: file, line: line)
        return control
    }

    @MainActor
    private func wait(_ control: XCUIElement, _ predicate: NSPredicate, _ description: String,
                      file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: control)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed,
                       description, file: file, line: line)
    }

    @MainActor
    private func tap(_ control: XCUIElement, _ description: String,
                     file: StaticString = #filePath, line: UInt = #line) {
        expect(control, description, file: file, line: line)
        wait(control, NSPredicate(format: "hittable == true AND enabled == true"),
             "\(description) isn't actionable", file: file, line: line)
        control.tap()
    }

    /// In compact heights Now Playing scrolls; never tap a guessed screen coordinate. Children
    /// of its non-lazy content can exist before they're visible/hittable at large text sizes.
    @MainActor
    private func reveal(_ control: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            if control.exists && control.isHittable { return }
            let scroll = app.scrollViews.firstMatch
            guard scroll.exists else { break }
            scroll.swipeUp()
        }
        XCTAssertTrue(control.isHittable, "Cannot reach \(control.identifier) by scrolling")
    }

    /// Attach live simulator output to the xcresult, not a mockup or a golden screenshot.
    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Keep all Apple audit types enabled. Log precise nodes for diagnostics, while returning
    /// false for every issue so none is suppressed and the test fails on every reported defect.
    @MainActor
    private func audit(_ app: XCUIApplication) throws {
        let previous = continueAfterFailure
        continueAfterFailure = true
        defer { continueAfterFailure = previous }
        try app.performAccessibilityAudit(for: .all) { issue in
            print("AX AUDIT \(issue.auditType.rawValue): \(issue.compactDescription); \(issue.detailedDescription); element=\(issue.element?.debugDescription ?? "none")")
            return false
        }
    }

    @MainActor
    private func expectMini(_ app: XCUIApplication, transportLabel: String) {
        let open = expect(app.buttons["player.open"], "mini-player")
        XCTAssertTrue((open.value as? String)?.contains(title) == true, "Wrong mini-player track: \(String(describing: open.value))")
        let transport = expect(app.buttons["player.mini.playPause"], "mini-player transport")
        wait(transport, NSPredicate(format: "label == %@", transportLabel), "Wrong mini-player transport state")
    }

    @MainActor
    func testEmptyLibraryOpensRealFilesPickerAndCancelPreservesEmptyState() throws {
        let app = launch()
        let importAudio = expect(app.buttons["library.empty.import"], "empty-state import action")
        XCTAssertFalse(app.buttons["player.open"].exists)
        capture("01-empty-library", app)
        tap(importAudio, "Import Audio")
        // Both styles of Apple's document browser are in use on supported iOS releases. Match
        // only its actual cancellation action, never an arbitrary first navigation button.
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Close"])).firstMatch
        tap(cancel, "Cancel in Files")
        expectReadyAfterDismissal(importAudio)
        XCTAssertFalse(app.buttons["notice.details"].exists, "Canceling Files must not post an import error")
        XCTAssertFalse(buttons(app, prefix: "track.play.").firstMatch.exists)
        try audit(app) // functional Files cancellation is also verified if an audit finds an issue.
    }

    @MainActor
    private func expectReadyAfterDismissal(_ element: XCUIElement) {
        wait(element, NSPredicate(format: "exists == true AND hittable == true"), "App screen did not return after dismissal")
    }

    @MainActor
    func testSearchMissThenCaseInsensitiveTitleMatch() {
        let app = launch(seed: true)
        expect(buttons(app, prefix: "track.play.").firstMatch, "imported fixture")
        tap(app.tabBars.buttons["Search"], "Search tab")
        let search = expect(app.searchFields.firstMatch, "search field")
        tap(search, "enter query")
        let miss = "absent"
        search.typeText(miss)
        let row = buttons(app, prefix: "track.play.").firstMatch
        wait(row, NSPredicate(format: "exists == false"), "No track should match the unknown word")
        XCTAssertFalse(app.buttons["notice.details"].exists)
        // Public keyboard events, independent of the localized Clear icon's label/placement.
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: miss.count))
        search.typeText("fIXtUrE")
        expect(row, "matching result")
        XCTAssertEqual(row.label, title)
        capture("02-search-result", app)
    }

    @MainActor
    func testCreatePlaylistPickTrackAndPersistMembership() {
        let run = UUID(), name = "Evening List"
        let app = launch(runID: run, seed: true)
        expect(buttons(app, prefix: "track.play.").firstMatch, "fixture")
        tap(app.tabBars.buttons["Playlists"], "Playlists tab")
        tap(app.buttons["playlists.new"], "New Playlist")
        let field = expect(app.textFields["playlist.name"], "playlist name field")
        tap(field, "playlist name")
        field.typeText(name)
        tap(app.buttons["playlist.save"], "Save playlist")
        let playlist = expect(buttons(app, prefix: "playlists.open.").firstMatch, "created playlist row")
        XCTAssertTrue(playlist.label.contains(name))
        tap(playlist, "open saved playlist")
        tap(app.buttons["playlist.addTracks"], "Add Tracks")
        let confirm = expect(app.buttons["playlist.confirmAdd"], "Add selected tracks")
        XCTAssertFalse(confirm.isEnabled)
        tap(buttons(app, prefix: "playlist.select.").firstMatch, "choose imported track")
        tap(confirm, "confirm selected tracks")
        let row = expect(buttons(app, prefix: "track.play.").firstMatch, "track inside playlist")
        XCTAssertEqual(row.label, title)
        capture("03-playlist-with-track", app)
        // Presence of the row is published only after the store completes the add operation.
        app.terminate()
        let restored = launch(runID: run, reset: false)
        tap(restored.tabBars.buttons["Playlists"], "restored playlists")
        tap(buttons(restored, prefix: "playlists.open.").firstMatch, "restored playlist")
        XCTAssertEqual(expect(buttons(restored, prefix: "track.play.").firstMatch, "restored member").label, title)
    }

    @MainActor
    func testMiniPlayerNowPlayingQueueAndRelaunchPaused() throws {
        let run = UUID()
        let app = launch(runID: run, seed: true)
        tap(buttons(app, prefix: "track.play.").firstMatch, "play imported track")
        expectMini(app, transportLabel: "Pause")
        tap(app.buttons["player.open"], "open Now Playing")
        XCTAssertEqual(expect(app.staticTexts["player.title"], "current track title").label, title)
        let transport = expect(app.buttons["player.playPause"], "full-screen transport")
        reveal(transport, in: app)
        tap(transport, "pause playback")
        wait(transport, NSPredicate(format: "label == %@", "Play"), "Full player did not pause")
        capture("04-now-playing-paused", app)
        let timer = app.buttons["player.sleep"]
        reveal(timer, in: app)
        tap(timer, "open sleep timer")
        tap(app.buttons["15 minutes"], "set the sleep timer")
        wait(timer, NSPredicate(format: "value != %@", "Off"), "Sleep timer should be active")
        capture("09-sleep-timer-active", app)
        tap(timer, "reopen sleep timer")
        tap(app.buttons["Turn off timer"], "turn off timer")
        wait(timer, NSPredicate(format: "value == %@", "Off"), "Sleep timer should be off")
        let queue = app.buttons["player.queue"]
        reveal(queue, in: app)
        tap(queue, "open queue")
        let current = expect(buttons(app, prefix: "queue.entry.").firstMatch, "queued fixture occurrence")
        XCTAssertTrue(current.label.contains(title))
        XCTAssertTrue(current.isSelected, "The active queue occurrence must be identified for VoiceOver")
        capture("05-selected-queue-entry", app)
        tap(app.buttons["queue.close"], "close queue")
        tap(app.buttons["player.close"], "close Now Playing")
        expectMini(app, transportLabel: "Play")
        // No reset/seed on the next launch: opening a *different* or empty library is a failure.
        app.terminate()
        let restored = launch(runID: run, reset: false)
        expectMini(restored, transportLabel: "Play")
        tap(restored.buttons["player.mini.playPause"], "explicitly resume after restart")
        expectMini(restored, transportLabel: "Pause")
        tap(restored.buttons["player.mini.playPause"], "pause again")
        expectMini(restored, transportLabel: "Play")
        tap(restored.buttons["player.open"], "reopen paused player for accessibility audit")
        expect(restored.staticTexts["player.title"], "restored current track title")
        try audit(restored)
    }

    @MainActor
    func testDarkLibraryAtAccessibilityTextSize() throws {
        let app = launch(seed: true, size: .accessibilityExtraExtraExtraLarge, appearance: "dark")
        let row = expect(buttons(app, prefix: "track.play.").firstMatch, "track in dark accessible library")
        XCTAssertEqual(row.label, title)
        XCTAssertTrue(row.isHittable)
        capture("06-dark-library-accessibility-size", app)
        try audit(app)
    }

    @MainActor
    func testEmptyLibraryAtLargestTextSize() throws {
        let app = launch(size: .accessibilityExtraExtraExtraLarge)
        let importAction = expect(app.buttons["library.empty.import"], "accessible empty library import action")
        reveal(importAction, in: app)
        XCTAssertTrue(importAction.isHittable)
        // The floating tab bar must not cover the CTA, even partially.
        let tabs = app.tabBars.firstMatch
        for _ in 0..<4 {
            if importAction.frame.maxY <= tabs.frame.minY { break }
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertLessThanOrEqual(importAction.frame.maxY, tabs.frame.minY)
        capture("08-empty-library-AX5", app)
        try audit(app)
    }

    @MainActor
    func testRussianLocalizationUsesNativeTabAndImportLabels() {
        let app = launch(language: "ru")
        let empty = expect(app.buttons["library.empty.import"], "localized import action")
        XCTAssertEqual(empty.label, "Импортировать аудио")
        expect(app.tabBars.buttons["Медиатека"], "localized library tab")
        expect(app.tabBars.buttons["Моя волна"], "localized wave tab")
        expect(app.tabBars.buttons["Плейлисты"], "localized playlists tab")
        expect(app.tabBars.buttons["Поиск"], "localized search tab")
        capture("07-russian-empty-library", app)
        tap(app.tabBars.buttons["Настройки"], "localized settings")
        let language = app.descendants(matching: .any).matching(identifier: "settings.language").firstMatch
        expect(language, "native per-app language settings")
        XCTAssertTrue(language.label.contains("Язык приложения") || app.staticTexts["Язык приложения"].exists)
        capture("19-russian-language-settings", app)
        let appName = app.descendants(matching: .any).matching(identifier: "settings.appName").firstMatch
        let developer = app.descendants(matching: .any).matching(identifier: "settings.developer").firstMatch
        for _ in 0..<6 { if developer.exists && developer.isHittable { break }; app.swipeUp() }
        expect(appName, "Crossound app identity")
        expect(developer, "decoder-dev attribution")
        XCTAssertTrue(appName.label.contains("Crossound") || appName.value as? String == "Crossound" || app.staticTexts["Crossound"].exists)
        XCTAssertTrue(developer.label.contains("decoder-dev") || developer.value as? String == "decoder-dev" || app.staticTexts["decoder-dev"].exists)
        capture("36-crossound-about-russian", app)
    }

    // Passing these tests is not a physical audio, AirPlay/Bluetooth, lock-screen, interruption
    // or manual VoiceOver certification. Tapping the system picker is tested; third-party Files
    // providers and selecting an actual iCloud document still need device validation.
    @MainActor
    func testWaveStartsExcludesAndRestoresWithoutDeletingTrack() throws {
        let run = UUID()
        let app = launch(runID: run, seed: true)
        tap(app.tabBars.buttons["My Wave"], "My Wave tab")
        let play = expect(app.buttons["wave.play"], "start local wave")
        capture("10-my-wave", app)
        tap(play, "play local wave")
        expectMini(app, transportLabel: "Pause")
        capture("11-wave-playing", app)
        tap(app.buttons["player.open"], "open wave player")
        let exclude = app.buttons["wave.notForMe"]
        reveal(exclude, in: app)
        tap(exclude, "exclude current track from recommendations")
        tap(app.buttons["player.close"], "close wave player")
        expect(play, "wave start after exclusion")
        wait(play, NSPredicate(format: "enabled == false"), "Excluded track must not be recommended")
        tap(app.buttons["wave.settings"], "wave settings")
        let restore = buttons(app, prefix: "wave.restore.").firstMatch
        expect(restore, "excluded track restore action")
        capture("12-wave-exclusions", app)
        tap(restore, "restore track to recommendations")
        wait(restore, NSPredicate(format: "exists == false"), "Track restored to wave")
        app.terminate()
        let relaunched = launch(runID: run, reset: false)
        expect(buttons(relaunched, prefix: "track.play.").firstMatch, "original local music still exists")
        tap(relaunched.tabBars.buttons["My Wave"], "wave after relaunch")
        XCTAssertTrue(expect(relaunched.buttons["wave.play"], "restored recommendation").isEnabled)
    }

    @MainActor
    func testWaveBatchActionsAndStorage() throws {
        let run = UUID(), name = "My Wave"
        let app = launch(runID: run, seed: true)
        tap(app.tabBars.buttons["My Wave"], "My Wave tab")
        tap(app.buttons["wave.favoriteAll"], "favorite the wave")
        tap(app.buttons["Add to Favorites"], "confirm favorites")
        let row = expect(buttons(app, prefix: "track.play.").firstMatch, "wave track")
        wait(row, NSPredicate(format: "value CONTAINS %@", "Favorite"), "Track must become a favorite")
        tap(app.buttons["wave.savePlaylist"], "save the wave")
        let field = expect(app.textFields.firstMatch, "playlist name")
        XCTAssertEqual(field.value as? String, name)
        tap(app.buttons["Save"], "save named wave")
        tap(app.buttons["OK"], "confirm saved notification")
        tap(app.tabBars.buttons["Playlists"], "open playlists")
        let list = expect(buttons(app, prefix: "playlists.open.").firstMatch, "saved wave playlist")
        XCTAssertTrue(list.label.contains(name))
        tap(list, "open saved wave")
        expect(buttons(app, prefix: "track.play.").firstMatch, "saved wave member")
        tap(app.tabBars.buttons["Settings"], "storage settings")
        expect(app.staticTexts["Imported File Storage"], "managed local file usage")
        capture("13-storage-settings", app)
    }

    @MainActor
    func testWaveAtLargestTextSize() throws {
        let app = launch(seed: true, size: .accessibilityExtraExtraExtraLarge, appearance: "dark")
        tap(app.tabBars.buttons["My Wave"], "accessible My Wave tab")
        let play = expect(app.buttons["wave.play"], "accessible wave play action")
        let tabs = app.tabBars.firstMatch
        let navigation = app.navigationBars.firstMatch
        // The primary action must fit at the initial position, with no paragraph
        // fading underneath the glass toolbar or controls underneath the tab bar.
        XCTAssertTrue(play.isHittable)
        XCTAssertGreaterThanOrEqual(play.frame.minY, navigation.frame.maxY - 1)
        XCTAssertLessThanOrEqual(play.frame.maxY, tabs.frame.minY)
        let actions = expect(app.buttons["wave.actions"], "accessible wave actions menu")
        let tracks = expect(app.buttons["wave.tracks"], "accessible wave tracks navigation")
        XCTAssertTrue(actions.isHittable)
        XCTAssertTrue(tracks.isHittable)
        XCTAssertLessThanOrEqual(tracks.frame.maxY, tabs.frame.minY)
        capture("14-dark-wave-AX5", app)
        try audit(app)
        tap(actions, "open wave actions at AX5")
        expect(app.buttons["Save Wave as Playlist"], "save command remains available")
        tap(app.buttons["Favorite All Tracks"], "favorite command at AX5")
        tap(app.buttons["Add to Favorites"], "confirm favorites at AX5")
        tap(tracks, "open recommended tracks at AX5")
        let row = expect(buttons(app, prefix: "track.play.").firstMatch, "recommended track at AX5")
        wait(row, NSPredicate(format: "value CONTAINS %@", "Favorite"), "Favorite applied through AX5 menu")
        capture("15-dark-wave-tracks-AX5", app)
        tap(app.navigationBars.firstMatch.buttons.firstMatch, "return to My Wave")
        tap(actions, "reopen wave actions at AX5")
        tap(app.buttons["Discover Online From Favorites"], "online discovery at AX5")
        expect(app.navigationBars["Discover From Favorites"], "accessible online discovery destination")
        capture("35-dark-wave-online-AX5", app)
    }


    @MainActor
    func testOnlineDiscoveryUsesExplicitCatalogSearchAndKeepsLocalLibrarySeparate() {
        let app = launch(catalog: true)
        tap(app.tabBars.buttons["Search"], "Search tab")
        tap(app.buttons["search.online"], "online discovery")
        tap(app.buttons["discovery.audius"], "Audius source")
        let search = expect(app.buttons["catalog.search"], "submit online search")
        XCTAssertFalse(search.isEnabled)
        XCTAssertFalse(app.staticTexts["Catalog Fixture"].exists)
        let field = expect(app.textFields["catalog.query"], "online query")
        tap(field, "enter online query")
        field.typeText("fixture")
        tap(search, "submit explicit query")
        let result = app.descendants(matching: .any).matching(identifier: "catalog.track.audius:F1xture").firstMatch
        expect(result, "synthetic Audius result")
        XCTAssertTrue(result.label.contains("Catalog Fixture") || app.staticTexts["Catalog Fixture"].exists)
        capture("16-online-audius", app)
        tap(result, "open official listening choices")
        expect(app.descendants(matching: .any).matching(identifier: "provider.listening.source").firstMatch, "provider attribution")
        let official = expect(app.buttons["provider.listening.openPlayer"], "official Audius hosted player")
        XCTAssertFalse(official.isEnabled, "Synthetic fixture must not load provider content")
        capture("34-crossound-official-listening-options", app)
        tap(app.buttons["provider.listening.close"], "return to catalog")
        XCTAssertFalse(app.buttons["player.open"].exists)
        tap(app.tabBars.buttons["Library"], "local library")
        expect(app.buttons["library.empty.import"], "library is still empty")
    }

    @MainActor
    func testAdditionalDiscoverySearchAndRadioKeepLibrarySeparate() {
        let app = launch(catalog: true)
        tap(app.tabBars.buttons["Search"], "Search")
        tap(app.buttons["search.online"], "online discovery")
        let openverse = app.buttons["discovery.openverse"]
        for _ in 0..<4 { if openverse.exists && openverse.isHittable { break }; app.swipeUp() }
        tap(openverse, "Openverse source")
        let submit = expect(app.buttons["extraDiscovery.submit"], "explicit search")
        XCTAssertFalse(submit.isEnabled)
        let query = expect(app.textFields["extraDiscovery.query"], "Openverse query")
        tap(query, "enter metadata query")
        query.typeText("fixture")
        tap(submit, "search metadata")
        let music = app.descendants(matching: .any).matching(identifier: "extraDiscovery.music.33333333-3333-4333-8333-333333333333").firstMatch
        expect(music, "Openverse result")
        XCTAssertTrue(music.label.contains("Fixture Creator") || app.staticTexts["Fixture Creator"].exists)
        XCTAssertTrue(music.label.contains("CC BY 4.0") || app.staticTexts["jamendo · CC BY 4.0"].exists)
        capture("41-openverse-attribution", app)
        tap(app.navigationBars.firstMatch.buttons.firstMatch, "return to source list")
        let radio = app.buttons["discovery.radio"]
        for _ in 0..<4 { if radio.exists && radio.isHittable { break }; app.swipeUp() }
        tap(radio, "radio directory")
        XCTAssertEqual(app.switches["extraDiscovery.russia"].value as? String, "1")
        tap(app.buttons["extraDiscovery.submit"], "request radio directory")
        let station = app.buttons["extraDiscovery.radio.44444444-4444-4444-8444-444444444444"]
        expect(station, "radio station")
        capture("42-radio-directory", app)
        tap(station, "inspect website destination")
        expect(app.alerts["Open Station Website?"], "confirmation before leaving app")
        tap(app.alerts.buttons["Cancel"], "do not open fixture site")
        tap(app.navigationBars.firstMatch.buttons.firstMatch, "return to source list")
        let more = app.buttons["discovery.moreServices"]
        for _ in 0..<4 { if more.exists && more.isHittable { break }; app.swipeUp() }
        tap(more, "official service websites")
        let site = expect(app.descendants(matching: .any).matching(identifier: "extraDiscovery.site.0").firstMatch, "official PromoDJ site")
        XCTAssertTrue(site.label.contains("Official Website · Links Only") || app.staticTexts["Official Website · Links Only"].firstMatch.exists)
        capture("43-additional-service-directory", app)
        XCTAssertFalse(app.buttons["player.open"].exists)
        tap(app.tabBars.buttons["Library"], "local library")
        expect(app.buttons["library.empty.import"], "library is still empty")
    }

    /// LabeledContent exposes its combined label and stable identifier on iOS.
    /// Assert the actual accessibility value, not a nonexistent separate title.
    @MainActor
    private func expectProviderStatus(_ app: XCUIApplication, _ status: String, _ description: String) {
        let row = app.staticTexts["providers.jamendo.status"]
        expect(row, description)
        wait(row, NSPredicate(format: "label == %@", "Status, " + status), description)
    }

    @MainActor
    private func expectProviderResult(_ app: XCUIApplication, _ result: String, _ description: String) {
        // The icon also has the identifier; use the actual text and check the response.
        let row = app.staticTexts["providers.result"]
        expect(row, description)
        wait(row, NSPredicate(format: "label == %@", result), description)
    }

    @MainActor
    private func configureFixtureJamendo(_ app: XCUIApplication) {
        let client = expect(app.secureTextFields["providers.clientID"], "developer Client ID field")
        tap(client, "enter synthetic Client ID")
        client.typeText("fixture")
        tap(app.buttons["providers.checkSave"], "check and save the Client ID")
        expectProviderStatus(app, "Jamendo Connected", "successful provider connection")
        expectProviderResult(app, "Jamendo responded successfully: 1 tracks.", "connection check result")
    }

    @MainActor
    func testProviderSettingsValidatePersistAndRemoveAcrossRelaunch() {
        let run = UUID(), app = launch(runID: run, catalog: true)
        tap(app.tabBars.buttons["Search"], "Search")
        tap(app.buttons["search.providers"], "direct provider settings")
        expectProviderStatus(app, "Jamendo Not Connected", "not configured")
        let client = expect(app.secureTextFields["providers.clientID"], "Client ID not secret")
        tap(client, "enter rejected ID")
        client.typeText("invalid-fixture")
        tap(app.buttons["providers.checkSave"], "validate rejected ID")
        expectProviderResult(app, "Jamendo Did Not Accept This Client ID.", "specific validation error")
        expectProviderStatus(app, "Jamendo Not Connected", "invalid ID not saved")
        app.terminate()

        let second = launch(runID: run, reset: false, catalog: true)
        tap(second.tabBars.buttons["Search"], "Search")
        tap(second.buttons["search.providers"], "provider settings after rejection")
        expectProviderStatus(second, "Jamendo Not Connected", "rejected ID did not persist")
        configureFixtureJamendo(second)
        capture("39-provider-connection-success", second)
        second.terminate()

        let final = launch(runID: run, reset: false, catalog: true)
        tap(final.tabBars.buttons["Settings"], "Settings")
        for _ in 0..<4 { if final.buttons["settings.providers"].isHittable { break }; final.swipeUp() }
        tap(final.buttons["settings.providers"], "same provider settings from Settings")
        expectProviderStatus(final, "Jamendo ID Saved · Not Checked", "Keychain restores ID, not stale connection claim")
        XCTAssertFalse(final.secureTextFields["providers.clientID"].exists)
        tap(final.buttons["providers.check"], "recheck saved Client ID")
        expectProviderStatus(final, "Jamendo Connected", "saved credential works")
        capture("40-provider-connection-restored", final)
        tap(final.buttons["providers.remove"], "remove connection")
        let removal = final.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Remove Connection", "providers.remove")).firstMatch
        tap(removal, "confirm removal")
        expectProviderStatus(final, "Jamendo Not Connected", "credential removed")
        final.terminate()
        let removed = launch(runID: run, reset: false, catalog: true)
        tap(removed.tabBars.buttons["Search"], "Search after removal")
        tap(removed.buttons["search.providers"], "reopened provider setup")
        expectProviderStatus(removed, "Jamendo Not Connected", "removal persists across relaunch")
    }

    @MainActor
    func testJamendoAndListenBrainzDiscoveryOptIn() {
        let app = launch(catalog: true)
        tap(app.tabBars.buttons["Search"], "Search tab")
        tap(app.buttons["search.online"], "online discovery")
        tap(app.buttons["discovery.jamendo"], "Jamendo source")
        let trending = expect(app.buttons["catalog.trending"], "weekly chart")
        XCTAssertFalse(trending.isEnabled)
        tap(app.buttons["catalog.configure"], "open the single provider settings screen")
        configureFixtureJamendo(app)
        tap(app.navigationBars.firstMatch.buttons.firstMatch, "return to Jamendo")
        tap(trending, "request weekly chart")
        let jamendo = expect(app.descendants(matching: .any).matching(identifier: "catalog.track.jamendo:1234").firstMatch, "Jamendo metadata result")
        XCTAssertTrue(jamendo.label.contains("Jamendo Fixture") || app.staticTexts["Jamendo Fixture"].exists)
        capture("17-online-jamendo", app)
        let similar = expect(app.buttons["catalog.similar.jamendo:1234"], "similar track action")
        for _ in 0..<4 { if similar.isHittable { break }; app.swipeUp() }
        tap(similar, "find related tracks")
        expect(app.descendants(matching: .any).matching(identifier: "catalog.track.jamendo:1235").firstMatch, "provider similar result")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "catalog.track.jamendo:1234").firstMatch.exists)
        capture("20-jamendo-similar", app)
        let emptySimilar = expect(app.buttons["catalog.similar.jamendo:1235"], "request similar results for a seed")
        for _ in 0..<4 { if emptySimilar.isHittable { break }; app.swipeUp() }
        tap(emptySimilar, "request a list containing only its seed")
        expect(app.staticTexts["No Similar Tracks Returned"], "a zero-result response is explicit")
        tap(app.buttons["catalog.similarArtist"], "search artist instead")
        expect(app.descendants(matching: .any).matching(identifier: "catalog.track.jamendo:1234").firstMatch, "explicit artist-search fallback")
        tap(app.navigationBars.firstMatch.buttons.firstMatch, "return to source list")
        tap(app.buttons["discovery.listenbrainz"], "ListenBrainz source")
        let load = expect(app.buttons["listenbrainz.load"], "recommendation action")
        XCTAssertFalse(load.isEnabled)
        let name = expect(app.textFields["listenbrainz.username"], "public username")
        tap(name, "enter synthetic username")
        name.typeText("fixture")
        tap(load, "explicit recommendation request")
        let recommendation = app.buttons["listenbrainz.result.22222222-2222-4222-8222-222222222222"]
        expect(recommendation, "synthetic recommendation")
        capture("18-listenbrainz", app)
        tap(recommendation, "search for recommendation in Audius")
        let query = expect(app.textFields["catalog.query"], "prefilled catalog query")
        XCTAssertEqual(query.value as? String, "Fixture Artist Recommendation Fixture")
        XCTAssertFalse(app.staticTexts["Catalog Fixture"].exists)
        tap(app.buttons["catalog.search"], "explicit follow-up search")
        expect(app.descendants(matching: .any).matching(identifier: "catalog.track.jamendo:1234").firstMatch, "automatic result after follow-up using verified Client ID")
        XCTAssertFalse(app.buttons["player.open"].exists)
    }


    @MainActor
    func testAutomaticDiscoveryFallsBackAndDoesNotMaskDenial() {
        let app = launch(catalog: true)
        tap(app.tabBars.buttons["Search"], "Search tab")
        tap(app.buttons["search.online"], "online discovery")
        tap(app.buttons["discovery.auto"], "automatic catalog")
        tap(app.buttons["catalog.configure"], "open provider settings from Automatic")
        configureFixtureJamendo(app)
        tap(app.navigationBars.firstMatch.buttons.firstMatch, "return to Automatic")
        let field = expect(app.textFields["catalog.query"], "automatic query")
        for _ in 0..<3 { if field.isHittable { break }; app.swipeDown() }
        tap(field, "enter a query with simulated Jamendo denial")
        field.typeText("denied")
        let search = expect(app.buttons["catalog.search"], "explicit automatic search")
        for _ in 0..<3 { if search.isHittable { break }; app.swipeUp() }
        tap(search, "submit automatic search")
        expect(app.descendants(matching: .any).matching(identifier: "catalog.track.audius:F1xture").firstMatch, "Audius fallback after Jamendo denial")
        expect(app.staticTexts["Switched to an available catalog."], "visible fallback status")
        XCTAssertFalse(app.buttons["player.open"].exists)
        capture("21-automatic-fallback", app)
        tap(app.navigationBars.firstMatch.buttons.firstMatch, "return to sources")
        tap(app.buttons["discovery.audius"], "direct Audius source")
        let denied = expect(app.textFields["catalog.query"], "direct query")
        tap(denied, "enter simulated Audius denial")
        denied.typeText("all-denied")
        tap(app.buttons["catalog.search"], "submit denied request")
        expect(app.staticTexts["Provider Denied Access. Try Another Catalog."], "denial is not empty search")
        let alternate = expect(app.buttons["catalog.tryJamendo"], "alternate provider route")
        capture("26-denied-source-alternative", app)
        tap(alternate, "choose available alternative")
        let alternateQuery = expect(app.textFields["catalog.query"], "prefilled alternative query")
        XCTAssertEqual(alternateQuery.value as? String, "all-denied")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "catalog.track.jamendo:1234").firstMatch.exists)
        tap(app.buttons["catalog.search"], "submit alternative search explicitly")
        expect(app.descendants(matching: .any).matching(identifier: "catalog.track.jamendo:1234").firstMatch, "alternate result")
    }

    @MainActor
    func testYandexReferenceImportCreatesOnlyMatchedLocalPlaylistAndPersists() {
        let run = UUID(), app = launch(runID: run, seed: true)
        let more = expect(buttons(app, prefix: "track.more.").firstMatch, "local fixture menu")
        tap(more, "local fixture menu")
        tap(app.buttons["Edit Track Info"], "edit metadata")
        let audioFormat = expect(app.staticTexts["Audio Format"], "real local audio format")
        XCTAssertTrue(audioFormat.exists)
        capture("25-local-audio-quality", app)
        let artist = expect(app.textFields["track.artist"], "artist field")
        tap(artist, "enter local fixture artist")
        artist.typeText("Fixture Artist")
        tap(app.buttons["track.save"], "save artist")
        let row = expect(buttons(app, prefix: "track.play.").firstMatch, "owned local fixture")
        wait(row, NSPredicate(format: "value CONTAINS %@", "Fixture Artist"), "artist saved before matching")
        tap(app.tabBars.buttons["Playlists"], "Playlists tab")
        tap(app.buttons["playlists.yandex"], "Yandex import")
        let address = expect(app.descendants(matching: .any).matching(identifier: "yandex.url").firstMatch, "public link field")
        tap(address, "paste synthetic liked playlist link")
        address.typeText("https://music.yandex.ru/playlists/lk.11111111-1111-4111-8111-111111111111?ref_id=22222222-2222-4222-8222-222222222222&utm_medium=copy_link")
        tap(app.buttons["yandex.continue"], "continue from link")
        tap(app.buttons["yandex.pasteMode"], "choose text track list")
        let tracks = expect(app.textViews["yandex.tracks"], "pasted track names")
        for _ in 0..<3 { if tracks.isHittable { break }; app.swipeUp() }
        tap(tracks, "enter metadata")
        tracks.typeText("Fixture Artist - Silent Fixture\nUnknown Artist - Missing Track")
        tap(app.buttons["yandex.previewToolbar"], "preview matches")
        tap(app.buttons["yandex.localOptions"], "optional on-device match")
        let matched = expect(app.descendants(matching: .any).matching(identifier: "yandex.matched").firstMatch, "local match report")
        XCTAssertEqual(matched.label, "Matched Local Tracks, 1")
        let missing = expect(app.descendants(matching: .any).matching(identifier: "yandex.missing").firstMatch, "one missing track")
        XCTAssertEqual(missing.label, "Missing Tracks, 1")
        let create = expect(app.buttons["yandex.createLocal"], "create from one local match")
        for _ in 0..<5 { if create.isHittable { break }; app.swipeUp() }
        capture("22-yandex-matching-preview", app)
        tap(create, "create reviewed playlist")
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Create Local Playlist", "yandex.createLocal")).firstMatch
        tap(confirm, "confirm matched copy")
        let reference = expect(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "yandex.reference.")).firstMatch, "saved reference")
        capture("23-yandex-saved-reference", app)
        tap(reference, "saved reference details")
        expect(app.descendants(matching: .any).matching(identifier: "yandex.openOriginal").firstMatch, "original page link")
        XCTAssertFalse(app.buttons["player.open"].exists)
        app.terminate()

        let restored = launch(runID: run, reset: false)
        tap(restored.tabBars.buttons["Playlists"], "restored Playlists")
        let playlist = expect(buttons(restored, prefix: "playlists.open.").firstMatch, "restored matched playlist")
        tap(playlist, "open resulting local playlist")
        XCTAssertEqual(buttons(restored, prefix: "track.play.").count, 1)
        XCTAssertEqual(buttons(restored, prefix: "track.play.").firstMatch.label, title)
        tap(restored.tabBars.buttons["My Wave"], "wave tab")
        tap(restored.buttons["wave.settings"], "wave settings")
        expect(restored.navigationBars["My Wave Settings"], "settings destination")
        let likes = expect(restored.switches["wave.yandexLikes"], "opt-in imported likes preference")
        wait(likes, NSPredicate(format: "hittable == true AND enabled == true"), "likes switch is on-screen")
        XCTAssertEqual(likes.value as? String, "0")
        // SwiftUI exposes a whole settings row and its nested native UISwitch. Use
        // the actual native knob when exported, not the row label or stale transition.
        let rowFrame = likes.frame
        let actualSwitch = restored.switches.allElementsBoundByIndex.first {
            $0.isHittable && $0.frame.width < 100 && rowFrame.contains($0.frame)
        }
        if let actualSwitch {
            actualSwitch.tap()
        } else {
            // The accessibility element is the entire row; its trailing control
            // occupies the rightmost 64 points (as opposed to the label at left).
            likes.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        }
        wait(likes, NSPredicate(format: "value == %@", "1"), "imported likes actively enabled")
        capture("24-wave-liked-preference", restored)
        restored.terminate()
        let final = launch(runID: run, reset: false)
        tap(final.tabBars.buttons["My Wave"], "wave after preference relaunch")
        tap(final.buttons["wave.settings"], "settings after preference relaunch")
        let saved = expect(final.switches["wave.yandexLikes"], "restored preference")
        XCTAssertEqual(saved.value as? String, "1")
    }

    @MainActor
    func testYandexPublicLinkAutomaticallyOpensMetadataReview() {
        let app = launch(catalog: true, publicPlaylist: true)
        tap(app.tabBars.buttons["Playlists"], "Playlists tab")
        tap(app.buttons["playlists.yandex"], "import entry")
        let field = expect(app.descendants(matching: .any).matching(identifier: "yandex.url").firstMatch, "playlist link")
        tap(field, "enter public link")
        field.typeText("https://music.yandex.ru/playlists/lk.11111111-1111-4111-8111-111111111111")
        tap(app.buttons["yandex.continue"], "automatic lookup")
        let online = expect(app.buttons["yandex.onlineMatch"], "automatic metadata review")
        expect(app.navigationBars["Import Preview"], "automatic review destination")
        wait(online, NSPredicate(format: "hittable == true AND enabled == true"), "review action is ready")
        // The intermediate editor leaves the accessibility tree after navigation.
        // Checking isHittable on a detached SwiftUI element can itself fail XCTest.
        wait(app.buttons["yandex.pasteMode"], NSPredicate(format: "exists == false"), "intermediate paste editor is no longer present")
        capture("37-yandex-public-link-review", app)
        tap(online, "match to providers")
        tap(app.buttons["provider.match.start"], "match imported metadata")
        expect(app.descendants(matching: .any).matching(identifier: "provider.match.exact.audius:F1xture").firstMatch, "exact match")
        expect(app.descendants(matching: .any).matching(identifier: "provider.match.missing.1").firstMatch, "missing metadata")
        capture("38-yandex-public-link-online-match", app)
        let save = expect(app.buttons["provider.match.save"], "save reviewed online links")
        for _ in 0..<4 { if save.isHittable { break }; app.swipeUp() }
        tap(save, "save reviewed online links")
        expect(buttons(app, prefix: "yandex.reference.").firstMatch, "saved automatic import")
        tap(app.tabBars.buttons["Library"], "no recording was downloaded")
        expect(app.buttons["library.empty.import"], "empty owned audio library")
        XCTAssertFalse(app.buttons["player.open"].exists)
    }

    @MainActor
    func testVisibleYandexImportLinkOnlyAndRealFilesCancellation() throws {
        let run = UUID(), app = launch(runID: run, publicRegionBlocked: true)
        tap(app.tabBars.buttons["Playlists"], "Playlists tab")
        let importAction = expect(app.buttons["playlists.yandex"], "visible import entry")
        capture("27-crossound-import-entry", app)
        tap(importAction, "import from Yandex")
        let field = expect(app.descendants(matching: .any).matching(identifier: "yandex.url").firstMatch, "playlist link")
        tap(field, "enter link")
        field.typeText("https://music.yandex.ru/playlists/lk.11111111-2222-4333-8444-555555555555")
        tap(app.buttons["yandex.continue"], "continue from link")
        // Re-run the public lookup after the editor has settled; it must show
        // a real region-denied state, not falsely offer an online import.
        tap(app.buttons["yandex.readLink"], "retry public lookup")
        let reason = expect(app.descendants(matching: .any).matching(identifier: "yandex.error").firstMatch, "regional block is not successful import")
        XCTAssertTrue(reason.label.contains("Unavailable in Your Region") || app.staticTexts["Yandex Music Is Unavailable in Your Region."].exists)
        XCTAssertFalse(app.buttons["yandex.onlineMatch"].exists)
        capture("28-crossound-metadata-choices", app)
        tap(app.buttons["yandex.file"], "real document picker")
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Close"])).firstMatch
        tap(cancel, "cancel Files")
        expectReadyAfterDismissal(app.buttons["yandex.file"])
        for _ in 0..<4 { if app.buttons["yandex.linkOnly"].isHittable { break }; app.swipeUp() }
        tap(app.buttons["yandex.linkOnly"], "explicit link-only choice")
        expect(app.descendants(matching: .any).matching(identifier: "yandex.bookmarkOnly").firstMatch, "link only notice")
        XCTAssertFalse(app.buttons["yandex.onlineMatch"].exists)
        capture("29-crossound-bookmark-only", app)
        tap(app.buttons["yandex.saveReference"], "save bookmark only")
        expect(buttons(app, prefix: "yandex.reference.").firstMatch, "saved link")
        XCTAssertFalse(buttons(app, prefix: "playlists.open.").firstMatch.exists)
        tap(app.tabBars.buttons["Library"], "local library remains empty")
        expect(app.buttons["library.empty.import"], "empty audio library")
        XCTAssertFalse(app.buttons["player.open"].exists)
    }

    @MainActor
    func testProviderMatchingWorksWithEmptyLocalLibraryAndPersists() {
        let run = UUID(), app = launch(runID: run, catalog: true)
        tap(app.tabBars.buttons["Playlists"], "Playlists tab")
        tap(app.buttons["playlists.yandex"], "import entry")
        let field = expect(app.descendants(matching: .any).matching(identifier: "yandex.url").firstMatch, "playlist link")
        tap(field, "enter playlist link")
        field.typeText("https://music.yandex.ru/playlists/lk.11111111-1111-4111-8111-111111111111")
        tap(app.buttons["yandex.continue"], "continue")
        tap(app.buttons["yandex.pasteMode"], "choose pasted list")
        let tracks = expect(app.textViews["yandex.tracks"], "metadata text")
        for _ in 0..<4 { if tracks.isHittable { break }; app.swipeUp() }
        tap(tracks, "enter synthetic metadata")
        tracks.typeText("Fixture Artist - Catalog Fixture\nUnknown Artist - Missing Track")
        tap(app.buttons["yandex.previewToolbar"], "review track names")
        capture("30-crossound-provider-review", app)
        tap(app.buttons["yandex.onlineMatch"], "match to providers")
        let start = expect(app.buttons["provider.match.start"], "explicit catalog search")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "provider.match.exact.audius:F1xture").firstMatch.exists)
        capture("31-crossound-provider-setup", app)
        tap(start, "search imported names in official metadata catalog")
        let exact = expect(app.descendants(matching: .any).matching(identifier: "provider.match.exact.audius:F1xture").firstMatch, "actual provider match")
        XCTAssertTrue(exact.exists)
        expect(app.descendants(matching: .any).matching(identifier: "provider.match.missing.1").firstMatch, "missing provider row")
        capture("32-crossound-provider-results", app)
        let save = expect(app.buttons["provider.match.save"], "save selected online results")
        for _ in 0..<4 { if save.isHittable { break }; app.swipeUp() }
        tap(save, "save reviewed online links")
        let ref = expect(buttons(app, prefix: "yandex.reference.").firstMatch, "saved online playlist reference")
        XCTAssertFalse(buttons(app, prefix: "playlists.open.").firstMatch.exists)
        tap(ref, "open online playlist")
        tap(app.buttons["yandex.detail.onlineMatch"], "show saved provider results")
        expect(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "provider.match.saved.")).firstMatch, "saved link")
        app.terminate()
        let final = launch(runID: run, reset: false, catalog: true)
        tap(final.tabBars.buttons["Playlists"], "restored playlists")
        tap(buttons(final, prefix: "yandex.reference.").firstMatch, "restored online playlist")
        tap(final.buttons["yandex.detail.onlineMatch"], "restored provider links")
        expect(final.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "provider.match.saved.")).firstMatch, "persistent online bookmark")
        capture("33-crossound-saved-online-list", final)
        tap(final.tabBars.buttons["Library"], "no recording was downloaded")
        expect(final.buttons["library.empty.import"], "empty owned audio library")
        XCTAssertFalse(final.buttons["player.open"].exists)
    }

}
