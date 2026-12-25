import XCTest

/// Scripted walkthrough of the Stats screens on a simulator signed in by the DEBUG sign-in hook. Opt-in: needs
/// a Plex token in `TEST_RUNNER_ENSEMBLE_AUTOMATION_PLEX_TOKEN` (see `scripts/run_stats_check.sh`). The account
/// must have Plex play history, which the app imports after the first sync.
///
/// Each numbered item runs on its own: a failure is recorded and the walkthrough goes on, so one run reports
/// everything. Everything it reads (hero numbers, top names, labels) is written to the report file named by
/// `ENSEMBLE_STATS_LOG` (default: the temporary directory) and attached to the result as `report`.
/// Scrobbling is off for the launch, so playing a song here leaves no Plex history.
final class StatsUITests: XCTestCase {
    private static let tokenKey = "ENSEMBLE_AUTOMATION_PLEX_TOKEN"
    private static let rangeNames = ["W", "M", "6M", "Y", "All"]

    private struct StepFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private let app = XCUIApplication()
    private let started = Date()
    private var report: [String] = []
    private var reportURL: URL!

    override func setUpWithError() throws {
        continueAfterFailure = true
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment[Self.tokenKey] != nil,
            "Set TEST_RUNNER_\(Self.tokenKey) to a Plex token (see scripts/run_stats_check.sh)"
        )
        let path = ProcessInfo.processInfo.environment["ENSEMBLE_STATS_LOG"]
            ?? NSTemporaryDirectory() + "stats-report.txt"
        reportURL = URL(fileURLWithPath: path)
        try? FileManager.default.removeItem(at: reportURL)
        FileManager.default.createFile(atPath: path, contents: nil)
    }

    override func tearDownWithError() throws {
        guard reportURL != nil else { return }
        let attachment = XCTAttachment(string: report.joined(separator: "\n"))
        attachment.name = "report"
        attachment.lifetime = .keepAlways
        add(attachment)
        if app.state != .notRunning { app.terminate() }
    }

    func testStatsScreensWalkthrough() throws {
        try startSession()

        step("ITEM 1 Stats is reachable under More") { try item1Reachable() }
        step("ITEM 2 Home card opens Stats") { try item2HomeCard() }
        step("ITEM 3 range control and period stepper") { try item3Ranges() }
        step("ITEM 4 top sections for Year") { try item4TopSections() }
        step("ITEM 5 Top Songs page") { try item5SongsPage() }
        step("ITEM 6 Top Artists and Top Albums pages") { try item6EntryPages() }
        step("ITEM 7 Insights") { try item7Insights() }
        step("ITEM 8 empty state after Clear") { try item8Empty() }
    }

    /// Skips off-phone, launches signed in and waits for the history import: shared by every walkthrough.
    private func startSession() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone layout only")
        log("report file: \(reportURL.path)")
        launchApp()
        try waitForHistory()
    }

    // MARK: - Items

    private func item1Reachable() throws {
        try openStats(logRoute: true)
        let hero = try require("stats.hero.title", timeout: 60)
        let number = heroNumber()
        log("hero: \(hero.label)")
        check((number ?? 0) > 0, "hero shows a non-zero number of minutes (\(number.map(String.init) ?? "none"))")
    }

    private func item2HomeCard() throws {
        popToRoot("Feed")
        let card = app.statsElement("home.yourStats.week")
        check(card.waitForExistence(timeout: 60), "Home shows the Your Stats card")
        log("Your Stats card: \(card.label)")
        guard card.exists else { return }
        card.tap()
        check(app.statsElement("stats.screen").waitForExistence(timeout: 20), "tapping the card opens Stats")
        check(
            heroNumber() != nil || app.statsElement("stats.hero.title").waitForExistence(timeout: 20),
            "Stats from the card shows its hero")
        popToRoot("Feed")
    }

    private func item3Ranges() throws {
        try openStats()
        var titles: [String] = []
        var numbers: [String: Int] = [:]
        for (index, name) in Self.rangeNames.enumerated() {
            let before = label("stats.period.title")
            try tapRange(index)
            _ = waitUntil(12) { self.label("stats.period.title") != before }
            Thread.sleep(forTimeInterval: 2)
            let title = label("stats.period.title")
            titles.append(title)
            numbers[name] = heroNumber()
            log(
                "range \(name): period=\"\(title)\" minutes=\(numbers[name].map(String.init) ?? "none") hero=\"\(label("stats.hero.title"))\" prevExists=\(app.statsElement("stats.period.previous").exists) nextEnabled=\(app.statsElement("stats.period.next").exists && app.statsElement("stats.period.next").isEnabled)"
            )
            if name == "All" {
                // All time has no earlier period, so the pinned period bar is not shown.
                check(
                    !app.statsElement("stats.period.previous").exists && !app.statsElement("stats.period.next").exists,
                    "All has no period bar")
            } else {
                check(
                    !app.statsElement("stats.period.next").isEnabled, "\(name): the current period's Next is disabled")
                check(!title.hasPrefix("Past 7 days"), "\(name): the period label shows only dates (\(title))")
            }
        }
        check(Set(titles).count == titles.count, "the period label differs for every range: \(titles)")
        check(Set(numbers.values.compactMap { $0 }).count >= 2, "the hero number differs between ranges: \(numbers)")

        // Step back and forward on Month, which has an earlier month of plays.
        try tapRange(1)
        Thread.sleep(forTimeInterval: 2)
        let current = label("stats.period.title")
        let currentMinutes = heroNumber()
        check(app.statsElement("stats.period.previous").isEnabled, "Month: Previous is enabled")
        app.statsElement("stats.period.previous").tap()
        check(waitUntil(15) { self.label("stats.period.title") != current }, "Previous moves to an earlier month")
        Thread.sleep(forTimeInterval: 2)
        log("previous month: period=\"\(label("stats.period.title"))\" minutes=\(heroNumber().map(String.init) ?? "none")")
        check(app.statsElement("stats.period.next").isEnabled, "after stepping back, Next is enabled")
        app.statsElement("stats.period.next").tap()
        check(waitUntil(15) { self.label("stats.period.title") == current }, "Next returns to the current month")
        Thread.sleep(forTimeInterval: 2)
        check(heroNumber() == currentMinutes, "the current month's minutes are unchanged after stepping (\(currentMinutes.map(String.init) ?? "none"))")
        check(!app.statsElement("stats.period.next").isEnabled, "Next is disabled again on the current month")
    }

    private func item4TopSections() throws {
        try openStats()
        try tapRange(3)
        Thread.sleep(forTimeInterval: 3)
        log("Year: period=\"\(label("stats.period.title"))\" hero=\"\(label("stats.hero.title"))\"")
        for kind in ["artists", "songs", "albums"] {
            let first = "stats.\(kind).row.1"
            check(scrollTo(first), "Top \(kind) shows ranked entries")
            var names: [String] = []
            for rank in 1...3 where app.statsElement("stats.\(kind).row.\(rank)").exists {
                names.append(label("stats.\(kind).row.\(rank)"))
            }
            log("top \(kind) (Year): \(names)")
            check(names.count == 3, "top \(kind): three ranked entries found (\(names.count))")
        }
    }

    private func item5SongsPage() throws {
        try openStats()
        try tapRange(3)
        Thread.sleep(forTimeInterval: 3)
        guard scrollTo("stats.songs.seeAll") else { throw StepFailure("Top Songs See All not found") }
        app.statsElement("stats.songs.seeAll").tap()
        check(app.cells.firstMatch.waitForExistence(timeout: 30), "the Top Songs page lists rows")
        Thread.sleep(forTimeInterval: 2)
        // Cell 0 is the page header (title, count, Play, Shuffle); ranked rows follow it.
        let firstCell = app.cells.element(boundBy: 1)
        let minutesLabel = cellText(firstCell)
        let labels = (1..<min(4, app.cells.count)).map { cellText(app.cells.element(boundBy: $0)) }
        log("Top Songs rows (Minutes): \(labels)")
        check(minutesLabel.contains("min"), "row 1 shows a minutes measure: \(minutesLabel)")
        check(minutesLabel.range(of: #"\d+ min"#, options: .regularExpression) != nil && !minutesLabel.contains(" play"), "under Minutes a row carries a minutes figure and no plays figure: \(minutesLabel)")
        check(minutesLabel.hasPrefix("1") || minutesLabel.contains("1,") || minutesLabel.contains("1 "), "row 1 shows its rank: \(minutesLabel)")

        let count = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' songs'")).allElementsBoundByIndex
            .compactMap { Int($0.label.replacingOccurrences(of: " songs", with: "").replacingOccurrences(of: ",", with: "")) }.first
        log("Top Songs header count: \(count.map(String.init) ?? "not found")")
        check((count ?? 101) <= 100, "at most 100 songs are ranked (\(count.map(String.init) ?? "header not found"))")

        let metric = app.statsElement("stats.ranking.metric")
        if metric.exists {
            metric.buttons.element(boundBy: 1).tap()
            check(app.cells.element(boundBy: 1).exists, "the list still shows its first row right after the Plays switch")
            check(waitUntil(15) { self.cellText(self.app.cells.element(boundBy: 1)) != minutesLabel }, "the Plays switch changes the measure text")
            let plays = cellText(app.cells.element(boundBy: 1))
            log("Top Songs rows (Plays): \(plays)")
            check(plays.contains("play"), "row 1 shows a plays measure: \(plays)")
            check(plays.range(of: #"\d+ plays?"#, options: .regularExpression) != nil && !plays.contains(" min"), "under Plays a row carries a plays figure and no minutes figure: \(plays)")
            metric.buttons.element(boundBy: 0).tap()
            Thread.sleep(forTimeInterval: 2)
        } else {
            check(false, "the Minutes/Plays switch exists")
        }

        check(app.buttons.matching(NSPredicate(format: "label == 'Play' AND identifier != 'play.fill'")).firstMatch.exists, "Play button exists")
        check(app.buttons["Shuffle"].exists, "Shuffle button exists")
        let radio = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'radio'")).firstMatch
        check(radio.exists, "Radio button exists (\(radio.exists ? radio.label : "none"))")

        let before = playbackFields()
        app.buttons.matching(NSPredicate(format: "label == 'Play' AND identifier != 'play.fill'")).firstMatch.tap()
        let playing = waitUntil(90) { self.playbackFields()["state"] == "playing" && self.playbackFields()["id"] != before["id"] }
        let fields = playbackFields()
        log("after Play: state=\(fields["state"] ?? "") id=\(fields["id"] ?? "") count=\(fields["count"] ?? "") idx=\(fields["idx"] ?? "")")
        check(playing, "Play starts playback of a ranked song")
        check(fields["idx"] == "0", "playback starts at the first queue item (idx=\(fields["idx"] ?? ""))")
        openLink("transport?action=pause")
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    private func item6EntryPages() throws {
        try openStats()
        try tapRange(3)
        Thread.sleep(forTimeInterval: 3)
        for kind in ["artists", "albums"] {
            guard scrollTo("stats.\(kind).seeAll") else { throw StepFailure("Top \(kind) See All not found") }
            app.statsElement("stats.\(kind).seeAll").tap()
            let first = "stats.\(kind).row.1"
            check(waitFor(first, 30), "the \(kind) page lists ranked rows")
            Thread.sleep(forTimeInterval: 1)
            let rows = (1...3).filter { app.statsElement("stats.\(kind).row.\($0)").exists }.map {
                label("stats.\(kind).row.\($0)")
            }
            log("\(kind) page rows (Minutes): \(rows)")
            let firstLabel = label(first)
            check(firstLabel.range(of: #"\d+ min"#, options: .regularExpression) != nil && !firstLabel.contains("song play"), "\(kind) row 1 carries a minutes figure under Minutes: \(firstLabel)")
            check(firstLabel.hasPrefix("1"), "\(kind) row 1 shows its rank: \(firstLabel)")
            let metric = app.statsElement("stats.ranking.metric")
            if metric.exists {
                metric.buttons.element(boundBy: 1).tap()
                check(waitUntil(15) { self.label(first) != firstLabel }, "\(kind): the Plays switch changes the measure")
                let playsLabel = label(first)
                log("\(kind) row 1 (Plays): \(playsLabel)")
                check(playsLabel.range(of: #"\d+ song plays?"#, options: .regularExpression) != nil && !playsLabel.contains(" min"), "\(kind) row 1 carries a song-plays figure under Plays: \(playsLabel)")
            }
            app.navigationBars.buttons.element(boundBy: 0).tap()
            check(app.statsElement("stats.screen").waitForExistence(timeout: 15), "back on Stats from the \(kind) page")
        }
    }

    private func item7Insights() throws {
        try openStats()
        try tapRange(3)
        Thread.sleep(forTimeInterval: 3)
        // Insight cards load after the top lists; give them time before scrolling for the section.
        let insightsLoaded = waitUntil(90) { self.app.statsElement("stats.insights.seeAll").exists }
        log("insights section present after wait: \(insightsLoaded); insight ids: \(insightIdentifiers())")
        let statsIDs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'stats.'"))
            .allElementsBoundByIndex.map(\.identifier)
        log("stats identifiers: \(Set(statsIDs).sorted()); Insights text exists: \(app.staticTexts["Insights"].exists)")
        guard scrollTo("stats.insights.seeAll") else {
            let tail = app.staticTexts.allElementsBoundByIndex.suffix(12).map(\.label)
            throw StepFailure("Insights See All not found; last texts on screen: \(tail)")
        }
        let teaser = insightIdentifiers()
        log("teaser cards: \(teaser)")
        check(teaser.count == 2, "the Stats teaser shows two cards (\(teaser.count))")
        tapInsightsSeeAll()
        check(waitFor("insights.screen", 30), "Insights opens")
        Thread.sleep(forTimeInterval: 3)
        var kinds = Set(insightIdentifiers())
        for _ in 0..<6 {
            app.swipeUp()
            kinds.formUnion(insightIdentifiers())
        }
        for _ in 0..<6 { app.swipeDown() }
        let ordered = kinds.sorted()
        log("Insights cards present: \(ordered.map { $0.replacingOccurrences(of: "insights.card.", with: "") })")
        check(!ordered.isEmpty, "Insights lists cards (\(ordered.count))")
        guard let first = insightIdentifiers().first ?? ordered.first else { return }

        app.statsElement(first).tap()
        check(waitFor("insights.detail", 20), "a card's detail page opens (\(first))")
        check(waitFor("insights.detail.number", 10), "the detail has its large number: \(label("insights.detail.number"))")
        check(app.statsElement("insights.detail.chart").exists, "the detail has its chart")
        log("detail \(first): number=\(label("insights.detail.number"))")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Hide the card, and expect it to stay hidden after a relaunch.
        let kind = first.replacingOccurrences(of: "insights.card.", with: "")
        try setInsightVisible(kind, visible: false)
        check(!app.statsElement(first).waitForExistence(timeout: 5), "\(kind) is hidden on Insights")
        app.terminate()
        launchApp()
        try openStats()
        guard scrollTo("stats.insights.seeAll") else { throw StepFailure("Insights See All not found after relaunch") }
        tapInsightsSeeAll()
        check(waitFor("insights.screen", 30), "Insights opens after the relaunch")
        Thread.sleep(forTimeInterval: 3)
        var after = Set(insightIdentifiers())
        for _ in 0..<6 {
            app.swipeUp()
            after.formUnion(insightIdentifiers())
        }
        log("Insights cards after relaunch: \(after.sorted())")
        check(!after.contains(first), "\(kind) stays hidden after relaunching the app")
        for _ in 0..<6 { app.swipeDown() }
        try setInsightVisible(kind, visible: true)
        check(app.statsElement(first).waitForExistence(timeout: 10), "\(kind) is shown again after restoring it")
    }

    private func item8Empty() throws {
        openLink("open?surface=profile-storage")
        tapProfile("profile.listeningHistory.clear")
        let confirm = app.alerts.buttons["Clear Listening History"]
        check(confirm.waitForExistence(timeout: 10), "the Clear confirmation appears")
        confirm.tap()
        check(waitUntil(60) { self.listeningField("rows") == "0" }, "the log has no rows (rows=\(listeningField("rows") ?? "?"))")

        // Relaunch with the setting off for that launch, so no history import refills the log.
        app.terminate()
        launchApp(historyOff: true)
        Thread.sleep(forTimeInterval: 8)
        popToRoot("Feed")
        check(!app.statsElement("home.yourStats.week").waitForExistence(timeout: 10), "the Home card is gone")
        try openStats()
        check(app.staticTexts["Nothing to Show Yet"].waitForExistence(timeout: 20), "Stats shows its empty state")
    }

    // MARK: - Extras walkthrough

    func testStatsExtrasWalkthrough() throws {
        let shotsPath = ProcessInfo.processInfo.environment["ENSEMBLE_STATS_SHOTS"]
            ?? NSTemporaryDirectory() + "stats-shots"
        shotsDirectory = URL(fileURLWithPath: shotsPath, isDirectory: true)
        try FileManager.default.createDirectory(at: shotsDirectory, withIntermediateDirectories: true)
        log("screenshots: \(shotsDirectory.path)")
        try startSession()

        step("EXTRA 1 Feed: Your Stats card and its ordering") { try extra1YourStatsOrdering() }
        step("EXTRA 2 Stats Year: Play Highlights button") { try extra2StatsTop() }
        step("EXTRA 3 Highlights reel") { try extra3Reel() }
        step("EXTRA 4 Insights cards and details") { try extra4Insights() }
        step("EXTRA 5 Apple Music Replay shelf hidden") { try extra5ReplayShelf() }
        step("EXTRA 7 Stats Year, top to bottom") { try extra7FullPage() }
        step("EXTRA 8 Stats Month rankings and rank movement") { try extra8Rankings() }
    }

    private func extra1YourStatsOrdering() throws {
        popToRoot("Feed")
        let card = app.statsElement("home.yourStats.week")
        guard card.waitForExistence(timeout: 60) else { throw StepFailure("home.yourStats.week not found on the Feed") }
        Thread.sleep(forTimeInterval: 3)
        check(isYourStatsFirstOnFeed(), "the Your Stats heading and card are the first Feed section (card minY \(Int(card.frame.minY)), heading above it: \(yourStatsHeading(above: card) != nil))")
        shot("01-feed-your-week")

        let edit = app.buttons["Edit"]
        guard edit.waitForExistence(timeout: 20) else { throw StepFailure("the Feed's Edit button not found") }
        edit.tap()
        defer { closeOrderingSheet() }
        guard app.cells.firstMatch.waitForExistence(timeout: 20) else { throw StepFailure("the ordering sheet lists no rows") }
        Thread.sleep(forTimeInterval: 1)
        log("ordering rows: \(orderingRows())")
        check(orderingRowIsYourStats(0), "the ordering sheet lists Your Stats first")
        shot("02-ordering-sheet-your-week-first")

        guard drag(row: 0, toRow: 1) else {
            log("SKIP dragging Your Stats down: the reorder drag did not change the row order (rows now: \(orderingRows()))")
            return
        }
        check(!orderingRowIsYourStats(0) && orderingRowIsYourStats(1), "dragging moved Your Stats to the second row")
        shot("03-ordering-sheet-your-week-second")
        closeOrderingSheet()
        Thread.sleep(forTimeInterval: 2)
        check(
            app.statsElement("home.yourStats.week").waitForExistence(timeout: 20) && !isYourStatsFirstOnFeed(),
            "on the Feed the card is no longer first")
        shot("04-feed-your-week-second")

        app.buttons["Edit"].tap()
        guard app.cells.firstMatch.waitForExistence(timeout: 20) else { throw StepFailure("the ordering sheet did not reopen") }
        Thread.sleep(forTimeInterval: 1)
        guard drag(row: 1, toRow: 0) else { throw StepFailure("could not drag Your Stats back to the top (rows: \(orderingRows()))") }
        check(orderingRowIsYourStats(0), "dragging moved Your Stats back to the first row")
        closeOrderingSheet()
        Thread.sleep(forTimeInterval: 2)
        check(
            app.statsElement("home.yourStats.week").waitForExistence(timeout: 20) && isYourStatsFirstOnFeed(),
            "on the Feed the card is first again")
        shot("05-feed-your-week-restored")
    }

    private func extra2StatsTop() throws {
        try openStats()
        try tapRange(3)
        Thread.sleep(forTimeInterval: 3)
        log("Year: period=\"\(label("stats.period.title"))\"")
        shot("06-stats-year-top")
        check(waitFor("stats.highlights.open", 30), "the Play Highlights button exists (\(label("stats.highlights.open")))")
    }

    /// How long a reel page lasts (`ReelPageTimer.pageDuration`).
    private static let reelPageSeconds = 8.0

    private func extra3Reel() throws {
        try openStats()
        try tapRange(3)
        Thread.sleep(forTimeInterval: 3)
        guard scrollTo("stats.highlights.open") else { throw StepFailure("Play Highlights button not found") }
        app.statsElement("stats.highlights.open").tap()
        check(waitFor("stats.highlights.reel", 30), "the highlights reel opens")
        var seen: [String] = []
        var current = ""
        for _ in 0..<24 {
            guard waitUntil(15, { !self.app.statsReelPage().isEmpty }) else { break }
            let page = app.statsReelPage()
            if page != current {
                current = page
                seen.append(page)
                let name = page.replacingOccurrences(of: "stats.highlights.page.", with: "")
                // Let the cross-fade and the page's own entrance (about 2 s with the counter) finish before the shot.
                Thread.sleep(forTimeInterval: 2.4)
                log("reel page \(seen.count): \(page) label=\"\(label(page))\"")
                shot("07-reel-\(String(format: "%02d", seen.count))-\(name)")
                // The page, and the buttons on it, lie inside the window, with no side margin lost.
                let window = app.windows.firstMatch.frame
                for id in [page, "stats.highlights.close", "stats.highlights.sound", "stats.highlights.share"]
                where app.statsElement(id).exists {
                    let frame = app.statsElement(id).frame
                    check(frame.minX >= window.minX - 1 && frame.maxX <= window.maxX + 1,
                          "reel \(name): \(id) lies within the window (\(frame.minX) to \(frame.maxX) of \(window.width))")
                }
            }
            if page == "stats.highlights.page.summary" { break }
            let before = current
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
            _ = waitUntil(4) { self.app.statsReelPage() != before && !self.app.statsReelPage().isEmpty }
        }
        check(seen.count >= 3, "the reel showed at least three pages (\(seen.count))")
        check(seen.last == "stats.highlights.page.summary", "the reel reached the summary page (\(seen.last ?? "none"))")
        if seen.last == "stats.highlights.page.summary" {
            Thread.sleep(forTimeInterval: Self.reelPageSeconds + 2)
            check(
                app.statsReelPage() == "stats.highlights.page.summary",
                "the reel stays on summary and does not loop (\(app.statsReelPage()))")
        }
        check(app.statsElement("stats.highlights.share").exists, "the reel has its share button")
        check(
            app.statsElement("stats.highlights.sound").exists,
            "the reel has its speaker button (\(label("stats.highlights.sound")))")
        guard app.statsElement("stats.highlights.close").exists else {
            throw StepFailure("the reel's close button not found")
        }
        app.statsElement("stats.highlights.close").tap()
        check(
            waitFor("stats.screen", 20) && !app.statsElement("stats.highlights.reel").exists,
            "closing the reel returns to Stats")
    }

    private func extra4Insights() throws {
        try openStats()
        try tapRange(3)
        Thread.sleep(forTimeInterval: 3)
        _ = waitUntil(90) { self.app.statsElement("stats.insights.seeAll").exists }
        guard scrollTo("stats.insights.seeAll") else { throw StepFailure("Insights See All not found") }
        tapInsightsSeeAll()
        check(waitFor("insights.screen", 30), "Insights opens")
        Thread.sleep(forTimeInterval: 3)
        // Every card the Year range has, in list order.
        var ids: [String] = []
        for _ in 0..<9 {
            for id in insightIdentifiers() where !ids.contains(id) { ids.append(id) }
            app.swipeUp()
        }
        for _ in 0..<9 { app.swipeDown() }
        log("insight cards present: \(ids)")
        for expected in ["artistOrbit", "milestones"] {
            check(ids.contains("insights.card.\(expected)"), "insights.card.\(expected) is present for Year")
        }
        for (number, id) in ids.enumerated() {
            let kind = id.replacingOccurrences(of: "insights.card.", with: "")
            for _ in 0..<9 { app.swipeDown() }
            guard scrollFullyVisible(id) else { log("FAIL could not scroll \(id) fully into view"); XCTFail("could not scroll \(id) into view"); continue }
            Thread.sleep(forTimeInterval: 1)
            let prefix = "08-insight-\(String(format: "%02d", number + 1))-\(kind)"
            shot("\(prefix)-card")
            log("\(id) label: \(label(id))")
            app.statsElement(id).tap()
            check(waitFor("insights.detail", 20), "\(kind) detail opens")
            Thread.sleep(forTimeInterval: 2)
            shot("\(prefix)-detail")
            if kind == "artistOrbit" {
                // Tap a ring artist: it moves to the middle, the stats follow, and the button restores the top artist.
                for _ in 0..<4 where !app.statsElement("insights.orbit.node.2").isHittable { app.swipeDown() }
                app.statsElement("insights.orbit.node.2").tap()
                check(waitFor("insights.detail.orbitReset", 10), "tapping an orbit artist recentres it: \(label("insights.detail.number"))")
                Thread.sleep(forTimeInterval: 1.5)
                shot("\(prefix)-recentred")
                check(app.statsElement("insights.detail.orbitReset").exists, "a way back to the top artist is offered")
            }
            // On to what made the number up.
            // The breakdown's top edge under the pinned bar. If that did not move the page, swipe.
            let breakdown = app.statsElement("insights.detail.breakdown")
            let startY = breakdown.exists ? breakdown.frame.minY : 0
            let barBottom =
                (app.statsElement("stats.period.title").exists
                    ? app.statsElement("stats.period.title").frame.maxY + 8 : app.navigationBars.firstMatch.frame.maxY)
                + 8
            _ = scrollTo("insights.detail.breakdown")
            for _ in 0..<6 where breakdown.exists && abs(breakdown.frame.minY - barBottom) > 30 { scrollContent(by: breakdown.frame.minY - barBottom) }
            if breakdown.exists, abs(breakdown.frame.minY - startY) < 5 { app.swipeUp() }
            Thread.sleep(forTimeInterval: 1)
            shot("\(prefix)-detail-scrolled")
            // The end of a long list.
            var previousEnd: Data?
            for _ in 0..<12 {
                app.swipeUp()
                Thread.sleep(forTimeInterval: 0.6)
                let png = XCUIScreen.main.screenshot().pngRepresentation
                if png == previousEnd { break }
                previousEnd = png
            }
            shot("\(prefix)-detail-end")
            if kind == "listeningTime" {
                // The days-listened calendar grid between the pinned bar and the mini player.
                for _ in 0..<6 { scrollContent(by: -250) }
                if scrollFullyVisible("insights.detail.calendar") {
                    Thread.sleep(forTimeInterval: 1)
                    shot("\(prefix)-calendar")
                } else {
                    check(false, "the calendar grid scrolled into view")
                }
            }
            if kind == "artistOrbit" {
                for _ in 0..<12 where !app.statsElement("insights.detail.orbitReset").isHittable { app.swipeDown() }
                liftClearOfMiniPlayer("insights.detail.orbitReset")
                app.statsElement("insights.detail.orbitReset").tap()
                check(
                    waitUntil(5) { !self.app.statsElement("insights.detail.orbitReset").exists },
                    "Back to the top artist restores the orbit")
            }
            app.navigationBars.buttons.element(boundBy: 0).tap()
            check(waitFor("insights.screen", 15), "back on Insights from \(kind)")
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    private func extra5ReplayShelf() throws {
        try openStats()
        try tapRange(3)
        Thread.sleep(forTimeInterval: 5)
        var appeared = app.statsElement("stats.replay").exists
        for _ in 0..<8 {
            app.swipeUp()
            appeared = appeared || app.statsElement("stats.replay").exists
        }
        check(!appeared, "stats.replay is absent (no Apple Music source), so the shelf hides itself")
    }

    private func extra7FullPage() throws {
        try openStats()
        try tapRange(3)
        Thread.sleep(forTimeInterval: 3)
        _ = waitUntil(90) { self.app.statsElement("stats.insights.seeAll").exists }
        // Scroll to the true end of the page: two screenshots in a row are identical.
        var previous: Data?
        for _ in 0..<24 {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
            let png = XCUIScreen.main.screenshot().pngRepresentation
            if png == previous { break }
            previous = png
        }
        // The bar's container is not always an element of its own; its date label always is.
        let pinned = app.statsElement("stats.period.title")
        let navBottom = app.navigationBars.firstMatch.frame.maxY
        let pinnedTop = pinned.exists ? pinned.frame.minY : -1
        check(pinned.exists && pinnedTop >= navBottom - 4 && pinnedTop < navBottom + 40, "the period bar stays pinned under the navigation bar while the page is scrolled (label minY \(Int(pinnedTop)), nav bottom \(Int(navBottom)))")
        if let last = insightIdentifiers().last {
            check(
                app.statsElement(last).frame.maxY <= visibleBottom + 1,
                "the Insights teaser's last card ends above the mini player (\(Int(app.statsElement(last).frame.maxY)) vs \(Int(visibleBottom)))"
            )
        }
        shot("09-stats-year-end")
    }

    /// Month has an earlier month, so rank movement shows: each Top section clear of the mini player, then
    /// the See All pages for artists and songs ranked by minutes and by plays.
    private func extra8Rankings() throws {
        try openStats()
        try tapRange(1)
        Thread.sleep(forTimeInterval: 5)
        for (name, id, heading) in [("artists", "stats.artists.row.1", "Top Artists"), ("songs", "stats.songs.row.4", "Top Songs"), ("albums", "stats.albums.row.1", "Top Albums")] {
            guard scrollTo(id) else { log("FAIL could not scroll \(id) into view"); XCTFail("could not scroll \(id) into view"); continue }
            // The section's heading just under the pinned bar, so the whole section is above the mini player.
            let title = app.staticTexts[heading].firstMatch
            let top =
                (app.statsElement("stats.period.title").exists
                    ? app.statsElement("stats.period.title").frame.maxY + 8 : app.navigationBars.firstMatch.frame.maxY)
                + 8
            for _ in 0..<6 where title.exists && abs(title.frame.minY - top) > 24 { scrollContent(by: title.frame.minY - top) }
            Thread.sleep(forTimeInterval: 1)
            shot("10-stats-month-top-\(name)")
        }
        for name in ["artists", "songs"] {
            for _ in 0..<12 { app.swipeDown() }
            guard scrollTo("stats.\(name).seeAll") else { throw StepFailure("stats.\(name).seeAll not found") }
            app.statsElement("stats.\(name).seeAll").tap()
            check(app.cells.firstMatch.waitForExistence(timeout: 30), "the \(name) ranking lists rows")
            Thread.sleep(forTimeInterval: 4)
            shot("11-ranking-\(name)-minutes")
            let metric = app.statsElement("stats.ranking.metric")
            if metric.exists {
                metric.buttons.element(boundBy: 1).tap()
                check(app.cells.element(boundBy: 1).exists, "the \(name) list still shows rows right after the Plays switch")
                Thread.sleep(forTimeInterval: 1.5)
                shot("11-ranking-\(name)-plays")
                metric.buttons.element(boundBy: 0).tap()
            }
            app.navigationBars.buttons.element(boundBy: 0).tap()
            check(waitFor("stats.screen", 15), "back on Stats from the \(name) ranking")
        }
    }

    // MARK: - Extras helpers

    private var shotsDirectory: URL!

    /// The lowest screen point content can be seen at: above the mini player and the tab bar.
    private var visibleBottom: CGFloat {
        var bottom = app.windows.firstMatch.frame.maxY
        let miniPlayer = app.statsElement("miniPlayer.open")
        if miniPlayer.exists { bottom = min(bottom, miniPlayer.frame.minY) }
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists { bottom = min(bottom, tabBar.frame.minY) }
        return bottom - 12
    }

    /// Drags the content up by `points` (down when negative).
    private func scrollContent(by points: CGFloat) {
        let height = app.windows.firstMatch.frame.height
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6 - points / height))
        start.press(forDuration: 0.05, thenDragTo: end)
        Thread.sleep(forTimeInterval: 0.6)
    }

    /// Scrolls so the whole element sits between the pinned bar (or navigation bar) and the mini player.
    /// An element taller than that window is aligned to its top edge instead.
    private func scrollFullyVisible(_ identifier: String) -> Bool {
        guard scrollTo(identifier) else { return false }
        var top = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY : 0
        if app.statsElement("stats.period.title").exists {
            top = max(top, app.statsElement("stats.period.title").frame.maxY + 8)
        }
        top += 8
        let bottom = visibleBottom
        func isPlaced(_ frame: CGRect) -> Bool {
            frame.minY >= top - 2 && (frame.maxY <= bottom || frame.height > bottom - top)
        }
        for _ in 0..<8 {
            let frame = app.statsElement(identifier).frame
            if isPlaced(frame) { return true }
            if frame.minY < top {
                scrollContent(by: -min(top - frame.minY, 300))
            } else {
                // Bring the bottom up, but never past aligning the top for a tall element.
                let needed = frame.height > bottom - top ? frame.minY - top : frame.maxY - bottom + 8
                scrollContent(by: min(needed, 300))
            }
        }
        return isPlaced(app.statsElement(identifier).frame)
    }

    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let url = shotsDirectory.appendingPathComponent("\(name).png")
        do { try png.write(to: url) } catch { log("FAIL could not save \(url.path): \(error)") }
        log("screenshot \(name).png")
    }

    /// The "Your Stats" section heading just above the card.
    private func yourStatsHeading(above card: XCUIElement) -> XCUIElement? {
        let cardFrame = card.frame
        return app.staticTexts.matching(NSPredicate(format: "label == 'Your Stats'")).allElementsBoundByIndex.first {
            $0.exists && $0.frame.maxY <= cardFrame.minY + 1 && !cardFrame.contains($0.frame)
        }
    }

    /// True when the Your Stats heading and card come before every other Feed section: no text sits
    /// between the navigation bar and the heading (the next section's heading is below the card).
    private func isYourStatsFirstOnFeed() -> Bool {
        let card = app.statsElement("home.yourStats.week")
        guard card.exists, let heading = yourStatsHeading(above: card) else { return false }
        let navBottom = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY : 0
        let headingFrame = heading.frame
        let above = app.staticTexts.allElementsBoundByIndex.filter {
            $0.exists && $0.frame.minY > navBottom && $0.frame.maxY <= headingFrame.minY + 1
        }
        return above.isEmpty
    }

    private func orderingRows() -> [String] {
        app.cells.allElementsBoundByIndex.map(cellText)
    }

    private func orderingRowIsYourStats(_ index: Int) -> Bool {
        let cells = app.cells
        guard index < cells.count else { return false }
        return cellText(cells.element(boundBy: index)).contains("Your Stats")
    }

    /// Press-and-drags one ordering row's reorder handle onto another row; true if the order changed.
    private func drag(row: Int, toRow: Int) -> Bool {
        let cells = app.cells
        guard row < cells.count, toRow < cells.count else { return false }
        let source = cells.element(boundBy: row)
        let target = cells.element(boundBy: toRow)
        let handle = source.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Reorder'")).firstMatch
        let start = handle.exists ? handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            : source.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
        // Aim past the target's centre so the move lands on the far side of it.
        let end = target.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: toRow > row ? 0.9 : 0.1))
        let before = orderingRows()
        start.press(forDuration: 1.0, thenDragTo: end)
        return waitUntil(5) { self.orderingRows() != before }
    }

    private func closeOrderingSheet() {
        let done = app.buttons["Done"]
        if done.exists { done.tap() }
        Thread.sleep(forTimeInterval: 1)
    }

    // MARK: - Launch and navigation

    private func launchApp(historyOff: Bool = false) {
        app.launchArguments = [
            "-EnsembleAutomationMode", "YES", "-EnsembleAutomationStartSurface", "home",
            "-EnsembleAutomationDisableAnimations", "YES",
            "-isShuffleEnabled", "NO", "-isSmartMixEnabled", "NO", "-isAutoplayEnabled", "NO",
            // Plays here must not reach the real library's play history.
            "-scrobblingEnabled", "NO", "-focusScrobblingOverride", "0",
        ] + (historyOff ? ["-listeningHistoryEnabled", "NO"] : [])
        app.launchEnvironment = [
            "ENSEMBLE_AUTOMATION_MODE": "1",
            Self.tokenKey: ProcessInfo.processInfo.environment[Self.tokenKey] ?? "",
        ]
        app.launch()
        log("launched\(historyOff ? " with the history switch off" : "")")
        _ = waitUntil(120) { ["signedIn", "existing"].contains(self.listeningField("signin") ?? "") }
        log("signin=\(listeningField("signin") ?? "no probe")")
    }

    /// Waits for the first sync and for the history import to stop growing.
    private func waitForHistory() throws {
        var sawSyncing = false
        let synced = waitUntil(900) {
            sawSyncing = sawSyncing || self.listeningField("syncing") == "1"
            return sawSyncing && self.listeningField("syncing") == "0"
        }
        log("first sync finished: \(synced)")
        guard waitUntil(180, { (Int(self.listeningField("plexHistory") ?? "") ?? 0) > 0 }) else {
            throw XCTSkip("No imported plexHistory rows: \(listeningField("signin") ?? "?")")
        }
        var count = Int(listeningField("plexHistory") ?? "") ?? 0
        var stableSince = Date()
        let deadline = Date().addingTimeInterval(900)
        while Date().timeIntervalSince(stableSince) < 20, Date() < deadline {
            Thread.sleep(forTimeInterval: 1)
            let now = Int(listeningField("plexHistory") ?? "") ?? count
            if now != count { count = now; stableSince = Date() }
        }
        log("imported plexHistory rows: \(count)")
    }

    private func tab(_ name: String) -> XCUIElement { app.tabBars.buttons[name] }

    /// A table cell's visible text: its own label, or the texts inside it.
    private func cellText(_ cell: XCUIElement) -> String {
        guard cell.exists else { return "" }
        if !cell.label.isEmpty { return cell.label }
        return cell.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
    }

    /// Selects a tab and returns to its first screen: a second tap pops the navigation stack.
    private func popToRoot(_ name: String) {
        let button = tab(name)
        guard button.waitForExistence(timeout: 20) else { return }
        button.tap()
        Thread.sleep(forTimeInterval: 0.7)
        button.tap()
        Thread.sleep(forTimeInterval: 0.7)
    }

    private func openStats(logRoute: Bool = false) throws {
        if tab("Stats").exists {
            if logRoute { log("Stats is a tab bar item") }
            popToRoot("Stats")
        } else {
            popToRoot("More")
            let row = app.cells.containing(.staticText, identifier: "Stats").firstMatch
            guard row.waitForExistence(timeout: 15) else { throw StepFailure("No Stats row under More") }
            if logRoute {
                log("More rows: \(app.cells.allElementsBoundByIndex.map(\.label))")
                let section = app.staticTexts["Other"].exists
                check(section, "More has an Other section")
            }
            row.tap()
        }
        guard app.statsElement("stats.screen").waitForExistence(timeout: 30) else {
            throw StepFailure("Stats did not open")
        }
        check(true, "Stats opened")
    }

    private func tapRange(_ index: Int) throws {
        let control = app.statsElement("stats.range")
        guard control.waitForExistence(timeout: 20) else { throw StepFailure("Range control not found") }
        control.buttons.element(boundBy: index).tap()
    }

    /// Taps Insights' See All and, if the screen does not open, finds the link again and taps it once more. The
    /// Stats page re-lays itself out as Apple Music's catalog cards join the teaser after a cold launch, which can
    /// swallow a tap made in the middle of it.
    private func tapInsightsSeeAll() {
        for _ in 0..<3 {
            guard scrollTo("stats.insights.seeAll") else { return }
            liftClearOfMiniPlayer("stats.insights.seeAll")
            app.statsElement("stats.insights.seeAll").tap()
            if waitFor("insights.screen", 8) { return }
            log("See All did not open Insights; trying again")
        }
    }

    /// The mini player floats over the bottom of the screen and takes a tap aimed under it.
    private func liftClearOfMiniPlayer(_ identifier: String) {
        guard app.statsElement(identifier).frame.maxY > app.windows.firstMatch.frame.maxY - 220 else { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
    }

    private func setInsightVisible(_ kind: String, visible: Bool) throws {
        guard waitFor("insights.edit", 15) else { throw StepFailure("Edit Cards button not found") }
        app.statsElement("insights.edit").tap()
        let toggle = app.switches["insights.edit.visible.\(kind)"]
        guard toggle.waitForExistence(timeout: 15) else { throw StepFailure("No visibility switch for \(kind)") }
        if (toggle.value as? String == "1") != visible {
            // A tap on the row can land on its label or its reorder handle; tap the switch inside it.
            let inner = toggle.switches.firstMatch
            (inner.exists ? inner : toggle).tap()
            _ = waitUntil(5) { (toggle.value as? String == "1") == visible }
        }
        check(toggle.value as? String == (visible ? "1" : "0"), "\(kind) switch is \(visible ? "on" : "off")")
        app.buttons["Done"].tap()
        Thread.sleep(forTimeInterval: 1)
    }

    private func tapProfile(_ identifier: String) {
        let element = app.statsElement(identifier)
        if !element.waitForExistence(timeout: 15) || !element.isHittable {
            for _ in 0..<6 where !(element.exists && element.isHittable) { app.swipeUp() }
        }
        check(element.exists, "\(identifier) found")
        element.tap()
    }

    // MARK: - Reading the app

    private func label(_ identifier: String) -> String {
        let element = app.statsElement(identifier)
        return element.exists ? element.label : ""
    }

    private func require(_ identifier: String, timeout: TimeInterval) throws -> XCUIElement {
        let element = app.statsElement(identifier)
        guard element.waitForExistence(timeout: timeout) else { throw StepFailure("\(identifier) not found") }
        return element
    }

    private func waitFor(_ identifier: String, _ timeout: TimeInterval) -> Bool {
        app.statsElement(identifier).waitForExistence(timeout: timeout)
    }

    @discardableResult
    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return condition()
    }

    /// Swipes up until the element is on screen.
    private func scrollTo(_ identifier: String) -> Bool {
        for _ in 0..<10 {
            if app.statsElement(identifier).exists, app.statsElement(identifier).isHittable { return true }
            app.swipeUp()
        }
        return app.statsElement(identifier).exists
    }

    private func heroNumber() -> Int? {
        statsHeroMinutes(in: label("stats.hero.title"))
    }

    private func insightIdentifiers() -> [String] {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'insights.card.'"))
            .allElementsBoundByIndex.map(\.identifier)
    }

    private func probeFields(_ identifier: String, requiring key: String) -> [String: String] {
        guard let value = app.statsElement(identifier).value as? String, value.contains("\(key)=") else { return [:] }
        return Dictionary(value.split(separator: "|").compactMap { part in
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return pair.count == 2 ? (String(pair[0]), String(pair[1])) : nil
        }, uniquingKeysWith: { $1 })
    }

    private func listeningField(_ key: String) -> String? {
        probeFields("automation.listening.probe", requiring: "rows")[key]
    }

    private func playbackFields() -> [String: String] {
        probeFields("automation.playback.probe", requiring: "state")
    }

    private func openLink(_ route: String) {
        XCUIDevice.shared.system.open(URL(string: "ensemble://debug/\(route)")!)
        log("link \(route)")
    }

    // MARK: - Reporting

    private func step(_ name: String, _ body: () throws -> Void) {
        log("== \(name)")
        do { try body() } catch {
            XCTFail("\(name): \(error)")
            log("FAIL \(name): \(error)")
        }
    }

    private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            log("PASS \(message)")
        } else {
            XCTFail(message)
            log("FAIL \(message)")
        }
    }

    private func log(_ message: String) {
        let line = String(format: "[%7.1f] %@", Date().timeIntervalSince(started), message)
        report.append(line)
        print("STATS \(line)")
        if let handle = try? FileHandle(forWritingTo: reportURL) {
            handle.seekToEndOfFile()
            handle.write(Data((line + "\n").utf8))
            try? handle.close()
        }
    }
}

extension XCUIApplication {
    func statsElement(_ identifier: String) -> XCUIElement {
        descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func statsReelPage() -> String {
        descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'stats.highlights.page.'"))
            .firstMatch.identifier
    }
}

func statsHeroMinutes(in text: String) -> Int? {
    guard let range = text.range(of: #"[0-9][0-9,]*(?= minutes)"#, options: .regularExpression) else { return nil }
    return Int(text[range].replacingOccurrences(of: ",", with: ""))
}
