import XCTest

final class EnsembleLaunchUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testToastOverlayInteractions() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-EnsembleAutomationMode", "YES", "-EnsembleAutomationToast"]
        app.launch()
        defer { app.terminate() }

        let showToast = app.buttons["toast.fixture.root.show"]
        XCTAssertTrue(showToast.waitForExistence(timeout: 20))
        showToast.tap()
        let toast = app.staticTexts["Interaction test"].firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        let banner = app.descendants(matching: .any)["toast.banner"].firstMatch
        let coveredPoint = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: banner.frame.midX, dy: banner.frame.midY)
        )
        toast.swipeRight()
        XCTAssertTrue(toast.exists, "Right swipe must not dismiss the toast")
        let before = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        before.name = "toast-before-left-swipe"
        before.lifetime = .keepAlways
        add(before)
        toast.swipeLeft()
        XCTAssertTrue(toast.waitForNonExistence(timeout: 3), "Left swipe must dismiss the persistent toast")
        XCTAssertTrue(app.staticTexts["No action"].exists, "Swiping must not invoke the action")
        XCTAssertTrue(app.staticTexts["Behind taps: 0"].exists)
        let after = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        after.name = "toast-after-left-swipe"
        after.lifetime = .keepAlways
        add(after)

        coveredPoint.tap()
        XCTAssertTrue(app.staticTexts["Behind taps: 1"].exists, "The covered control must be tappable without a toast")
        showToast.tap()
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        // The corners and padding must consume taps even outside the capsule's content shape.
        for offset in [CGVector(dx: 0.01, dy: 0.01), CGVector(dx: 0.99, dy: 0.99)] {
            banner.coordinate(withNormalizedOffset: offset).tap()
            XCTAssertTrue(app.staticTexts["Behind taps: 1"].exists, "Toast taps must not activate the covered control")
            if !toast.exists {
                showToast.tap()
                XCTAssertTrue(banner.waitForExistence(timeout: 5))
            }
        }
        app.buttons["Outside button"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Outside confirmed"].exists)
        XCTAssertTrue(toast.exists, "Outside touches must pass through without dismissing the toast")
        app.buttons["Open sheet"].tap()
        let sheetShowToast = app.buttons["toast.fixture.sheet.show"]
        XCTAssertTrue(sheetShowToast.waitForExistence(timeout: 3))
        XCTAssertTrue(toast.exists, "Toast must stay above the sheet")
        app.buttons["Confirm"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Action confirmed"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(toast.exists)

        sheetShowToast.tap()
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        toast.tap()
        XCTAssertTrue(app.staticTexts["No action"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(toast.exists)
    }

    func testAppLaunchesToReachableRootSurface() throws {
        let app = XCUIApplication()
        app.launch()

        XCTAssertEqual(app.state, .runningForeground)

        let rootSurface = app.staticTexts["Nothing Playing"]
            .firstMatch
            .waitForExistence(timeout: 20)
            || app.navigationBars.firstMatch.waitForExistence(timeout: 20)
            || app.tabBars.firstMatch.waitForExistence(timeout: 20)

        XCTAssertTrue(rootSurface, "Expected Ensemble to expose a root surface after launch.")
    }

    func testSearchPinReorderPersistsAfterRelaunch() throws {
        guard #available(iOS 27.0, *) else {
            throw XCTSkip("Native pin reordering requires iOS 27")
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "-EnsembleAutomationMode", "YES",
            "-EnsembleAutomationStartSurface", "search"
        ]
        app.launch()
        defer { app.terminate() }

        let pins = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "search.pin."))
        XCTAssertTrue(pins.firstMatch.waitForExistence(timeout: 20))
        let visiblePins = pins.allElementsBoundByIndex.filter(\.isHittable).sorted {
            if abs($0.frame.minY - $1.frame.minY) > 1 {
                return $0.frame.minY < $1.frame.minY
            }
            return $0.frame.minX < $1.frame.minX
        }
        XCTAssertGreaterThanOrEqual(visiblePins.count, 2, "Requires at least two visible pinned items")
        let firstID = visiblePins[0].identifier
        let secondID = visiblePins[1].identifier
        let first = pins.matching(NSPredicate(format: "identifier == %@", firstID)).firstMatch
        let second = pins.matching(NSPredicate(format: "identifier == %@", secondID)).firstMatch
        XCTAssertEqual(first.frame.minY, second.frame.minY, accuracy: 1, "Requires two pins in the first row")

        second.press(forDuration: 1, thenDragTo: first)
        let reordered = NSPredicate { _, _ in second.frame.minX < first.frame.minX }
        expectation(for: reordered, evaluatedWith: app)
        waitForExpectations(timeout: 10)

        app.terminate()
        app.launch()
        XCTAssertTrue(second.waitForExistence(timeout: 20))
        XCTAssertLessThan(second.frame.minX, first.frame.minX)

        first.press(forDuration: 1, thenDragTo: second)
        let restored = NSPredicate { _, _ in first.frame.minX < second.frame.minX }
        expectation(for: restored, evaluatedWith: app)
        waitForExpectations(timeout: 10)
    }

    func testNativeBrowseRetainsScrolledItemAcrossSections() throws {
        guard #available(iOS 18.0, *), UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Native browse requires iPadOS 18 or later")
        }
        let app = XCUIApplication()
        let surfaces = [
            ("artists", "sidebar.library.artists"),
            ("genres", "sidebar.library.genres"),
            ("playlists", "sidebar.library.playlists")
        ]
        for (surface, sidebarID) in surfaces {
            app.launchArguments = [
                "-EnsembleAutomationMode", "YES",
                "-EnsembleAutomationStartSurface", surface
            ]
            app.launch()
            let browser = app.scrollViews["browse.\(surface)"].firstMatch
            XCTAssertTrue(browser.waitForExistence(timeout: 30), "Requires a populated \(surface) library")
            XCUIDevice.shared.orientation = .portrait
            XCUIDevice.shared.orientation = .landscapeLeft
            let landscape = NSPredicate { _, _ in app.frame.width > app.frame.height }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: landscape, object: app)], timeout: 10), .completed)
            if let field = app.searchFields.allElementsBoundByIndex.first,
               let value = field.value as? String, !value.isEmpty, !value.hasPrefix("Filter") {
                field.tap()
                field.buttons["Clear text"].tap()
                if app.buttons["Cancel"].isHittable { app.buttons["Cancel"].tap() }
            }
            browser.swipeUp()
            browser.swipeUp()
            let visibleRows = browser.buttons.allElementsBoundByIndex.filter {
                $0.isHittable && $0.frame.minY >= browser.frame.minY + 60
                    && $0.frame.maxY < browser.frame.maxY - 80
            }
            let row = try XCTUnwrap(visibleRows.first, "Expected scrolled \(surface) rows")
            let label = row.label
            let initialY = row.frame.minY
            let initialX = row.frame.minX
            row.tap()
            let selectedRow = browser.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
            XCTAssertLessThan(abs(selectedRow.frame.minY - initialY), 100, "Selection moved the \(surface) browser")

            app.buttons["sidebar.library.albums"].tap()
            XCTAssertTrue(app.navigationBars["Albums"].waitForExistence(timeout: 10))
            let sidebar = app.descendants(matching: .any).matching(identifier: "sidebar.browse").firstMatch
            for _ in 0..<5 where !app.buttons[sidebarID].isHittable {
                sidebar.swipeUp(velocity: .slow)
            }
            app.buttons[sidebarID].press(forDuration: 0.08)
            let returnedScreenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            returnedScreenshot.name = "native-\(surface)-returned"
            returnedScreenshot.lifetime = .keepAlways
            add(returnedScreenshot)
            XCTAssertTrue(app.navigationBars[surface.capitalized].waitForExistence(timeout: 10))
            XCTAssertTrue(browser.waitForExistence(timeout: 10))
            let restoredRow = browser.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
            let restored = NSPredicate { _, _ in restoredRow.exists && restoredRow.isHittable }
            XCTAssertEqual(
                XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: app)], timeout: 10),
                .completed, "Lost scrolled \(surface) item: \(label)"
            )
            XCTAssertLessThan(abs(restoredRow.frame.minY - initialY), 100, "Unexpected scroll jump in \(surface)")
            XCTAssertLessThan(abs(restoredRow.frame.minX - initialX), 8, "Shifted \(surface) rows sideways")
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = "native-\(surface)-scroll-restored"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testNativeBrowseRotation() throws {
        guard #available(iOS 18.0, *), UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Native browse requires iPadOS 18 or later")
        }
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-EnsembleAutomationMode", "YES",
            "-EnsembleAutomationSimulateOffline", "YES",
            "-EnsembleAutomationStartSurface", "artists"
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["Select an Artist"].waitForExistence(timeout: 30))
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            let landscape = orientation == .landscapeLeft
            let resized = NSPredicate { _, _ in
                (app.frame.width > app.frame.height) == landscape
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: resized, object: app)], timeout: 10), .completed)
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = landscape ? "native-artists-landscape" : "native-artists-portrait"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "native-landscape-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        // In landscape the outer sidebar stays put while the section changes column count.
        if !app.buttons["sidebar.library.albums"].isHittable {
            app.buttons["Show Sidebar"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.buttons["sidebar.library.albums"].waitForExistence(timeout: 10))
        app.buttons["sidebar.library.albums"].tap()
        XCTAssertTrue(app.navigationBars["Albums"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Select an Artist"].exists)
        let albumsScreenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        albumsScreenshot.name = "native-albums-two-columns"
        albumsScreenshot.lifetime = .keepAlways
        add(albumsScreenshot)
        if !app.buttons["sidebar.library.artists"].isHittable {
            app.buttons["Show Sidebar"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        app.buttons["sidebar.library.artists"].tap()
        XCTAssertTrue(app.staticTexts["Select an Artist"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.state, .runningForeground)
    }
}

/// Shared Playlists rows and pages on a simulator. The Debug in-memory cloud stands in for iCloud
/// (`ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY`) and is seeded with `ensemble://debug/cloud-playlists` links.
/// With a Plex token in `TEST_RUNNER_ENSEMBLE_AUTOMATION_PLEX_TOKEN` one source playlist shares the name too (three rows);
/// without it the two Shared Playlists are the only rows. The test never changes the library, but it clears the
/// simulator's synced library data.
final class SharedPlaylistsUITests: XCTestCase {
    private static let tokenKey = "ENSEMBLE_AUTOMATION_PLEX_TOKEN"
    private let app = XCUIApplication()
    private let cacheFolder = "/tmp/shared-playlists-ui-\(UUID().uuidString)"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone layout only")
    }

    override func tearDownWithError() throws {
        app.terminate()
        try? FileManager.default.removeItem(atPath: cacheFolder)
    }

    func testSharedPlaylistsStaySeparateAndOpenTheirOwnSongs() throws {
        launchMemoryCloud(user: "user-a")
        filterList("")
        let firstSource = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sourcePlaylist.row.'")).firstMatch
        let sourceID: String?
        let title: String
        if firstSource.waitForExistence(timeout: 30) {
            sourceID = firstSource.identifier
            title = try XCTUnwrap(firstSource.value as? String, "The source row did not expose its title")
            XCTAssertFalse(title.isEmpty)
        } else {
            sourceID = nil
            title = "Zz Same Name"
            let fallback = XCTAttachment(string: "No source playlist was available. Checked the two Shared Playlist rows.")
            fallback.name = "Same-name source playlist coverage"
            fallback.lifetime = .keepAlways
            add(fallback)
        }

        // Two Shared Playlists with that name and different songs.
        filterList(title)
        link("memoryseed&user=user-a&title=\(escaped(title))&songs=Alpha&count=2")
        link("memoryseed&user=user-a&title=\(escaped(title))&songs=Beta&count=3")
        XCTAssertTrue(waitFor { self.sharedRowIDs().count == 2 }, "Seeded rows never appeared: \(hierarchyExcerpt())")
        let ids = sharedRowIDs()
        var prefixByID: [String: String] = [:]
        for id in ids {
            prefixByID[id] = try openAndReadSongs(id, title: title)
        }
        XCTAssertEqual(Set(prefixByID.values), ["Alpha", "Beta"])

        if let sourceID {
            let source = app.buttons[sourceID]
            XCTAssertTrue(source.isHittable, "The source row was lost after filtering by its title")
            XCTAssertEqual(source.value as? String, title)
            source.tap()
            XCTAssertTrue(app.navigationBars["Playlists"].waitForNonExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 10))
            XCTAssertFalse(app.descendants(matching: .any)["cloudPlaylist.detail.title"].exists)
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(waitFor { self.sharedRowIDs() == ids && source.exists })
        }

        let detailTitle = app.descendants(matching: .any)["cloudPlaylist.detail.title"]
        // Another account's list replaces them at once, with a detail page open on the first account's playlist.
        app.buttons[ids[0]].tap()
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 20))
        link("memoryuser&user=user-b")
        XCTAssertTrue(app.navigationBars["Playlists"].waitForExistence(timeout: 10), "The first account's open page stayed")
        XCTAssertTrue(waitFor(timeout: 10) { self.sharedRowIDs().isEmpty }, "The first account's rows stayed")
        link("memoryseed&user=user-b&title=\(escaped(title))&songs=Gamma&count=1")
        XCTAssertTrue(waitFor { self.sharedRowIDs().count == 1 })
        let secondIDs = sharedRowIDs()
        XCTAssertTrue(Set(secondIDs).isDisjoint(with: ids))
        // The first account's rows come back, and are not shown while the second account is current.
        link("memoryuser&user=user-a")
        XCTAssertTrue(waitFor { self.sharedRowIDs() == ids }, "The first account's rows did not return")
        try assertOpens(prefixByID, title: title)

        // With the feeds held, the switch shows the new account's saved rows and none of the old ones before any fetch.
        link("memoryhold&on=1&probe=0")
        link("memoryuser&user=user-b")
        XCTAssertTrue(waitFor(timeout: 10) { self.sharedRowIDs() == secondIDs },
                      "Held fetch: expected only the second account's saved rows, got \(self.sharedRowIDs())")
        for _ in 0..<10 {
            XCTAssertTrue(Set(sharedRowIDs()).isDisjoint(with: ids), "An old row showed while the fetch was held")
            Thread.sleep(forTimeInterval: 0.3)
        }
        link("memoryhold&on=0")
        link("memoryuser&user=user-a")
        XCTAssertTrue(waitFor { self.sharedRowIDs() == ids })

        // Sign-out closes the detail even when its row returns with the same ID.
        app.buttons[ids[0]].tap()
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 20))
        link("memoryuser&signedout=1")
        XCTAssertTrue(app.navigationBars["Playlists"].waitForExistence(timeout: 10), "The playlist page stayed open at sign-out")
        XCTAssertTrue(waitFor { self.sharedRowIDs() == ids }, "Sign-out lost the last confirmed rows")
        app.buttons[ids[0]].tap()
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 20), "The saved playlist did not reopen after sign-out")
        app.navigationBars.buttons.firstMatch.tap()
        filterList("")
    }

    /// A cold launch under a different user never shows the previous user's saved rows.
    func testColdLaunchUnderAnotherUserNeverShowsTheOldRows() throws {
        launchMemoryCloud(user: "user-a")
        filterList(Self.titlePrefix)
        link("memoryseed&user=user-a&title=Zz%20First%20Account&songs=Alpha&count=2")
        XCTAssertTrue(waitFor { self.sharedRowIDs().count == 1 })
        let firstID = try XCTUnwrap(sharedRowIDs().first)
        link("memoryuser&user=user-b")
        link("memoryseed&user=user-b&title=Zz%20Second%20Account&songs=Gamma&count=1")
        XCTAssertTrue(waitFor { self.sharedRowIDs().count == 1 && !self.sharedRowIDs().contains(firstID) })
        let secondID = try XCTUnwrap(sharedRowIDs().first)
        link("memoryuser&user=user-a")
        XCTAssertTrue(waitFor { self.sharedRowIDs() == [firstID] })
        app.terminate()

        // Release just the probe. A fresh memory cloud cannot repopulate the saved row.
        launchMemoryCloud(user: "user-a", hold: true)
        filterList(Self.titlePrefix)
        link("memoryhold&on=1&probe=0")
        XCTAssertTrue(waitFor { self.sharedRowIDs() == [firstID] }, "Same-account relaunch lost its saved row")
        app.terminate()

        launchMemoryCloud(user: "user-b", hold: true)
        filterList(Self.titlePrefix)
        XCTAssertFalse(app.buttons[firstID].waitForExistence(timeout: 3), "The previous user's saved row showed before the account check")
        XCTAssertTrue(sharedRowIDs().isEmpty, "Shared Playlist rows showed before the account check")
        link("memoryhold&on=1&probe=0")
        XCTAssertTrue(waitFor { self.sharedRowIDs() == [secondID] }, "The new account's saved row did not replace the old one")
        link("memoryhold&on=0")
        filterList("")
    }

    /// A playlist another person shared and one of the user's own can have the same name. Both show, each opens its own
    /// songs, and neither account's rows show under the other after a switch.
    func testJoinedAndOwnedPlaylistsWithOneNameStaySeparateAcrossAnAccountSwitch() throws {
        let title = "Zz Same Name"
        launchMemoryCloud(user: "user-a")
        filterList(Self.titlePrefix)
        link("memoryseed&user=user-a&title=\(escaped(title))&songs=Mine&count=2")
        link("memoryseed&user=user-b&title=\(escaped(title))&songs=Theirs&count=3")
        link("memoryshare&title=\(escaped(title))&with=user-b&permission=edit")
        link("memoryuser&user=user-b")
        link("memoryshare&title=\(escaped(title))&with=user-a&permission=edit")
        XCTAssertTrue(waitFor { self.sharedRowIDs().count == 2 }, "user-b's own and joined rows did not both appear: \(hierarchyExcerpt())")
        let rowsB = sharedRowIDs()
        link("memoryuser&user=user-a")
        XCTAssertTrue(waitFor { self.sharedRowIDs().count == 2 && Set(self.sharedRowIDs()).isDisjoint(with: rowsB) },
                      "user-a's rows did not replace user-b's: \(self.sharedRowIDs()) vs \(rowsB)")
        let rowsA = sharedRowIDs()

        // Each account has its own row and the joined one, the joined ID naming the other account.
        for (rows, other, joinedSongs, ownSongs) in [(rowsA, "user-b", "Theirs", "Mine"), (rowsB, "user-a", "Mine", "Theirs")] {
            XCTAssertEqual(rows.filter { $0.hasSuffix("/\(other)") }.count, 1, "No joined row from \(other): \(rows)")
            for id in rows {
                let expected = id.hasSuffix("/\(other)") ? joinedSongs : ownSongs
                XCTAssertEqual(try openAndReadSongs(of: id, title: title), expected, "\(id) opened the wrong songs")
            }
            if other == "user-b" {
                link("memoryuser&user=user-b")
                XCTAssertTrue(waitFor { self.sharedRowIDs() == rowsB }, "user-b's rows did not return: \(self.sharedRowIDs())")
            }
        }
        link("memoryuser&user=user-a")
        XCTAssertTrue(waitFor { self.sharedRowIDs() == rowsA }, "user-a's rows did not return")
        filterList("")
    }

    // MARK: - Helpers

    private static let titlePrefix = "Zz"

    private func launchMemoryCloud(user: String, hold: Bool = false) {
        app.launchArguments = ["-EnsembleAutomationMode", "YES", "-EnsembleAutomationStartSurface", "playlists",
                               "-EnsembleAutomationDisableAnimations", "YES"]
        app.launchEnvironment = [
            "ENSEMBLE_AUTOMATION_MODE": "1", "ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY": "1",
            "ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_USER": user,
            "ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_HOLD": hold ? "1" : "0",
            "ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_FOLDER": cacheFolder,
        ]
        app.launchEnvironment[Self.tokenKey] = ProcessInfo.processInfo.environment[Self.tokenKey]
        app.launch()
    }

    /// Sets the playlist search text, replacing any a previous run left behind.
    private func filterList(_ text: String) {
        let field = app.searchFields.firstMatch
        // The field sits above the list's first row until the list is pulled down.
        XCTAssertTrue(app.navigationBars["Playlists"].waitForExistence(timeout: 30))
        for _ in 0..<3 where !field.exists { app.swipeDown() }
        XCTAssertTrue(field.waitForExistence(timeout: 10), "No playlist search field")
        let current = field.value as? String
        if (current == field.placeholderValue ? "" : current ?? "") == text { return }
        field.tap()
        let clear = app.buttons["Clear text"].firstMatch
        if clear.exists { clear.tap() }
        if text.isEmpty {
            app.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch.tap()
        } else {
            field.typeText(text + "\n")
        }
    }

    /// An action of the Shared Playlists debug route, such as `memoryuser&user=user-b`.
    private func link(_ action: String) { open("debug/cloud-playlists?action=\(action)") }

    /// Opens a link; a simulator may ask "Open in Ensemble?" first.
    private func open(_ route: String) {
        XCUIDevice.shared.system.open(URL(string: "ensemble://\(route)")!)
        let confirm = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Open"]
        if confirm.waitForExistence(timeout: 2) { confirm.tap() }
    }

    private func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }

    /// The lines of the accessibility hierarchy that mention a playlist, for a failure message.
    private func hierarchyExcerpt() -> String {
        app.debugDescription.split(separator: "\n").filter { $0.contains("laylist") || $0.contains("Cell") }.prefix(12).joined(separator: " / ")
    }

    private func sharedRowQuery() -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cloudPlaylist.row.'"))
    }

    private func sharedRowIDs() -> [String] {
        sharedRowQuery().allElementsBoundByIndex.map(\.identifier).sorted()
    }

    private func waitFor(timeout: TimeInterval = 30, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return true
    }

    /// Opens the row, checks the page's title, and returns the prefix of its songs ("Mine" or "Theirs").
    private func openAndReadSongs(of id: String, title: String) throws -> String {
        XCTAssertTrue(waitFor { self.app.buttons[id].exists && self.app.buttons[id].isHittable }, "Row \(id) is not tappable: \(hierarchyExcerpt())")
        app.buttons[id].tap()
        let detailTitle = app.descendants(matching: .any)["cloudPlaylist.detail.title"]
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 20), "Row \(id) did not open: \(hierarchyExcerpt())")
        XCTAssertEqual(detailTitle.label, title)
        let songs = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Mine Song' OR label BEGINSWITH 'Theirs Song'"))
        XCTAssertTrue(waitFor { songs.count >= 2 }, "No songs on the page: \(hierarchyExcerpt())")
        let prefix = String(try XCTUnwrap(songs.element(boundBy: 0).label.split(separator: " ").first))
        XCTAssertEqual(songs.count, prefix == "Mine" ? 2 : 3)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 10))
        return prefix
    }

    /// Opens the Shared Playlist row, checks the page, and returns the prefix of its songs ("Alpha" or "Beta").
    private func openAndReadSongs(_ id: String, title: String) throws -> String {
        XCTAssertTrue(waitFor { self.app.buttons[id].exists && self.app.buttons[id].isHittable }, "Row \(id) is not tappable: \(hierarchyExcerpt())")
        app.buttons[id].tap()
        XCTAssertTrue(app.descendants(matching: .any)["cloudPlaylist.detail.title"].waitForExistence(timeout: 20), "Row \(id) did not open: \(hierarchyExcerpt())")
        XCTAssertEqual(app.descendants(matching: .any)["cloudPlaylist.detail.title"].label, title)
        let songs = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Alpha Song' OR label BEGINSWITH 'Beta Song'"))
        XCTAssertTrue(waitFor { songs.count >= 2 })
        let first = songs.element(boundBy: 0).label
        let prefix = String(try XCTUnwrap(first.split(separator: " ").first))
        XCTAssertEqual(songs.count, prefix == "Alpha" ? 2 : 3)
        XCTAssertTrue(first.hasPrefix("\(prefix) Song 1"), first)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 10))
        return prefix
    }

    private func assertOpens(_ prefixByID: [String: String], title: String) throws {
        for (id, prefix) in prefixByID {
            XCTAssertEqual(try openAndReadSongs(id, title: title), prefix, "Row \(id) opened different songs")
        }
    }
}

/// Opt-in acceptance against a populated physical iPhone. Never edits library data.
final class PhoneBrowseAcceptanceUITests: XCTestCase {
    private let app = XCUIApplication()
    private var didLaunchApp = false

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ENSEMBLE_PHONE_BROWSE"] == "1")
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        guard didLaunchApp else { return }
        let pause = app.buttons["Pause"].firstMatch
        if pause.exists && pause.isHittable { pause.tap() }
        let hierarchy = XCTAttachment(string: app.state == .runningForeground ? "App remains in foreground" : "App left foreground")
        hierarchy.name = name
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }

    func testArtists() throws { try browse("Artists", filter: true) }
    func testAlbums() throws { try browse("Albums", filter: true) }
    func testPlaylists() throws { try browse("Playlists", filter: false) }
    func testSongs() throws {
        try browse("Songs", filter: true)
    }
    func testGenres() throws { try browse("Genres", filter: false) }

    private func browse(_ title: String, filter: Bool) throws {
        app.launchArguments = ["-EnsembleAutomationMode", "YES", "-EnsembleAutomationStartSurface", title.lowercased()]
        app.launch()
        didLaunchApp = true
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 30))
        let ready = NSPredicate { _, _ in
            if title == "Songs" { return self.songRows.firstMatch.exists }
            guard !self.app.staticTexts["Loading \(title.lowercased())…"].exists else { return false }
            if title == "Songs" || title == "Genres" || title == "Playlists" {
                return self.app.cells.firstMatch.exists
            }
            return self.app.scrollViews.buttons.matching(NSPredicate(format: "label CONTAINS ', '")).firstMatch.exists
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: app)], timeout: 60), .completed,
                       "\(title) did not finish loading its list")
        let baseline = XCTAttachment(string: app.debugDescription)
        baseline.name = "\(title)-baseline"
        baseline.lifetime = .keepAlways
        add(baseline)
        if title == "Songs" {
            let firstTitle = songRows.firstMatch.staticTexts.firstMatch.label
            XCTAssertFalse(firstTitle.isEmpty)
            app.tables.firstMatch.swipeUp()
            let scrolledTitle = songRows.firstMatch.staticTexts.firstMatch.label
            XCTAssertNotEqual(scrolledTitle, firstTitle, "Accessibility rows did not follow scrolling")
            let rows = XCTAttachment(string: "Before scroll: \(firstTitle)\nAfter scroll: \(scrolledTitle)\n" + app.tables.firstMatch.debugDescription)
            rows.name = "Songs-scrolled-rows"
            rows.lifetime = .keepAlways
            add(rows)
            app.tables.firstMatch.swipeDown()
            XCTAssertEqual(songRows.firstMatch.staticTexts.firstMatch.label, firstTitle)
        }
        if title != "Genres" { try exerciseSort(title) }
        if filter {
            app.navigationBars.buttons["Filter \(title)"].tap()
            XCTAssertTrue(app.navigationBars["Filters"].waitForExistence(timeout: 5))
            try exerciseToggle("Downloaded Only")
            if title == "Albums" { try exerciseToggle("Hide Singles") }
            app.navigationBars.buttons["Done"].tap()
        }
        let sample: XCUIElement? = title == "Songs" ? nil : firstBrowseRow()
        let sampleLabel = sample?.label
        let search = app.navigationBars.searchFields.firstMatch
        if !search.isHittable { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        // A deliberately absent query proves filtering without depending on library names.
        let savedSearch = (search.value as? String).flatMap { $0 == search.placeholderValue ? nil : $0 } ?? ""
        search.tap()
        if search.buttons["Clear text"].exists { search.buttons["Clear text"].tap() }
        search.typeText("ensemble-no-match-7F2A")
        XCTAssertTrue(search.buttons["Clear text"].waitForExistence(timeout: 5))
        let searched = XCTAttachment(string: app.debugDescription)
        searched.name = "\(title)-search"
        searched.lifetime = .keepAlways
        add(searched)
        let didFilter = title == "Songs"
            ? songRows.firstMatch.waitForNonExistence(timeout: 5)
            : sampleLabel.map { app.buttons[$0].firstMatch.waitForNonExistence(timeout: 5) }
        search.buttons["Clear text"].tap()
        if !savedSearch.isEmpty { search.typeText(savedSearch) }
        if app.keyboards.firstMatch.exists { search.typeText("\n") }
        if app.buttons["Cancel"].exists && app.buttons["Cancel"].isHittable { app.buttons["Cancel"].tap() }
        if let didFilter { XCTAssertTrue(didFilter, "Search did not remove the original row") }
        if title == "Songs" { return } // Songs are playable rows, not detail destinations.
        let row = try XCTUnwrap(firstBrowseRow(), "Expected a populated \(title) row")
        row.tap()
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 10))
        XCTAssertNotEqual(app.navigationBars.firstMatch.identifier, title, "Detail did not open")
        if title == "Albums" { try playAndPause() }
    }

    /// First on-screen tile or row. The frame test comes before `isHittable`, which cannot
    /// evaluate the genre chips clipped by their horizontal scroller and fails the test.
    private func firstBrowseRow() -> XCUIElement? {
        app.scrollViews.buttons.allElementsBoundByIndex.first { $0.frame.height > 60 && $0.isHittable }
            ?? app.cells.buttons.allElementsBoundByIndex.first { $0.isHittable }
    }

    private var songRows: XCUIElementQuery {
        app.tables.cells.containing(.button, identifier: "Track Actions")
    }

    private func exerciseToggle(_ label: String) throws {
        let toggle = app.switches[label].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let original = try XCTUnwrap(toggle.value as? String)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        defer {
            if toggle.value as? String != original { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
            XCTAssertEqual(toggle.value as? String, original)
        }
        let changed = NSPredicate { _, _ in toggle.value as? String != original }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: changed, object: app)], timeout: 5), .completed)
    }

    private func exerciseSort(_ title: String) throws {
        openSort(title)
        let directionPredicate = NSPredicate(format: "identifier == 'chevron.up' OR identifier == 'chevron.down'")
        let selectedQuery = title == "Songs"
            ? app.collectionViews.buttons.containing(directionPredicate)
            : app.collectionViews.buttons.matching(directionPredicate)
        let hierarchy = XCTAttachment(string: title == "Songs" ? "Songs sort menu opened" : selectedQuery.debugDescription)
        hierarchy.name = "\(title)-sort"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        // The selected option contains the direction chevron. Tapping it twice
        // reverses then restores direction without guessing the persisted option.
        let selected = selectedQuery.firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5), "Cannot identify selected sort safely")
        let label = selected.label
        let direction = sortDirection(selected, title: title)
        selected.tap()
        openSort(title)
        let reversed = app.collectionViews.buttons[label].firstMatch
        let didReverse = sortDirection(reversed, title: title) != direction
        reversed.tap()
        openSort(title)
        let restored = sortDirection(app.collectionViews.buttons[label].firstMatch, title: title)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.75)).tap()
        XCTAssertTrue(didReverse, "Sort direction did not reverse")
        XCTAssertEqual(restored, direction, "Sort direction was not restored")
    }

    private func sortDirection(_ button: XCUIElement, title: String) -> String {
        if title == "Songs" {
            // The nested UIKit menu exposes the direction on a child image.
            return button.images.matching(NSPredicate(format: "identifier == 'chevron.up' OR identifier == 'chevron.down'")).firstMatch.identifier
        }
        return button.identifier
    }

    private func openSort(_ title: String) {
        if title == "Songs" {
            app.navigationBars.buttons["More Song Actions"].tap()
            app.collectionViews.buttons["Sort By"].tap()
        } else {
            let sort = app.navigationBars.buttons["Sort \(title)"].firstMatch
            XCTAssertTrue(sort.waitForExistence(timeout: 5))
            sort.tap()
        }
    }

    private func playAndPause() throws {
        let track = app.cells.element(boundBy: 1)
        XCTAssertTrue(track.waitForExistence(timeout: 10))
        track.tap()
        let pause = app.buttons["Pause"].firstMatch
        defer { if pause.exists && pause.isHittable { pause.tap() } }
        XCTAssertTrue(pause.waitForExistence(timeout: 30))
        let miniPlayer = try XCTUnwrap(app.buttons.matching(NSPredicate(format: "label CONTAINS ', '")).allElementsBoundByIndex.last {
            $0.isHittable && $0.frame.minY > app.tabBars.firstMatch.frame.minY - 120
        })
        miniPlayer.tap()
        let position = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Playback position'")).firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 10))
        let initial = position.value as? String
        let advancing = NSPredicate { _, _ in position.value as? String != initial }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: advancing, object: app)], timeout: 10), .completed)
        pause.tap()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 5))
    }
}
