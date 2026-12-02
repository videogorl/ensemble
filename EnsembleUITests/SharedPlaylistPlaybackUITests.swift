import XCTest

/// A Shared Playlist built from real songs in the simulator's synced Plex library plus songs that need the
/// matcher: one that exists nowhere, and one whose Plex hint is deliberately wrong. Rows, in order:
/// the missing song, songs A, B, C from the library, then A's metadata hinting B's rating key.
/// Nothing here edits the library or any source playlist; the playlist lives in the Debug in-memory cloud.
///
/// Needs a signed-in, synced Plex library (`TEST_RUNNER_ENSEMBLE_AUTOMATION_PLEX_TOKEN` injects a token when the
/// app has none). Playback state comes from the `automation.playback.probe` element and `debug/transport`.
final class SharedPlaylistPlaybackUITests: XCTestCase {
    private static let tokenKey = "ENSEMBLE_AUTOMATION_PLEX_TOKEN"
    private static let title = "Zz Playback Playlist"
    private static let realSongs = 3
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone layout only")
    }

    override func tearDownWithError() throws {
        if app.state == .runningForeground { link("debug/transport?action=pause") }
        app.terminate()
    }

    func testPlayStartsTheFirstAvailableSongAndTheQueueSkipsTheMissingOne() throws {
        app.launchArguments = [
            "-EnsembleAutomationMode", "YES", "-EnsembleAutomationStartSurface", "playlists",
            "-EnsembleAutomationDisableAnimations", "YES",
            "-isShuffleEnabled", "NO", "-isSmartMixEnabled", "NO", "-isAutoplayEnabled", "NO",
            "-sync.masterEnabled", "YES",
        ]
        app.launchEnvironment = ["ENSEMBLE_AUTOMATION_MODE": "1", "ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY": "1"]
        if let token = ProcessInfo.processInfo.environment[Self.tokenKey] { app.launchEnvironment[Self.tokenKey] = token }
        app.launch()
        XCTAssertTrue(app.navigationBars["Playlists"].waitForExistence(timeout: 60))

        // The library may still be syncing: the seed finds no songs yet and adds nothing, so ask again.
        filterList("Zz")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cloudPlaylist.row.'"))
        var seeded = false
        for _ in 0 ..< 6 where !seeded {
            link("debug/cloud-playlists?action=memoryseedlibrary&user=user-a&title=\(Self.title.replacingOccurrences(of: " ", with: "%20"))&count=\(Self.realSongs)")
            seeded = waitFor(timeout: 15) { rows.count > 0 }
        }
        XCTAssertTrue(seeded, "No Shared Playlist appeared: the Plex library has no songs yet")
        let row = rows.firstMatch
        XCTAssertTrue(waitFor { row.exists && row.isHittable })
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["cloudPlaylist.detail.title"].waitForExistence(timeout: 20))

        // The missing song is dimmed, says why in its row, and says it again when tapped.
        let missing = app.cells.containing(NSPredicate(format: "label == 'Zz Song Nobody Has'")).firstMatch
        XCTAssertTrue(missing.waitForExistence(timeout: 20), "No row for the missing song")
        XCTAssertFalse(missing.isEnabled, "The missing song's row is not dimmed")
        XCTAssertTrue(missing.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Not in your libraries'")).count > 0,
                      "The row does not say why")
        // Header row, the missing song, and the library songs (A, B, C and A again) once they resolve.
        let enabledRows = app.cells.matching(NSPredicate(format: "enabled == true"))
        XCTAssertTrue(waitFor { enabledRows.count >= Self.realSongs + 2 }, "The library songs did not resolve to playable rows")
        missing.tap()
        XCTAssertTrue(app.staticTexts["Not in your libraries"].waitForExistence(timeout: 5), "Tapping the missing song did not say why")
        XCTAssertFalse(app.staticTexts["Library not synced"].exists)

        // Play starts at the first available song, and the queue holds everything but the missing one.
        // The mini player has a Play button too (identifier play.fill).
        app.buttons.matching(NSPredicate(format: "label == 'Play' AND identifier != 'play.fill'")).firstMatch.tap()
        var ids: [String] = []
        let first = waitForProbe(timeout: 90) { $0.count == Self.realSongs + 1 && $0.idx == 0 && $0.state == "playing" }
        XCTAssertNotNil(first, "Playback of the Shared Playlist did not start with a queue that skips only the missing song: \(probeText())")
        ids.append(first?.id ?? "")

        // A, B, C, then A again: the wrong hint (B) is rejected and the metadata finds A.
        for index in 1 ... Self.realSongs {
            link("debug/transport?action=next")
            let probe = waitForProbe(timeout: 60) { $0.idx == index && ($0.state == "playing" || $0.state == "loading") }
            XCTAssertNotNil(probe, "Did not advance to queue index \(index)")
            ids.append(probe?.id ?? "")
        }
        XCTAssertEqual(Set(ids.dropLast()).count, Self.realSongs, "Songs A, B and C should be three different songs: \(ids)")
        XCTAssertEqual(ids[3], ids[0], "The wrong-hint row should play song A, not the hinted song B: \(ids)")
        XCTAssertNotEqual(ids[3], ids[1])
    }

    // MARK: - Helpers

    private func probeText() -> String {
        app.descendants(matching: .any).matching(identifier: "automation.playback.probe").firstMatch.value as? String ?? "no probe"
    }

    /// Sets the playlist search text; a synced library makes a long list and the seeded row would sit far down it.
    private func filterList(_ text: String) {
        let field = app.searchFields.firstMatch
        for _ in 0..<3 where !field.exists { app.swipeDown() }
        XCTAssertTrue(field.waitForExistence(timeout: 10), "No playlist search field")
        // A previous run's text persists.
        if field.value as? String == text { return }
        field.tap()
        let clear = app.buttons["Clear text"].firstMatch
        if clear.exists { clear.tap() }
        field.typeText(text + "\n")
    }

    private func link(_ route: String) {
        XCUIDevice.shared.system.open(URL(string: "ensemble://\(route)")!)
        let confirm = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Open"]
        if confirm.waitForExistence(timeout: 2) { confirm.tap() }
    }

    private func waitFor(timeout: TimeInterval = 30, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return true
    }

    private func waitForProbe(timeout: TimeInterval, _ condition: (PhonePlaybackAcceptanceUITests.Probe) -> Bool) -> PhonePlaybackAcceptanceUITests.Probe? {
        let probe = app.descendants(matching: .any).matching(identifier: "automation.playback.probe").firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if probe.exists, let value = PhonePlaybackAcceptanceUITests.Probe(probe.value as? String), condition(value) { return value }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }
}
