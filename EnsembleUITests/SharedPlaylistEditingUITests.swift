import XCTest

/// Editing Shared Playlists on a phone, against the Debug in-memory cloud (two users, account switch, sign-out).
/// Songs come from the simulator's synced Plex library through `memoryseedlibrary`; nothing here edits the library,
/// a source playlist, favourites, downloads or settings. Every playlist lives only in the in-memory cloud.
///
/// Needs a signed-in, synced Plex library (`TEST_RUNNER_ENSEMBLE_AUTOMATION_PLEX_TOKEN` injects a token when the
/// app has none). Playback state comes from the `automation.playback.probe` element.
final class SharedPlaylistEditingUITests: XCTestCase {
    private static let tokenKey = "ENSEMBLE_AUTOMATION_PLEX_TOKEN"
    private let app = XCUIApplication()
    private var startsPlayback = false
    private let cacheFolder = "/tmp/shared-playlist-editing-ui-\(UUID().uuidString)"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone layout only")
    }

    override func tearDownWithError() throws {
        if startsPlayback && app.state == .runningForeground { app.openEnsembleLink("debug/transport?action=pause") }
        app.terminate()
        try? FileManager.default.removeItem(atPath: cacheFolder)
    }

    // MARK: - Create, add from two places, rename, delete

    func testCreateAddRenameAndDelete() throws {
        launch(user: "user-a")
        try seedLibrary(title: "ZZ Test Library", count: 3)

        // Create from the New Playlist menu's Shared Playlist item.
        clearListFilter()
        createSharedFromMenu(named: "ZZ Test Edit One")
        XCTAssertTrue(reveal("ZZ Test Edit One"), "The created playlist didn't appear")

        // Add a song from one place: a row of the library-seeded Shared Playlist.
        openPlaylist("ZZ Test Library")
        let first = try songRow(index: 1)
        let firstTitle = try rowTitle(first)
        addToPlaylist(row: first, choosing: "ZZ Test Edit One")
        XCTAssertTrue(app.staticTexts["Added to ZZ Test Edit One"].waitForExistence(timeout: 20), "No added toast: \(excerpt())")
        XCTAssertTrue(app.waitForPlaylistCondition { !self.app.buttons["Close"].exists }, "The picker stayed open")
        // The same song again can't be chosen: its row says it is already there.
        openAddToPlaylist(on: try songRow(index: 1))
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 15), "The picker didn't open: \(excerpt())")
        let repeatSearch = pickerSearchField()
        repeatSearch.tap()
        repeatSearch.typeText("ZZ Test Edit One")
        let repeatRow = app.descendants(matching: .any)["playlistPicker.shared.ZZ Test Edit One"]
        XCTAssertTrue(repeatRow.waitForExistence(timeout: 15), "The picker doesn't list ZZ Test Edit One")
        XCTAssertTrue(
            app.waitForPlaylistCondition { !repeatRow.isEnabled && repeatRow.label.contains("Already added") },
                      "A repeat wasn't marked: \(repeatRow.label)")
        // An active search replaces the toolbar's Close with the search field's own "close": end the search first.
        let endSearch = app.buttons.matching(NSPredicate(format: "label ==[c] 'close' OR label == 'Cancel'")).firstMatch
        if !app.buttons["Close"].exists, endSearch.exists { endSearch.tap() }
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 10), "No Close after ending the search: \(excerpt())")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.waitForPlaylistCondition { !self.app.buttons["Close"].exists }, "The picker stayed open")
        goBack()

        // Another place: the Songs list. Create a second Shared Playlist from the picker with that song.
        app.openEnsembleLink("debug/open?surface=songs")
        let songCell = app.cells.element(boundBy: 1)
        XCTAssertTrue(songCell.waitForExistence(timeout: 60), "No songs list: \(excerpt())")
        let secondTitle = try rowTitle(songCell)
        openAddToPlaylist(on: songCell)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "No picker: \(excerpt())")
        search.tap()
        search.typeText("ZZ Test Edit Two")
        app.buttons["playlistPicker.createShared"].tap()
        XCTAssertTrue(app.staticTexts["Created ZZ Test Edit Two"].waitForExistence(timeout: 20), "No created toast for the picker: \(excerpt())")

        app.openEnsembleLink("debug/open?surface=playlists")
        app.filterPlaylistList("ZZ Test Edit")
        openPlaylist("ZZ Test Edit One")
        XCTAssertTrue(app.staticTexts[firstTitle].waitForExistence(timeout: 20), "The first song is missing from Edit One")
        goBack()
        openPlaylist("ZZ Test Edit Two")
        XCTAssertTrue(app.staticTexts[secondTitle].waitForExistence(timeout: 20), "The second song is missing from Edit Two")

        // Rename from the page's menu.
        app.buttons["cloudPlaylist.detail.menu"].tap()
        app.buttons["cloudPlaylist.detail.menu.rename"].tap()
        let field = app.textFields["playlistDetails.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "No Edit Details sheet")
        field.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        field.typeText("ZZ Test Edit Renamed")
        XCTAssertEqual(field.value as? String, "ZZ Test Edit Renamed", "The name field kept the old text")
        app.buttons["playlistDetails.save"].tap()
        let title = app.descendants(matching: .any)["cloudPlaylist.detail.title"]
        XCTAssertTrue(
            app.waitForPlaylistCondition { title.label == "ZZ Test Edit Renamed" },
            "The page kept the old title: \(title.label)")

        // Delete asks first, and says where it deletes from.
        app.buttons["cloudPlaylist.detail.menu"].tap()
        app.buttons["cloudPlaylist.detail.menu.delete"].tap()
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS 'from iCloud on all your devices'")).firstMatch
            .waitForExistence(timeout: 10), "The confirmation doesn't say where it deletes from: \(excerpt())")
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(app.navigationBars["Playlists"].waitForExistence(timeout: 20), "The page stayed after its playlist was deleted")
        XCTAssertTrue(
            app.waitForPlaylistCondition { !self.app.staticTexts["ZZ Test Edit Renamed"].exists },
            "The deleted playlist is still listed")

        // Clean up the one this run left.
        openPlaylist("ZZ Test Edit One")
        app.buttons["cloudPlaylist.detail.menu"].tap()
        app.buttons["cloudPlaylist.detail.menu.delete"].tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(app.navigationBars["Playlists"].waitForExistence(timeout: 20))
    }

    // MARK: - Swipe to delete

    func testSwipeDeleteKeepsTheRowUntilConfirmed() throws {
        try swipeDeleteMiddleOfThreePlaylists()
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.waitForPlaylistCondition { !self.app.alerts.firstMatch.exists })
        XCTAssertTrue(
            app.staticTexts["ZZ Test Swipe 2"].waitForExistence(timeout: 5), "Cancel dropped the row: \(excerpt())")
        seedSwipePlaylist(4)
        XCTAssertTrue(
            app.staticTexts["ZZ Test Swipe 4"].waitForExistence(timeout: 20), "The list stopped updating: \(excerpt())")
        XCTAssertTrue(app.staticTexts["ZZ Test Swipe 2"].exists, "Cancel dropped the row: \(excerpt())")
    }

    func testSwipeDeleteRemovesTheRowOnceConfirmed() throws {
        try swipeDeleteMiddleOfThreePlaylists()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(
            app.waitForPlaylistCondition { !self.app.staticTexts["ZZ Test Swipe 2"].exists },
            "Still listed: \(excerpt())")
        XCTAssertTrue(app.staticTexts["ZZ Test Swipe 1"].exists && app.staticTexts["ZZ Test Swipe 3"].exists, excerpt())
    }

    private func seedSwipePlaylist(_ number: Int) {
        app.openEnsembleLink(
            "debug/cloud-playlists?action=memoryseed&user=user-a&title=ZZ%20Test%20Swipe%20\(number)&songs=Mine&count=2"
        )
    }

    private func swipeDeleteMiddleOfThreePlaylists() throws {
        launch(user: "user-a")
        (1...3).forEach(seedSwipePlaylist)
        app.filterPlaylistList("ZZ Test Swipe")
        let row = app.cells.containing(.staticText, identifier: "ZZ Test Swipe 2").firstMatch
        XCTAssertTrue(app.waitForPlaylistCondition { row.exists && row.isHittable }, "No row: \(excerpt())")
        row.swipeLeft()
        let delete = app.cells.buttons["Delete"].exists ? app.cells.buttons["Delete"] : app.buttons["Delete"]
        XCTAssertTrue(delete.firstMatch.waitForExistence(timeout: 10), "No swipe action: \(excerpt())")
        delete.firstMatch.tap()
        XCTAssertTrue(app.alerts.buttons["Delete"].waitForExistence(timeout: 10), "No confirmation: \(excerpt())")
    }

    // MARK: - Filter rows

    func testCreateFromAFilterWithNoMatch() throws {
        launch(user: "user-a")
        app.openEnsembleLink(
            "debug/cloud-playlists?action=memoryseed&user=user-a&title=ZZ%20Test%20Mine&songs=Mine&count=2")
        XCTAssertTrue(reveal("ZZ Test Mine"))

        // A filter with matches shows no create rows.
        app.filterPlaylistList("ZZ Test Mi")
        XCTAssertTrue(reveal("ZZ Test Mine"))
        XCTAssertFalse(app.buttons["playlists.createFromFilter.shared"].exists, "Create rows show beside a match")

        // No match: both rows, naming the text.
        app.filterPlaylistList("ZZ Test Filter Made")
        let source = app.buttons["playlists.createFromFilter.source"]
        let shared = app.buttons["playlists.createFromFilter.shared"]
        XCTAssertTrue(source.waitForExistence(timeout: 20), "No source row: \(excerpt())")
        XCTAssertTrue(shared.exists)
        XCTAssertEqual(shared.label, "Create Shared Playlist \"ZZ Test Filter Made\"")

        // Create Playlist opens the sheet with the name filled in. Cancel: never create a real Plex playlist.
        source.tap()
        let field = app.textFields["Playlist name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "No create sheet: \(excerpt())")
        XCTAssertEqual(field.value as? String, "ZZ Test Filter Made")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.waitForPlaylistCondition { !field.exists }, "The sheet stayed open")

        // Create Shared Playlist creates at once, and the rows give way to the new row.
        shared.tap()
        XCTAssertTrue(reveal("ZZ Test Filter Made"), "The created playlist didn't appear")
        XCTAssertTrue(
            app.waitForPlaylistCondition { !self.app.buttons["playlists.createFromFilter.shared"].exists },
            "The create rows stayed after a match appeared")
    }

    // MARK: - Repeated songs

    /// `ZZ Test Library` rows: a song nobody has, A, B, C, D, then A again (hinting B, which the matcher rejects).
    func testPlayTheTappedCopy() throws {
        launch(user: "user-a")
        try seedLibrary(title: "ZZ Test Library", count: 4)
        openPlaylist("ZZ Test Library")
        XCTAssertTrue(
            app.waitForPlaylistCondition { self.songRows().count >= 6 }, "The seeded rows did not resolve: \(excerpt())"
        )
        let songA = try rowTitle(try songRow(index: 1))
        XCTAssertEqual(try rowTitle(try songRow(index: 5)), songA, "The last row should repeat the first song")

        // Tap the second copy: it starts, not the first, and only that row shows it is playing.
        startsPlayback = true
        try songRow(index: 5).tap()
        var firstPosition: Double?
        let probe = app.waitForPlaylistProbe(timeout: 90) {
            guard $0.state == "playing", $0.idx == 4, !$0.skip else { return false }
            if let firstPosition { return $0.pos > firstPosition }
            firstPosition = $0.pos
            return false
        }
        XCTAssertNotNil(probe, "The second copy did not play and advance at queue index 4: \(app.playlistProbeText())")
        XCTAssertTrue(
            app.waitForPlaylistCondition { self.playingRows().count == 1 },
            "Expected one playing row, got \(self.playingRows().count)")
        XCTAssertEqual(playingRows().first?.frame.minY, try songRow(index: 5).frame.minY, "The wrong copy shows as playing")
    }

    func testRemoveTheRightCopyAfterAVisiblePredecessorDisappears() throws {
        launch(user: "user-a")
        try seedLibrary(title: "ZZ Test Library", count: 4)
        openPlaylist("ZZ Test Library")
        let second = try songRow(index: 5)
        let songA = try rowTitle(try songRow(index: 1))
        XCTAssertEqual(try rowTitle(second), songA)
        XCTAssertEqual(try rowTitle(try songRow(index: 0)), "Zz Song Nobody Has")

        // Remove the visible first row on another device with the second A's menu open.
        app.openEnsembleLink("debug/cloud-playlists?action=memoryremove&title=ZZ%20Test%20Library&delay=8")
        openRowMenu(second)
        let remove = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'menu.removeFromPlaylist' OR label BEGINSWITH 'Remove from'")).firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 10), "The row menu has no removal: \(excerpt())")
        XCTAssertTrue(
            app.waitForPlaylistCondition {
            let rows = self.songRows()
            return rows.count == 5 && rows.first.flatMap { try? self.rowTitle($0) } == songA
        }, "The rows didn't shift while the removal action was open: \(excerpt())")
        XCTAssertTrue(remove.exists, "The removal action closed during the refresh")
        remove.tap()

        // The song nobody has went away elsewhere, the second A went here: A, B, C, D remain, in that order.
        XCTAssertTrue(
            app.waitForPlaylistCondition { self.songRows().count == 4 }, "Expected 4 rows, got \(self.songRows().count)"
        )
        let titles = try songRows().map(rowTitle)
        XCTAssertEqual(titles.first, songA, "The remaining rows are \(titles)")
        XCTAssertNotEqual(titles.last, songA, "The first copy was removed instead of the second: \(titles)")

        // Clean up.
        app.buttons["cloudPlaylist.detail.menu"].tap()
        app.buttons["cloudPlaylist.detail.menu.delete"].tap()
        app.alerts.buttons["Delete"].tap()
    }

    func testJoinedPlaylistAccessLeaveAndRevocation() throws {
        let shared = "ZZ Test C Shared"
        let owned = "ZZ Test C Owned"
        let sharedTitle = escaped(shared)
        let detailTitle = app.descendants(matching: .any)["cloudPlaylist.detail.title"]
        let menu = app.buttons["cloudPlaylist.detail.menu"]
        let leave = app.buttons["cloudPlaylist.detail.menu.leave"]
        let confirmLeave = app.alerts.buttons.matching(NSPredicate(
            format: "identifier == 'cloudPlaylist.leave.confirm' OR label == 'Leave'"
        )).firstMatch

        launch(user: "user-a")
        try seedLibrary(title: shared, count: 2)
        app.openEnsembleLink(
            "debug/cloud-playlists?action=memoryshare&title=\(sharedTitle)&with=user-b&permission=view")
        app.openEnsembleLink("debug/cloud-playlists?action=memoryseed&user=user-b&title=\(escaped(owned))&count=1")
        app.openEnsembleLink("debug/cloud-playlists?action=memoryuser&user=user-b")
        openPlaylist(shared)

        menu.tap()
        XCTAssertTrue(leave.waitForExistence(timeout: 10))
        for action in ["rename", "delete", "share"] {
            XCTAssertFalse(app.buttons["cloudPlaylist.detail.menu.\(action)"].exists)
        }
        leave.tap()
        XCTAssertTrue(confirmLeave.waitForExistence(timeout: 10))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(detailTitle.exists)

        let track = try songRow(index: 1)
        openRowMenu(track)
        let add = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'menu.addToPlaylist' OR label BEGINSWITH 'Add to Playlist'"
        )).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'menu.removeFromPlaylist' OR label BEGINSWITH 'Remove from'"
        )).firstMatch.exists)
        add.tap()
        let close = app.buttons["Close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        // A real library makes a long picker: narrow it. The keyboard then hides the toolbar's Close, so the
        // sheet closes by choosing the editable playlist, which must be listed while the view-only one is not.
        let search = pickerSearchField()
        search.tap()
        search.typeText("ZZ Test C")
        let pickerRows = app.descendants(matching: .any)
        XCTAssertTrue(pickerRows["playlistPicker.shared.\(owned)"].waitForExistence(timeout: 15))
        XCTAssertFalse(pickerRows["playlistPicker.shared.\(shared)"].exists)
        pickerRows["playlistPicker.shared.\(owned)"].tap()
        XCTAssertTrue(app.waitForPlaylistCondition { !close.exists }, "The picker stayed open")

        app.openEnsembleLink("debug/cloud-playlists?action=memoryadd&title=\(sharedTitle)&user=user-a&songs=Remote")
        // The new song joins the three already there. Its row can sit below the fold, so count it in the header.
        let fourSongs = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' · 4 songs · '")).firstMatch
        XCTAssertTrue(fourSongs.waitForExistence(timeout: 20),
                      "The owner's new song didn't appear: \(app.staticTexts.allElementsBoundByIndex.map(\.label).prefix(24))")

        menu.tap()
        leave.tap()
        XCTAssertTrue(confirmLeave.waitForExistence(timeout: 10))
        confirmLeave.tap()
        XCTAssertTrue(app.waitForPlaylistCondition { !detailTitle.exists }, "Leave did not close the open playlist")
        app.filterPlaylistList("ZZ Test C")
        XCTAssertTrue(app.staticTexts[owned].waitForExistence(timeout: 15))
        XCTAssertTrue(app.waitForPlaylistCondition { !self.app.staticTexts[shared].exists })

        app.openEnsembleLink("debug/cloud-playlists?action=memoryuser&user=user-a")
        app.openEnsembleLink(
            "debug/cloud-playlists?action=memoryshare&title=\(sharedTitle)&with=user-b&permission=view")
        app.openEnsembleLink("debug/cloud-playlists?action=memoryuser&user=user-b")
        openPlaylist(shared)

        app.openEnsembleLink(
            "debug/cloud-playlists?action=memoryunshare&title=\(sharedTitle)&with=user-b&user=user-a", confirmTimeout: 0
        )
        XCTAssertTrue(app.staticTexts["“\(shared)” is no longer shared with you."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.waitForPlaylistCondition { !detailTitle.exists })
        XCTAssertTrue(app.waitForPlaylistCondition { !self.app.staticTexts[shared].exists })
    }

    // MARK: - Account change and sign-out

    func testAnAccountSwitchRefusesOpenEditsAndSignOutTurnsEditingOff() throws {
        launch(user: "user-a")
        app.openEnsembleLink(
            "debug/cloud-playlists?action=memoryseed&user=user-a&title=ZZ%20Test%20Mine&songs=Mine&count=2")
        XCTAssertTrue(reveal("ZZ Test Mine"))

        // A name prompt left open across the switch.
        clearListFilter()
        let prompt = openSharedNamePrompt()
        prompt.tap()
        prompt.typeText("ZZ Test Orphan")
        app.openEnsembleLink("debug/cloud-playlists?action=memoryuser&user=user-b")
        XCTAssertTrue(
            app.waitForPlaylistCondition { !self.app.alerts.firstMatch.exists },
            "The old name prompt stayed open under a different iCloud account: \(excerpt())")

        // A rename alert left open across the switch.
        app.openEnsembleLink("debug/cloud-playlists?action=memoryuser&user=user-a")
        XCTAssertTrue(reveal("ZZ Test Mine"))
        app.staticTexts["ZZ Test Mine"].press(forDuration: 1.2)
        app.buttons["Edit Details…"].tap()
        let field = app.textFields["playlistDetails.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "No Edit Details sheet: \(excerpt())")
        field.tap()
        field.typeText(" Edited")
        app.openEnsembleLink("debug/cloud-playlists?action=memoryuser&user=user-b")
        Thread.sleep(forTimeInterval: 2)
        app.buttons["playlistDetails.save"].tap()
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'confirm' OR label CONTAINS 'Could not save'"))
                .firstMatch
            .waitForExistence(timeout: 20), "The refused rename wasn't reported: \(excerpt())")

        // Nothing landed in either list: user-b has no playlists, and user-a's is unchanged.
        XCTAssertFalse(app.staticTexts["ZZ Test Orphan"].exists)
        XCTAssertFalse(app.staticTexts["ZZ Test Mine Edited"].exists)
        app.openEnsembleLink("debug/cloud-playlists?action=memoryuser&user=user-a")
        XCTAssertTrue(reveal("ZZ Test Mine"), "The playlist changed")
        XCTAssertFalse(app.staticTexts["ZZ Test Orphan"].exists)
        XCTAssertFalse(app.staticTexts["ZZ Test Mine Edited"].exists)

        // Signed out: editing is off, but the saved playlist stays readable.
        app.openEnsembleLink("debug/cloud-playlists?action=memoryuser&signedout=1")
        clearListFilter()
        // The Shared Playlist options are hidden, so the button opens the New Playlist sheet directly.
        app.buttons["playlists.new"].tap()
        XCTAssertTrue(app.textFields["Playlist name"].waitForExistence(timeout: 10), "No New Playlist sheet: \(excerpt())")
        XCTAssertFalse(app.buttons["playlists.new.shared"].exists)
        app.buttons["Cancel"].tap()
        app.filterPlaylistList("ZZ Test No Such Playlist")
        XCTAssertTrue(app.buttons["playlists.createFromFilter.source"].waitForExistence(timeout: 10), "No source row: \(excerpt())")
        XCTAssertFalse(app.buttons["playlists.createFromFilter.shared"].exists, "The Shared Playlist row shows while signed out")
        XCTAssertTrue(reveal("ZZ Test Mine"), "The saved playlist isn't readable while signed out")
        app.staticTexts["ZZ Test Mine"].press(forDuration: 1.2)
        let rename = app.buttons["Edit Details…"]
        XCTAssertTrue(rename.waitForExistence(timeout: 10))
        XCTAssertFalse(rename.isEnabled, "Rename stayed on while signed out")
        XCTAssertFalse(app.buttons["Delete Playlist"].isEnabled)
    }

    // MARK: - Helpers

    /// New Playlist menu → New Shared Playlist…: the name prompt's field.
    @discardableResult
    private func openSharedNamePrompt() -> XCUIElement {
        app.buttons["playlists.new"].tap()
        app.buttons["playlists.new.shared"].tap()
        let field = app.alerts.textFields["Playlist name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "No name prompt: \(excerpt())")
        return field
    }

    /// Creates from the menu. The app opens the new playlist's page; this checks that and returns to the list.
    private func createSharedFromMenu(named name: String) {
        let field = openSharedNamePrompt()
        field.tap()
        field.typeText(name)
        // A keystroke typed into a just-presented alert is sometimes lost: type the name again rather than
        // create a playlist under another name. Whether a person can lose one too is in ON_DECK.md.
        if let typed = field.value as? String, typed != name {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: typed.count))
            field.typeText(name)
        }
        XCTAssertEqual(field.value as? String, name)
        app.alerts.buttons["Create"].tap()
        let title = app.staticTexts["cloudPlaylist.detail.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 30), "The new playlist's page didn't open: \(excerpt())")
        // The page can open a moment before its saved copy is read, with the title still empty.
        XCTAssertTrue(
            app.waitForPlaylistCondition { title.label == name }, "The page opened as “\(title.label)”, not “\(name)”")
        goBack()
    }

    private func launch(user: String) {
        app.launchArguments = [
            "-EnsembleAutomationMode", "YES", "-EnsembleAutomationStartSurface", "playlists",
            "-EnsembleAutomationDisableAnimations", "YES",
            "-isShuffleEnabled", "NO", "-isSmartMixEnabled", "NO", "-isAutoplayEnabled", "NO",
            // No play counts on the real Plex server from a test.
            "-sync.masterEnabled", "YES", "-scrobblingEnabled", "NO", "-focusScrobblingOverride", "0",
        ]
        app.launchEnvironment = [
            "ENSEMBLE_AUTOMATION_MODE": "1", "ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY": "1",
            "ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_USER": user,
            "ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_FOLDER": cacheFolder,
        ]
        if let token = ProcessInfo.processInfo.environment[Self.tokenKey] { app.launchEnvironment[Self.tokenKey] = token }
        app.launch()
        XCTAssertTrue(app.navigationBars["Playlists"].waitForExistence(timeout: 60))
        clearListFilter()
    }

    /// An earlier run's filter text persists and hides the toolbar's buttons.
    private func clearListFilter() {
        let field = app.searchFields.firstMatch
        for _ in 0 ..< 3 where !field.exists { app.swipeDown() }
        guard field.waitForExistence(timeout: 10) else { return }
        let text = field.value as? String ?? ""
        guard !text.isEmpty, text != field.placeholderValue else { return }
        field.tap()
        let clear = app.buttons["Clear text"].firstMatch
        if clear.exists { clear.tap() }
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch.tap()
    }

    /// Seeds the playlist from library songs. A syncing library has none yet, so ask again.
    private func seedLibrary(title: String, count: Int) throws {
        for _ in 0 ..< 6 {
            app.openEnsembleLink(
                "debug/cloud-playlists?action=memoryseedlibrary&user=user-a&title=\(escaped(title))&count=\(count)")
            if reveal(title, timeout: 15) { return }
        }
        XCTFail("No Shared Playlist appeared: the Plex library has no songs yet")
    }

    /// Filters the playlist list down to `title` (a real library makes a long list) and waits for its row.
    @discardableResult
    private func reveal(_ title: String, timeout: TimeInterval = 30) -> Bool {
        app.filterPlaylistList(title)
        let row = app.staticTexts[title].firstMatch
        return app.waitForPlaylistCondition(timeout: timeout) { row.exists && row.isHittable }
    }

    private func openPlaylist(_ title: String) {
        let row = app.staticTexts[title].firstMatch
        if !row.exists || !row.isHittable {
            XCTAssertTrue(reveal(title), "No row for \(title): \(excerpt())")
        }
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["cloudPlaylist.detail.title"].waitForExistence(timeout: 20), "\(title) didn't open")
    }

    private func goBack() { app.navigationBars.buttons.element(boundBy: 0).tap() }

    /// Rows of the open playlist that are songs: not the header, and with a title and subtitle.
    private func songRows() -> [XCUIElement] {
        app.cells.allElementsBoundByIndex.filter { $0.staticTexts.count >= 2 && $0.identifier.isEmpty && $0.frame.height < 100 }
    }

    /// The `index`th song row of the open playlist (the first is the song nobody has).
    private func songRow(index: Int) throws -> XCUIElement {
        XCTAssertTrue(app.waitForPlaylistCondition { self.songRows().count > index }, "No row \(index): \(excerpt())")
        return songRows()[index]
    }

    private func rowTitle(_ row: XCUIElement) throws -> String {
        try XCTUnwrap(row.staticTexts.allElementsBoundByIndex.first?.label)
    }

    private func playingRows() -> [XCUIElement] {
        songRows().filter { ($0.value as? String) == "Playing" }
    }

    /// A song row's menu opens from its Track Actions button.
    private func openRowMenu(_ row: XCUIElement) {
        let button = row.buttons["Track Actions"]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "No Track Actions button on the row: \(excerpt())")
        button.tap()
    }

    /// The picker's own search field. The first search field on screen can be the page's behind the sheet
    /// while the sheet's is still arriving, and the name would then filter the Playlists list instead.
    private func pickerSearchField() -> XCUIElement {
        let field = app.searchFields.matching(NSPredicate(
            format: "placeholderValue == 'Find or create playlist' OR label == 'Find or create playlist'"
        )).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "The picker's search field didn't appear")
        return field
    }

    private func openAddToPlaylist(on row: XCUIElement) {
        openRowMenu(row)
        let add = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'menu.addToPlaylist' OR label BEGINSWITH 'Add to Playlist'")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10), "No Add to Playlist in the row menu: \(excerpt())")
        add.tap()
    }

    private func addToPlaylist(row: XCUIElement, choosing title: String) {
        openAddToPlaylist(on: row)
        // A real library makes a long picker: narrow it to the playlist.
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 15), "The picker didn't open: \(excerpt())")
        let search = pickerSearchField()
        search.tap()
        search.typeText(title)
        let target = app.descendants(matching: .any)["playlistPicker.shared.\(title)"]
        XCTAssertTrue(target.waitForExistence(timeout: 15), "The picker doesn't list \(title): \(excerpt())")
        target.tap()
    }

    private func escaped(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text }

    private func excerpt() -> String {
        app.debugDescription.split(separator: "\n").filter { $0.contains("laylist") || $0.contains("Cell") || $0.contains("Alert") }
            .prefix(14).joined(separator: " / ")
    }
}

extension XCUIApplication {
    /// `confirmTimeout` is how long to wait for the system's "Open" prompt. Pass 0 when the next check must
    /// start at once, such as a toast that stays up for 2.6 seconds.
    func openEnsembleLink(_ route: String, confirmTimeout: TimeInterval = 2) {
        XCUIDevice.shared.system.open(URL(string: "ensemble://\(route)")!)
        let confirm = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Open"]
        if confirmTimeout > 0, confirm.waitForExistence(timeout: confirmTimeout) { confirm.tap() }
    }

    func playlistProbeText() -> String {
        descendants(matching: .any).matching(identifier: "automation.playback.probe").firstMatch.value as? String
            ?? "no probe"
    }

    func waitForPlaylistCondition(timeout: TimeInterval = 30, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return true
    }

    func waitForPlaylistProbe(timeout: TimeInterval, _ condition: (PhonePlaybackAcceptanceUITests.Probe) -> Bool)
        -> PhonePlaybackAcceptanceUITests.Probe?
    {
        let probe = descendants(matching: .any).matching(identifier: "automation.playback.probe").firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if probe.exists, let value = PhonePlaybackAcceptanceUITests.Probe(probe.value as? String), condition(value) { return value }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }
}
