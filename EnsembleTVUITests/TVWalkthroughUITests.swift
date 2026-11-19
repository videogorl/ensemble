import XCTest

/// Scripted Siri Remote walkthroughs of the tvOS Now Playing screen. Each method is one review recording;
/// the pauses let a viewer follow the focus. Playback comes from the DEBUG launch option
/// `-EnsembleTVSeedQueue YES` (three generated tone files), so no Plex sign-in is needed. `-EnsembleTVOpenNowPlaying YES`
/// opens the screen at launch.
@MainActor
final class TVWalkthroughUITests: XCTestCase {
    private let remote = XCUIRemote.shared

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        pause(2)
        return app
    }

    private func press(_ button: XCUIRemote.Button, times: Int = 1, gap: TimeInterval = 0.9) {
        for _ in 0..<times {
            remote.press(button)
            pause(gap)
        }
    }

    /// Presses Back until `done` holds, at most twice. In the simulator the first Menu press after a launch or
    /// after ambient mode starts is swallowed (a second one acts); whether a real remote does this is owed on the TV.
    private func back(until done: () -> Bool) {
        for _ in 0..<2 where !done() {
            press(.menu, gap: 2)
        }
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// Presses `direction` until `element` has focus, up to `limit` times.
    private func focus(_ element: XCUIElement, pressing direction: XCUIRemote.Button, limit: Int = 6) {
        for _ in 0..<limit where !element.hasFocus { press(direction, gap: 0.7) }
    }

    /// A menu button reports focus on a child, not on itself.
    private func hasFocusWithin(_ element: XCUIElement) -> Bool {
        element.hasFocus || element.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).count > 0
    }

    private func waitForFocus(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.hasFocus { return true }
            pause(0.3)
        }
        return element.hasFocus
    }

    private func scrubberValue(_ app: XCUIApplication) -> String {
        (app.descendants(matching: .any)["nowPlaying.scrubber"].value as? String) ?? ""
    }

    /// Seeded playback opens Now Playing with focus on play/pause; transport, scrubbing, visualizer, panels, Back.
    func testNowPlayingFocusAndScrub() {
        let app = launch(["-EnsembleTVSeedQueue", "YES", "-EnsembleTVOpenNowPlaying", "YES", "-ambientDelay", "600"])
        let playPause = app.buttons["nowPlaying.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 20), "playback opens Now Playing")
        XCTAssertTrue(waitForFocus(playPause), "default focus is play/pause")
        XCTAssertTrue(app.staticTexts["Sample Track One"].exists)
        pause(2)

        press(.right)                // next
        XCTAssertTrue(app.staticTexts["Sample Track Two"].waitForExistence(timeout: 5))
        press(.left, times: 2, gap: 1.2) // previous (restarts or goes back)
        press(.right)                // back to play/pause
        press(.select)               // pause
        XCTAssertEqual(playPause.label, "Play")
        press(.select)               // play
        XCTAssertEqual(playPause.label, "Pause")

        let scrubber = app.descendants(matching: .any)["nowPlaying.scrubber"]
        focus(scrubber, pressing: .up)
        XCTAssertTrue(scrubber.hasFocus)
        let before = scrubberValue(app)
        press(.right, times: 4, gap: 0.7)   // +40 s
        XCTAssertTrue(scrubber.hasFocus, "Right seeks; focus stays on the scrubber")
        XCTAssertNotEqual(scrubberValue(app), before)
        press(.left, times: 2, gap: 0.7)

        focus(playPause, pressing: .down)
        press(.down)                 // secondary row
        let queueTab = app.buttons["nowPlaying.panel.Queue"]
        press(.right, times: 4)      // out of the controls: lands in the panel's bottom row
        focus(queueTab, pressing: .up, limit: 10)
        XCTAssertTrue(queueTab.hasFocus)
        press(.right, gap: 3)        // Lyrics
        press(.right, gap: 3)        // Info
        press(.left, times: 2)       // Queue
        let focusedRow = app.cells.matching(NSPredicate(format: "hasFocus == true"))
        for _ in 0..<4 where focusedRow.count == 0 { press(.down, gap: 1) }  // History, then the first queued song
        XCTAssertEqual(focusedRow.count, 1, "a queue row has focus")
        remote.press(.select, forDuration: 1.2)  // long press: queue actions
        pause(2)
        // The tvOS menu shows each item's icon; Move Down is the arrow.
        XCTAssertTrue(app.images["arrow.down"].exists, "long press opens the queue row menu")
        press(.menu, gap: 1.5)       // close the menu
        press(.menu, gap: 2)         // Back pops to the status screen
        XCTAssertTrue(app.buttons["tv.status.nowPlaying"].waitForExistence(timeout: 5))
    }

    /// Idle, ambient mode, a click wakes the controls, Play/Pause does not wake, Back wakes first.
    func testAmbientModeAndBackWake() {
        let app = launch(["-EnsembleTVSeedQueue", "YES", "-EnsembleTVOpenNowPlaying", "YES", "-ambientDelay", "5"])
        let playPause = app.buttons["nowPlaying.playPause"]
        let wake = app.buttons["nowPlaying.wake"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 20))
        XCTAssertTrue(wake.waitForExistence(timeout: 20), "ambient mode starts after the delay")
        XCTAssertFalse(playPause.exists, "controls are removed, not hidden")
        XCTAssertEqual(wake.value as? String, "idle timer off", "music plays in ambient mode")
        pause(4)

        remote.press(.playPause)     // pause without waking
        pause(2)
        XCTAssertTrue(wake.exists)
        XCTAssertEqual(wake.value as? String, "idle timer on", "paused ambient lets the screen saver run")
        remote.press(.playPause)
        pause(2)
        XCTAssertEqual(wake.value as? String, "idle timer off")

        press(.select, gap: 2)       // click wakes
        XCTAssertTrue(playPause.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForFocus(playPause), "wake lands on play/pause")
        XCTAssertFalse(wake.exists)

        XCTAssertTrue(wake.waitForExistence(timeout: 20), "idle again")
        back { playPause.exists }    // Back wakes first
        XCTAssertTrue(playPause.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["tv.status.nowPlaying"].exists, "the first Back only wakes")
        back { app.buttons["tv.status.nowPlaying"].exists }  // the next one pops
        XCTAssertTrue(app.buttons["tv.status.nowPlaying"].waitForExistence(timeout: 5))
    }

    /// The ⋯ menu starts ambient mode at once.
    func testStartAmbientFromMenu() {
        let app = launch(["-EnsembleTVSeedQueue", "YES", "-EnsembleTVOpenNowPlaying", "YES", "-ambientDelay", "600"])
        let playPause = app.buttons["nowPlaying.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 20))
        XCTAssertTrue(waitForFocus(playPause))
        press(.down)
        let more = app.buttons["nowPlaying.more"]
        for _ in 0..<6 where !hasFocusWithin(more) { press(.right, gap: 0.7) }
        XCTAssertTrue(hasFocusWithin(more))
        press(.select, gap: 1.5)     // open the menu: Visualizer, then Start Ambient Mode
        press(.down, gap: 1)
        press(.select, gap: 1.5)     // Start Ambient Mode
        XCTAssertTrue(app.buttons["nowPlaying.wake"].waitForExistence(timeout: 5))
        pause(3)
    }

    /// Nothing playing: the empty state and its way out.
    func testEmptyState() {
        let app = launch(["-EnsembleTVOpenNowPlaying", "YES"])
        XCTAssertTrue(app.staticTexts["Nothing Playing"].waitForExistence(timeout: 10))
        let browse = app.buttons["nowPlaying.browse"]
        XCTAssertTrue(waitForFocus(browse), "default focus is Browse Library")
        pause(1)
        press(.select, gap: 2)       // no browse shell yet: goes back to the status screen
        XCTAssertTrue(app.buttons["tv.status.nowPlaying"].waitForExistence(timeout: 5))
    }

    /// The status screen's Ambient Mode After control offers 30 seconds, 1 minute and 5 minutes and drives the real idle delay.
    func testAmbientDelaySetting() {
        let app = launch(["-EnsembleTVSeedQueue", "YES"])
        let thirty = app.buttons["30 Seconds"], minute = app.buttons["1 Minute"], five = app.buttons["5 Minutes"]
        XCTAssertTrue(thirty.waitForExistence(timeout: 5))
        XCTAssertTrue(minute.exists && five.exists)
        XCTAssertFalse(app.buttons["Never"].exists)
        press(.down)                 // lands on the selected segment
        if !five.isSelected {        // left over from an interrupted run: the default is 5 minutes
            focus(five, pressing: .right)
            press(.select, gap: 1.5)
            XCTAssertTrue(five.isSelected)
        }
        focus(thirty, pressing: .left)
        press(.select, gap: 1.5)
        XCTAssertTrue(thirty.isSelected)
        focus(app.buttons["tv.status.nowPlaying"], pressing: .up)
        press(.select, gap: 2)       // Open Now Playing
        XCTAssertTrue(app.buttons["nowPlaying.playPause"].waitForExistence(timeout: 5))
        let started = Date()
        XCTAssertTrue(app.buttons["nowPlaying.wake"].waitForExistence(timeout: 45), "ambient after the chosen 30 seconds")
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 20, "not before the delay")
        press(.select, gap: 1)       // wake
        back { app.buttons["tv.status.nowPlaying"].exists }  // Back to the status screen
        press(.down)
        focus(five, pressing: .right)
        press(.select, gap: 2)       // restore the default
        XCTAssertTrue(five.isSelected)
    }

    /// ⋯ > Visualizer offers Aurora, Spectrum and Off; each choice is made from the remote.
    func testVisualizerMenu() {
        let app = launch(["-EnsembleTVSeedQueue", "YES", "-EnsembleTVOpenNowPlaying", "YES", "-ambientDelay", "600"])
        let playPause = app.buttons["nowPlaying.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 20))
        XCTAssertTrue(waitForFocus(playPause))
        XCTAssertFalse(app.buttons["nowPlaying.Visualizer"].exists, "the visualizer button moved into the menu")
        pause(3)
        press(.down)                 // secondary row
        let more = app.buttons["nowPlaying.more"]
        for _ in 0..<6 where !hasFocusWithin(more) { press(.right, gap: 0.7) }
        XCTAssertTrue(hasFocusWithin(more))
        let menuCells = app.collectionViews.cells
        func openVisualizerMenu() {
            press(.select, gap: 1.5)  // open the ⋯ menu
            press(.select, gap: 1.5)  // its Visualizer item
            XCTAssertEqual(menuCells.count, 3, "Aurora, Spectrum and Off")
        }
        func checkedIndex() -> Int? {
            (0..<menuCells.count).first { menuCells.element(boundBy: $0).images["checkmark"].exists }
        }
        func closeMenu() {
            for _ in 0..<3 where app.collectionViews.count > 0 { press(.menu, gap: 1.2) }
        }
        for index in [1, 2, 0] {      // Spectrum, Off, Aurora
            openVisualizerMenu()
            press(.down, times: index, gap: 0.8)  // focus starts on the first item
            press(.select, gap: 3)
            openVisualizerMenu()
            XCTAssertEqual(checkedIndex(), index, "the choice is checked")
            closeMenu()
        }
    }

    /// Focus on a queue row (which the shared card does not bind) still counts as engaged: ambient mode starts.
    func testAmbientStartsWithQueueRowFocused() {
        let app = launch(["-EnsembleTVSeedQueue", "YES", "-EnsembleTVOpenNowPlaying", "YES", "-ambientDelay", "8"])
        let playPause = app.buttons["nowPlaying.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 20))
        XCTAssertTrue(waitForFocus(playPause))
        let focusedRow = app.cells.matching(NSPredicate(format: "hasFocus == true"))
        press(.down)
        press(.right, times: 4)
        for _ in 0..<3 where focusedRow.count == 0 { press(.up, gap: 0.7) }
        XCTAssertEqual(focusedRow.count, 1, "a queue row has focus")
        XCTAssertTrue(app.buttons["nowPlaying.wake"].waitForExistence(timeout: 20), "the idle countdown ran while a row had focus")
    }
}
