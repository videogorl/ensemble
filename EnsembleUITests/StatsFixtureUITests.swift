import XCTest

/// Stats against the seeded in-memory data set (`-EnsembleAutomationFixture stats`, see `AutomationFixture`): no
/// account, network or secret, and it checks what only known data can prove. Simulator only; run it with
/// `scripts/run_stats_fixture_check.sh`.
final class StatsFixtureUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        #if !targetEnvironment(simulator)
        throw XCTSkip("The fixture runs on a simulator only")
        #endif
    }

    override func tearDownWithError() throws {
        if app.state != .notRunning { app.terminate() }
    }

    private func launch(_ fixture: String = "stats") {
        app.launchArguments = [
            "-EnsembleAutomationMode", "YES", "-EnsembleAutomationStartSurface", "home",
            "-EnsembleAutomationDisableAnimations", "YES", "-EnsembleAutomationFixture", fixture,
            "-isShuffleEnabled", "NO", "-isSmartMixEnabled", "NO", "-isAutoplayEnabled", "NO",
        ]
        app.launchEnvironment = ["ENSEMBLE_AUTOMATION_MODE": "1"]
        app.launch()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func openStats() throws {
        let tab = app.tabBars.buttons["Stats"]
        if tab.waitForExistence(timeout: 30) {
            tab.tap()
        } else {
            let more = app.tabBars.buttons["More"]
            XCTAssertTrue(more.waitForExistence(timeout: 30), "no Stats tab or More")
            more.tap()
            let row = app.cells.containing(.staticText, identifier: "Stats").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 15), "no Stats row under More")
            row.tap()
        }
        XCTAssertTrue(el("stats.screen").waitForExistence(timeout: 30), "Stats did not open")
    }

    private func scrollTo(_ id: String) {
        for _ in 0..<8 where !(el(id).exists && el(id).isHittable) { app.swipeUp() }
        for _ in 0..<16 where !(el(id).exists && el(id).isHittable) { app.swipeDown() }
    }

    /// The number in the hero's "N minutes".
    private func heroMinutes() -> Int? {
        let text = el("stats.hero.title").label
        guard let range = text.range(of: #"[0-9][0-9,]*(?= minutes)"#, options: .regularExpression) else { return nil }
        return Int(text[range].replacingOccurrences(of: ",", with: ""))
    }

    func testSeededStatsOpenAndNavigate() throws {
        launch()
        try openStats()
        // The seed lands a moment after launch; the hero appears once it has.
        XCTAssertTrue(el("stats.hero.title").waitForExistence(timeout: 30), "no hero: the fixture did not seed")

        // Every range has data (W and M are calendar periods, so M can hold less than W early in a month).
        var totals: [Int] = []
        for index in 0..<5 {
            el("stats.range").buttons.element(boundBy: index).tap()
            XCTAssertTrue(el("stats.hero.title").waitForExistence(timeout: 15))
            Thread.sleep(forTimeInterval: 1)
            totals.append(try XCTUnwrap(heroMinutes(), "range \(index) has no minutes: \(el("stats.hero.title").label)"))
        }
        XCTAssertTrue(totals.allSatisfy { $0 > 0 }, "every range has minutes: \(totals)")
        XCTAssertEqual(Array(totals.dropFirst(2)), totals.dropFirst(2).sorted(), "6M <= Y <= All: \(totals)")
        XCTAssertEqual(totals.last, SeededExpectations.allTimeMinutes, "the All hero equals the seeded total")

        // Top picks are the seeded ones.
        XCTAssertTrue(el("stats.artists.row.1").waitForExistence(timeout: 15))
        XCTAssertTrue(el("stats.artists.row.1").label.contains(SeededExpectations.topArtist), el("stats.artists.row.1").label)
        let artistRows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'stats.artists.row.'")).allElementsBoundByIndex
        XCTAssertFalse(artistRows.contains { $0.label.contains("Hidden Library") }, "a hidden library's artist is ranked: \(artistRows.map(\.label))")
        scrollTo("stats.songs.row.1")
        XCTAssertTrue(el("stats.songs.row.1").label.contains(SeededExpectations.topSong), el("stats.songs.row.1").label)
        scrollTo("stats.albums.row.1")
        XCTAssertTrue(el("stats.albums.row.1").label.contains(SeededExpectations.topAlbum), el("stats.albums.row.1").label)

        // A top album opens at its top.
        el("stats.albums.row.1").tap()
        XCTAssertTrue(app.staticTexts[SeededExpectations.topAlbum].firstMatch.waitForExistence(timeout: 15), "album page did not open")
        XCTAssertFalse(app.cells.allElementsBoundByIndex.contains { $0.isSelected }, "a track row is selected on the album page")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // A top artist opens that artist.
        scrollTo("stats.artists.row.1")
        el("stats.artists.row.1").tap()
        XCTAssertFalse(app.staticTexts["Artist not found"].waitForExistence(timeout: 8), "tapping the top artist shows Artist not found")
        XCTAssertTrue(app.staticTexts[SeededExpectations.topArtist].firstMatch.waitForExistence(timeout: 15), "artist page did not open")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Insights opens, and the reel opens and advances.
        scrollTo("stats.insights.seeAll")
        XCTAssertTrue(el("stats.insights.seeAll").waitForExistence(timeout: 30), "no Insights teaser: \(app.debugDescription.prefix(2500))")
        el("stats.insights.seeAll").tap()
        XCTAssertTrue(el("insights.screen").waitForExistence(timeout: 20), "Insights did not open")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        scrollTo("stats.highlights.open")
        el("stats.highlights.open").tap()
        XCTAssertTrue(el("stats.highlights.reel").waitForExistence(timeout: 20), "the reel did not open")
        let first = reelPage()
        XCTAssertFalse(first.isEmpty, "the reel shows no page")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        let advanced = NSPredicate { _, _ in !self.reelPage().isEmpty && self.reelPage() != first }
        wait(for: [expectation(for: advanced, evaluatedWith: nil)], timeout: 10)
        el("stats.highlights.close").tap()
        XCTAssertTrue(el("stats.screen").waitForExistence(timeout: 20))
    }

    private func reelPage() -> String {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'stats.highlights.page.'"))
            .firstMatch.identifier
    }

    func testEmptyAndSparseVariants() throws {
        launch("stats-empty")
        try openStats()
        XCTAssertTrue(el("stats.empty").waitForExistence(timeout: 30), "an empty log shows the empty state")
        app.terminate()

        launch("stats-sparse")
        try openStats()
        XCTAssertTrue(el("stats.hero.title").waitForExistence(timeout: 30), "three listens still make a hero")
    }
}

/// What the seeded set must produce, from `AutomationFixture`'s fixed generator.
private enum SeededExpectations {
    static let allTimeMinutes = 6964
    static let topArtist = "Aurora Vale"
    static let topSong = "Weather 2"
    static let topAlbum = "Aurora Vale II"
}
