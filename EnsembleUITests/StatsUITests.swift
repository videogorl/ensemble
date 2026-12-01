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
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone layout only")
        log("report file: \(reportURL.path)")
        launchApp()
        try waitForHistory()

        step("ITEM 1 Stats is reachable under More") { try item1Reachable() }
        step("ITEM 2 Home card opens Stats") { try item2HomeCard() }
        step("ITEM 3 range control and period stepper") { try item3Ranges() }
        step("ITEM 4 top sections for Year") { try item4TopSections() }
        step("ITEM 5 Top Songs page") { try item5SongsPage() }
        step("ITEM 6 Top Artists and Top Albums pages") { try item6EntryPages() }
        step("ITEM 7 Insights") { try item7Insights() }
        step("ITEM 8 empty state after Clear") { try item8Empty() }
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
        let card = el("home.yourWeek")
        check(card.waitForExistence(timeout: 60), "Home shows the Your Week card")
        log("Your Week card: \(card.label)")
        guard card.exists else { return }
        card.tap()
        check(el("stats.screen").waitForExistence(timeout: 20), "tapping the card opens Stats")
        check(heroNumber() != nil || el("stats.hero.title").waitForExistence(timeout: 20), "Stats from the card shows its hero")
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
            log("range \(name): period=\"\(title)\" minutes=\(numbers[name].map(String.init) ?? "none") hero=\"\(label("stats.hero.title"))\" prevEnabled=\(el("stats.period.previous").isEnabled) nextEnabled=\(el("stats.period.next").isEnabled)")
            if name == "All" {
                check(!el("stats.period.previous").isEnabled && !el("stats.period.next").isEnabled, "All has both steppers disabled")
            } else {
                check(!el("stats.period.next").isEnabled, "\(name): the current period's Next is disabled")
            }
        }
        check(Set(titles).count == titles.count, "the period label differs for every range: \(titles)")
        check(Set(numbers.values.compactMap { $0 }).count >= 2, "the hero number differs between ranges: \(numbers)")

        // Step back and forward on Month, which has an earlier month of plays.
        try tapRange(1)
        Thread.sleep(forTimeInterval: 2)
        let current = label("stats.period.title")
        let currentMinutes = heroNumber()
        check(el("stats.period.previous").isEnabled, "Month: Previous is enabled")
        el("stats.period.previous").tap()
        check(waitUntil(15) { self.label("stats.period.title") != current }, "Previous moves to an earlier month")
        Thread.sleep(forTimeInterval: 2)
        log("previous month: period=\"\(label("stats.period.title"))\" minutes=\(heroNumber().map(String.init) ?? "none")")
        check(el("stats.period.next").isEnabled, "after stepping back, Next is enabled")
        el("stats.period.next").tap()
        check(waitUntil(15) { self.label("stats.period.title") == current }, "Next returns to the current month")
        Thread.sleep(forTimeInterval: 2)
        check(heroNumber() == currentMinutes, "the current month's minutes are unchanged after stepping (\(currentMinutes.map(String.init) ?? "none"))")
        check(!el("stats.period.next").isEnabled, "Next is disabled again on the current month")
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
            for rank in 1...3 where el("stats.\(kind).row.\(rank)").exists { names.append(label("stats.\(kind).row.\(rank)")) }
            log("top \(kind) (Year): \(names)")
            check(names.count == 3, "top \(kind): three ranked entries found (\(names.count))")
        }
    }

    private func item5SongsPage() throws {
        try openStats()
        try tapRange(3)
        Thread.sleep(forTimeInterval: 3)
        guard scrollTo("stats.songs.seeAll") else { throw StepFailure("Top Songs See All not found") }
        el("stats.songs.seeAll").tap()
        check(app.cells.firstMatch.waitForExistence(timeout: 30), "the Top Songs page lists rows")
        Thread.sleep(forTimeInterval: 2)
        // Cell 0 is the page header (title, count, Play, Shuffle); ranked rows follow it.
        let firstCell = app.cells.element(boundBy: 1)
        let minutesLabel = cellText(firstCell)
        let labels = (1..<min(4, app.cells.count)).map { cellText(app.cells.element(boundBy: $0)) }
        log("Top Songs rows (Minutes): \(labels)")
        check(minutesLabel.contains("min"), "row 1 shows a minutes measure: \(minutesLabel)")
        check(minutesLabel.hasPrefix("1") || minutesLabel.contains("1,") || minutesLabel.contains("1 "), "row 1 shows its rank: \(minutesLabel)")

        let count = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' songs'")).allElementsBoundByIndex
            .compactMap { Int($0.label.replacingOccurrences(of: " songs", with: "").replacingOccurrences(of: ",", with: "")) }.first
        log("Top Songs header count: \(count.map(String.init) ?? "not found")")
        check((count ?? 101) <= 100, "at most 100 songs are ranked (\(count.map(String.init) ?? "header not found"))")

        let metric = el("stats.ranking.metric")
        if metric.exists {
            metric.buttons.element(boundBy: 1).tap()
            check(waitUntil(15) { self.cellText(self.app.cells.element(boundBy: 1)) != minutesLabel }, "the Plays switch changes the measure text")
            let plays = cellText(app.cells.element(boundBy: 1))
            log("Top Songs rows (Plays): \(plays)")
            check(plays.contains("play"), "row 1 shows a plays measure: \(plays)")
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
            el("stats.\(kind).seeAll").tap()
            let first = "stats.\(kind).row.1"
            check(waitFor(first, 30), "the \(kind) page lists ranked rows")
            Thread.sleep(forTimeInterval: 1)
            let rows = (1...3).filter { el("stats.\(kind).row.\($0)").exists }.map { label("stats.\(kind).row.\($0)") }
            log("\(kind) page rows (Minutes): \(rows)")
            let firstLabel = label(first)
            check(firstLabel.contains("min"), "\(kind) row 1 shows a measure: \(firstLabel)")
            check(firstLabel.hasPrefix("1"), "\(kind) row 1 shows its rank: \(firstLabel)")
            let metric = el("stats.ranking.metric")
            if metric.exists {
                metric.buttons.element(boundBy: 1).tap()
                check(waitUntil(15) { self.label(first) != firstLabel }, "\(kind): the Plays switch changes the measure")
                log("\(kind) row 1 (Plays): \(label(first))")
            }
            app.navigationBars.buttons.element(boundBy: 0).tap()
            check(el("stats.screen").waitForExistence(timeout: 15), "back on Stats from the \(kind) page")
        }
    }

    private func item7Insights() throws {
        try openStats()
        try tapRange(3)
        Thread.sleep(forTimeInterval: 3)
        // Insight cards load after the top lists; give them time before scrolling for the section.
        let insightsLoaded = waitUntil(90) { self.el("stats.insights.seeAll").exists }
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
        el("stats.insights.seeAll").tap()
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

        el(first).tap()
        check(waitFor("insights.detail", 20), "a card's detail page opens (\(first))")
        check(waitFor("insights.detail.number", 10), "the detail has its large number: \(label("insights.detail.number"))")
        check(el("insights.detail.chart").exists, "the detail has its chart")
        log("detail \(first): number=\(label("insights.detail.number"))")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Hide the card, and expect it to stay hidden after a relaunch.
        let kind = first.replacingOccurrences(of: "insights.card.", with: "")
        try setInsightVisible(kind, visible: false)
        check(!el(first).waitForExistence(timeout: 5), "\(kind) is hidden on Insights")
        app.terminate()
        launchApp()
        try openStats()
        guard scrollTo("stats.insights.seeAll") else { throw StepFailure("Insights See All not found after relaunch") }
        el("stats.insights.seeAll").tap()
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
        check(el(first).waitForExistence(timeout: 10), "\(kind) is shown again after restoring it")
    }

    private func item8Empty() throws {
        openLink("open?surface=profile")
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
        check(!el("home.yourWeek").waitForExistence(timeout: 10), "the Home card is gone")
        try openStats()
        check(app.staticTexts["Nothing to Show Yet"].waitForExistence(timeout: 20), "Stats shows its empty state")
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

    /// Selects a tab and returns to its first screen: a second tap pops the navigation stack.
    /// A table cell's visible text: its own label, or the texts inside it.
    private func cellText(_ cell: XCUIElement) -> String {
        guard cell.exists else { return "" }
        if !cell.label.isEmpty { return cell.label }
        return cell.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
    }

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
        guard el("stats.screen").waitForExistence(timeout: 30) else { throw StepFailure("Stats did not open") }
        check(true, "Stats opened")
    }

    private func tapRange(_ index: Int) throws {
        let control = el("stats.range")
        guard control.waitForExistence(timeout: 20) else { throw StepFailure("Range control not found") }
        control.buttons.element(boundBy: index).tap()
    }

    private func setInsightVisible(_ kind: String, visible: Bool) throws {
        guard waitFor("insights.edit", 15) else { throw StepFailure("Edit Cards button not found") }
        el("insights.edit").tap()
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
        let element = el(identifier)
        if !element.waitForExistence(timeout: 15) || !element.isHittable {
            for _ in 0..<6 where !(element.exists && element.isHittable) { app.swipeUp() }
        }
        check(element.exists, "\(identifier) found")
        element.tap()
    }

    // MARK: - Reading the app

    private func el(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func label(_ identifier: String) -> String {
        let element = el(identifier)
        return element.exists ? element.label : ""
    }

    private func require(_ identifier: String, timeout: TimeInterval) throws -> XCUIElement {
        let element = el(identifier)
        guard element.waitForExistence(timeout: timeout) else { throw StepFailure("\(identifier) not found") }
        return element
    }

    private func waitFor(_ identifier: String, _ timeout: TimeInterval) -> Bool {
        el(identifier).waitForExistence(timeout: timeout)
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
            if el(identifier).exists, el(identifier).isHittable { return true }
            app.swipeUp()
        }
        return el(identifier).exists
    }

    private func heroNumber() -> Int? {
        let text = label("stats.hero.title")
        guard let range = text.range(of: #"[0-9][0-9,]*(?= minutes)"#, options: .regularExpression) else { return nil }
        return Int(text[range].replacingOccurrences(of: ",", with: ""))
    }

    private func insightIdentifiers() -> [String] {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'insights.card.'"))
            .allElementsBoundByIndex.map(\.identifier)
    }

    private func probeFields(_ identifier: String, requiring key: String) -> [String: String] {
        guard let value = el(identifier).value as? String, value.contains("\(key)=") else { return [:] }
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
