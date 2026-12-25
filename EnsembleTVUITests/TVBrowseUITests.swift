import XCTest

/// Scripted Siri Remote walkthroughs of the tvOS browse shell. They run on the DEBUG launch options
/// `-EnsembleTVSeedLibrary YES` (six albums, three artists, three playlists whose songs play generated tones)
/// and `-EnsembleTVOpenTab <tab>`, so no Plex sign-in is needed.
@MainActor
final class TVBrowseUITests: TVUITestCase {
    private static let seed = ["-EnsembleTVSeedLibrary", "YES", "-ambientDelay", "600"]

    /// Moves focus from the tab bar down to the Library category list and returns the focused section.
    private func enterLibrary(_ app: XCUIApplication, section: String = "Albums") {
        let category = app.buttons["library.section.\(section)"]
        XCTAssertTrue(category.waitForExistence(timeout: 20))
        XCTAssertTrue(tab(app, "Library").hasFocus, "launch leaves focus on the tab bar")
        press(.down, gap: 1.5)
        XCTAssertTrue(app.buttons["library.section.Albums"].hasFocus, "Down from the tab bar lands on the selected category")
    }

    private func playFromDetail(_ app: XCUIApplication) {
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForFocus(play), "Play has default focus")
        pause(1.5)
        press(.select, gap: 2.5)
        XCTAssertTrue(app.buttons["nowPlaying.playPause"].waitForExistence(timeout: 15), "playback selects the Now Playing tab")
    }

    /// The five tabs, in order, with the browse tabs reachable from the bar.
    func testFiveTabsExist() {
        let app = launch(Self.seed)
        for title in ["Home", "Library", "Now Playing", "Search", "Settings"] {
            XCTAssertTrue(tab(app, title).waitForExistence(timeout: 20), "\(title) tab")
        }
        XCTAssertEqual(app.tabBars.buttons.count, 5)
        XCTAssertTrue(tab(app, "Home").hasFocus, "focus starts on the tab bar")
        for title in ["Library", "Now Playing", "Search", "Settings"] {
            press(.right, gap: 1.2)
            XCTAssertTrue(tab(app, title).hasFocus, "Right reaches \(title)")
        }
    }

    /// Home shelves from the seeded feed: Down from the tab bar lands on the first card, which opens its album.
    func testHomeShelvesAndPlay() {
        let app = launch(Self.seed)
        XCTAssertTrue(app.staticTexts["Recently Added"].waitForExistence(timeout: 30), "the seeded feed fills Home")
        XCTAssertTrue(app.staticTexts["Rediscover"].waitForExistence(timeout: 5), "a second shelf")
        press(.down, gap: 1.5)
        let card = app.buttons["tv.hub.Field Notes"].firstMatch
        XCTAssertTrue(card.hasFocus, "Down from the tab bar lands on the first shelf's first card")
        press(.right, gap: 1.2)
        XCTAssertFalse(card.hasFocus)
        press(.left, gap: 1.2)
        press(.select, gap: 2.5)
        XCTAssertTrue(app.buttons["tv.track.Field Notes 1"].waitForExistence(timeout: 10), "the card opens its album")
        playFromDetail(app)
        XCTAssertTrue(app.staticTexts["Field Notes 1"].waitForExistence(timeout: 10))
        pause(2)
    }

    /// Library > Albums > an album > Play: playback lands on the Now Playing tab.
    func testBrowseAlbumAndPlay() {
        let app = launch(Self.seed + ["-EnsembleTVOpenTab", "library"])
        enterLibrary(app)
        press(.right, gap: 1.5)
        let album = app.buttons["tv.album.Field Notes"]
        XCTAssertTrue(album.waitForExistence(timeout: 10))
        XCTAssertTrue(album.hasFocus, "Right moves from the category to the first album")
        pause(1)
        press(.select, gap: 2)
        XCTAssertTrue(app.staticTexts["Field Notes"].waitForExistence(timeout: 10), "album detail")
        XCTAssertTrue(app.buttons["tv.track.Field Notes 1"].waitForExistence(timeout: 10), "its songs load")
        playFromDetail(app)
        XCTAssertTrue(app.staticTexts["Field Notes 1"].waitForExistence(timeout: 10), "Now Playing shows the first song")
        pause(3)
    }

    /// Library > Playlists: the grid, a playlist, Play.
    func testLibraryPlaylists() {
        let app = launch(Self.seed + ["-EnsembleTVOpenTab", "library"])
        enterLibrary(app)
        press(.down, times: 3, gap: 1.2)   // Artists, Songs, Playlists
        XCTAssertTrue(app.buttons["library.section.Playlists"].hasFocus)
        let playlist = app.buttons["tv.playlist.Evening Mix"]
        XCTAssertTrue(playlist.waitForExistence(timeout: 10), "focus selects the Playlists section")
        pause(1)
        press(.right, gap: 1.5)
        focus(playlist, pressing: .right, limit: 4)
        XCTAssertTrue(playlist.hasFocus)
        press(.select, gap: 2)
        XCTAssertTrue(app.buttons["tv.track.Morning Light 1"].waitForExistence(timeout: 10), "playlist detail lists its songs")
        // The playlist is read-only: its menu offers queue actions and Add to Playlist, and no edit.
        focus(app.buttons["tv.track.Morning Light 1"], pressing: .right, limit: 5)  // Shuffle, More, then the songs
        remote.press(.select, forDuration: 1.2)
        pause(1.5)
        XCTAssertTrue(app.images["text.badge.plus"].exists, "long press shows the track actions, with Add to Playlist")
        XCTAssertFalse(app.images["trash"].exists || app.images["pencil"].exists, "a playlist is read-only")
        press(.menu, gap: 1.5)
        focus(app.buttons["detail.play"], pressing: .left, limit: 3)
        pause(1)
        press(.select, gap: 2.5)
        XCTAssertTrue(app.buttons["nowPlaying.playPause"].waitForExistence(timeout: 15), "playing a playlist selects Now Playing")
        pause(2)
    }

    /// Search finds a seeded album and opens it.
    func testSearch() {
        let app = launch(Self.seed)
        XCTAssertTrue(tab(app, "Search").waitForExistence(timeout: 20))
        press(.right, times: 3, gap: 1.2)    // Library, Now Playing, Search
        XCTAssertTrue(tab(app, "Search").hasFocus)
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10), "the system search field")
        press(.down, gap: 1.5)               // onto the system keyboard
        app.typeText("slow")
        pause(3)
        let result = app.buttons["tv.album.Slow Tide"]
        XCTAssertTrue(result.waitForExistence(timeout: 15), "results include the album")
        pause(1.5)
        for _ in 0..<8 where !result.hasFocus { press(.down, gap: 1) }
        XCTAssertTrue(result.hasFocus, "the keyboard leaves to the results")
        press(.select, gap: 2)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 10), "the result opens its detail")
        pause(1.5)
    }

    /// The button's row has focus, which tvOS reports on the list row rather than the button.
    private func rowHasFocus(_ app: XCUIApplication, _ id: String) -> Bool {
        app.cells.containing(.button, identifier: id).firstMatch.hasFocus
    }

    private func focusRow(_ app: XCUIApplication, _ id: String) {
        for _ in 0..<8 where !rowHasFocus(app, id) { press(.down, gap: 1) }
        XCTAssertTrue(rowHasFocus(app, id), "\(id) has focus")
    }

    /// Signed out: Sign In on This TV opens the Plex sign-in screen, and Back returns.
    func testSettingsSignIn() {
        let app = launch(Self.seed + ["-EnsembleTVOpenTab", "settings"])
        let signIn = app.buttons["tv.status.signIn"].firstMatch
        XCTAssertTrue(signIn.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["tv.status.signOut"].exists)
        press(.down, gap: 1.5)
        focusRow(app, "tv.status.signIn")
        pause(1)
        press(.select, gap: 3)
        XCTAssertTrue(app.buttons["tv.signin.cancel"].waitForExistence(timeout: 15), "the Plex sign-in screen covers Settings")
        XCTAssertTrue(app.staticTexts["plex.tv/link"].exists)
        pause(3)
        back { signIn.exists }
        XCTAssertTrue(signIn.waitForExistence(timeout: 5), "Back returns to Settings")
        pause(1)
    }

    /// Signed in: Sign Out asks first, then returns to the signed-out Settings.
    func testSettingsSignOut() {
        let app = launch(Self.seed + ["-EnsembleTVSeedAccount", "YES", "-EnsembleTVOpenTab", "settings"])
        let signOut = app.buttons["tv.status.signOut"].firstMatch
        XCTAssertTrue(signOut.waitForExistence(timeout: 30), "a signed-in account offers Sign Out")
        press(.down, gap: 1.5)
        focusRow(app, "tv.status.signOut")
        pause(1)
        press(.select, gap: 2)
        let confirm = app.buttons["Sign Out"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "a confirmation appears")
        pause(1.5)
        XCTAssertTrue(app.buttons["Cancel"].firstMatch.hasFocus, "the dialog starts on Cancel")
        press(.right, gap: 1)
        XCTAssertTrue(confirm.hasFocus)
        press(.select, gap: 3)
        XCTAssertTrue(app.buttons["tv.status.signIn"].firstMatch.waitForExistence(timeout: 15), "signed out")
        pause(1)
    }

    /// Every Status row takes focus, so the remote scrolls to the last one, and Back returns to the tab bar.
    func testSettingsStatusRowsFocusable() {
        let app = launch(Self.seed + ["-EnsembleTVOpenTab", "settings"])
        let last = app.descendants(matching: .any)["tv.status.Profile storage"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 20))
        press(.down, gap: 1.5)
        for _ in 0..<30 where !last.hasFocus { press(.down, gap: 0.6) }
        XCTAssertTrue(last.hasFocus, "Down reaches the last Status row")
        pause(1.5)
        back { tab(app, "Settings").hasFocus }
        XCTAssertTrue(tab(app, "Settings").hasFocus, "Back from the bottom returns to the tab bar")
        pause(1)
    }

    /// Back from Now Playing goes to the tab bar; the tab keeps playing, and Right moves along the bar.
    func testBackFromNowPlayingReachesTabBar() {
        let app = launch(["-EnsembleTVSeedQueue", "YES", "-EnsembleTVOpenTab", "nowPlaying", "-ambientDelay", "600"])
        let playPause = app.buttons["nowPlaying.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 20))
        press(.down, gap: 1.5)
        XCTAssertTrue(waitForFocus(playPause), "Down from the tab bar enters the controls on play/pause")
        pause(1.5)
        back { self.tab(app, "Now Playing").hasFocus }
        XCTAssertTrue(tab(app, "Now Playing").hasFocus, "Back reaches the tab bar")
        XCTAssertFalse(playPause.hasFocus)
        XCTAssertTrue(app.staticTexts["Sample Track One"].exists, "playback goes on")
        pause(2)
    }

    /// Ambient mode counts idle time only while focus is inside the Now Playing tab: not on the tab bar, and not on another tab.
    func testAmbientNeverStartsFromTheTabBar() {
        let app = launch(["-EnsembleTVSeedQueue", "YES", "-EnsembleTVOpenTab", "nowPlaying", "-ambientDelay", "5"])
        XCTAssertTrue(app.buttons["nowPlaying.playPause"].waitForExistence(timeout: 20))
        XCTAssertTrue(tab(app, "Now Playing").hasFocus)
        pause(12)                    // more than twice the delay
        XCTAssertFalse(app.buttons["nowPlaying.wake"].exists, "the tab is only previewed from the bar")
        press(.left, gap: 1.2)       // Library: playback continues elsewhere
        pause(12)
        XCTAssertFalse(app.buttons["nowPlaying.wake"].exists)
        XCTAssertTrue(app.buttons["library.section.Albums"].exists, "idle on Library stays on Library")
    }

    // MARK: - Context Menus, Settings, and Sources

    /// Presses Down until the context-menu item has focus, then clicks it. Menu items are cells whose label sits on a child.
    private func chooseMenuItem(_ app: XCUIApplication, _ title: String) {
        let cell = app.cells.containing(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 5), "the menu offers \(title)")
        for _ in 0..<8 where !cell.hasFocus { press(.down, gap: 0.8) }
        XCTAssertTrue(cell.hasFocus, "\(title) has focus")
        press(.select, gap: 1.5)
    }

    private func gotoTab(_ app: XCUIApplication, _ title: String, from current: String, pressing direction: XCUIRemote.Button, times: Int) {
        for _ in 0..<8 where !tab(app, current).hasFocus { press(.up, gap: 0.8) }
        XCTAssertTrue(tab(app, current).hasFocus, "focus reaches the tab bar")
        press(direction, times: times, gap: 1.2)
        XCTAssertTrue(tab(app, title).hasFocus)
    }

    /// Long press an album, Pin to Home; Home shows a Pinned shelf; long press it there, Unpin from Home.
    func testPinAndUnpin() {
        let app = launch(Self.seed + ["-EnsembleTVOpenTab", "library"])
        enterLibrary(app)
        press(.right, gap: 1.5)
        let album = app.buttons["tv.album.Field Notes"]
        XCTAssertTrue(album.hasFocus)
        remote.press(.select, forDuration: 1.2)
        pause(1.5)
        chooseMenuItem(app, "Pin to Home")
        pause(1)
        gotoTab(app, "Home", from: "Library", pressing: .left, times: 1)
        XCTAssertTrue(app.staticTexts["Pinned"].waitForExistence(timeout: 10), "Home shows a Pinned shelf")
        press(.down, gap: 1.5)
        let pinned = app.buttons["tv.album.Field Notes"]
        XCTAssertTrue(pinned.waitForExistence(timeout: 5))
        XCTAssertTrue(pinned.hasFocus, "the Pinned shelf comes first")
        remote.press(.select, forDuration: 1.2)
        pause(1.5)
        chooseMenuItem(app, "Unpin from Home")
        pause(1.5)
        XCTAssertFalse(app.staticTexts["Pinned"].exists, "the shelf goes with its last pin")
    }

    /// Settings > Accent Color applies at once and is remembered across launches.
    func testAccentColor() {
        let seed = Self.seed + ["-EnsembleTVOpenTab", "settings"]
        let app = launch(seed)
        let green = app.buttons["Green"], blue = app.buttons["Blue"]
        XCTAssertTrue(green.waitForExistence(timeout: 20))
        press(.down, gap: 1.5)
        for _ in 0..<12 where ![green, blue].contains(where: \.hasFocus) && !app.buttons["Red"].hasFocus { press(.down, gap: 0.8) }
        focus(green, pressing: .right, limit: 8)
        press(.select, gap: 1.5)
        XCTAssertTrue(green.isSelected, "Green is chosen")
        app.terminate()
        let again = launch(seed)
        XCTAssertTrue(again.buttons["Green"].waitForExistence(timeout: 20))
        XCTAssertTrue(again.buttons["Green"].isSelected, "the choice is remembered")
        press(.down, gap: 1.5)
        for _ in 0..<12 where !again.buttons["Green"].hasFocus && !again.buttons["Blue"].hasFocus { press(.down, gap: 0.8) }
        focus(again.buttons["Blue"], pressing: .left, limit: 8)   // restore the default
        press(.select, gap: 1.5)
        XCTAssertTrue(again.buttons["Blue"].isSelected)
    }

    /// Settings > Sources lists the signed-in account's server and library with a selection toggle.
    func testSourcesList() {
        let app = launch(Self.seed + ["-EnsembleTVSeedAccount", "YES", "-EnsembleTVOpenTab", "settings"])
        let toggle = app.descendants(matching: .any)["tv.source.Music"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 30), "the seeded library is listed")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Seed Server'")).firstMatch.exists, "under its server")
        pause(1)
    }

    /// Library-only Apple Music songs (no catalog ID) cannot play on tvOS: the album lists them dimmed with the
    /// reason, and with nothing else in it Play and Shuffle are disabled.
    func testLibraryOnlyAppleMusicSongsAreMarked() {
        let app = launch(Self.seed + ["-EnsembleTVSeedAppleMusic", "YES", "-EnsembleTVOpenTab", "library"])
        enterLibrary(app)
        press(.right, gap: 1.5)
        let album = app.buttons["tv.album.Library Only"]
        XCTAssertTrue(album.waitForExistence(timeout: 10), "the Apple Music album is in Albums")
        for _ in 0..<8 where !album.hasFocus { press(.right, gap: 0.8) }
        XCTAssertTrue(album.hasFocus)
        press(.select, gap: 2.5)
        let row = app.buttons["tv.track.Library Only 1"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        XCTAssertFalse(row.isEnabled, "the song is dimmed and cannot be selected")
        XCTAssertTrue(app.staticTexts["Not playable on Apple TV"].firstMatch.exists, "it says why")
        XCTAssertFalse(app.buttons["detail.play"].isEnabled, "an album of unplayable songs has Play disabled")
        XCTAssertFalse(app.buttons["detail.shuffle"].isEnabled)
        pause(1)
    }

    /// Settings lists Apple Music with Connect; pressing it asks MusicKit for access and the app survives the answer.
    func testAppleMusicSourceEntry() {
        let app = launch(Self.seed + ["-EnsembleTVOpenTab", "settings"])
        let connect = app.buttons["tv.appleMusic.connect"].firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 20), "Settings offers Connect Apple Music")
        press(.down, gap: 1.5)
        focusRow(app, "tv.appleMusic.connect")
        pause(1)
        press(.select, gap: 4)
        XCTAssertEqual(app.state, .runningForeground, "requesting authorization does not crash")
        pause(1)
    }

    /// Play Next, then Play on another album: the queue is replaced, after asking when the queue was edited.
    func testPlayNextThenPlayAlbumReplacesQueue() {
        let app = launch(Self.seed + ["-EnsembleTVSeedQueue", "YES", "-EnsembleTVOpenTab", "library"])
        enterLibrary(app)
        press(.right, gap: 1.5)
        press(.select, gap: 2)                          // the first album
        let more = app.buttons["detail.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        for _ in 0..<4 where !hasFocusWithin(more) { press(.right, gap: 0.8) }   // Shuffle, then ⋯
        XCTAssertTrue(hasFocusWithin(more))
        press(.select, gap: 1.5)
        chooseMenuItem(app, "Play Next")
        press(.menu, gap: 2)                            // back to the grid
        press(.right, gap: 1.5)                         // the next album
        press(.select, gap: 2)
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForFocus(play))
        press(.select, gap: 2)
        let replace = app.buttons["Clear Queue and Play"].firstMatch
        if replace.waitForExistence(timeout: 4) {       // the queue held an edit: confirm
            XCTAssertTrue(app.buttons["Cancel"].firstMatch.hasFocus, "the dialog starts on Cancel")
            focus(replace, pressing: .up, limit: 2)       // the buttons are stacked
            press(.select, gap: 2)
        }
        XCTAssertTrue(app.buttons["nowPlaying.playPause"].waitForExistence(timeout: 15), "playback moves to Now Playing")
        XCTAssertTrue(app.staticTexts["Glass Hours 1"].waitForExistence(timeout: 10), "the second album's first song replaced the old one")
        pause(2)
    }

    /// Signing out drops every pushed screen: Library is back on its categories, not on the old album.
    func testSignOutResetsNavigation() {
        let app = launch(Self.seed + ["-EnsembleTVSeedAccount", "YES", "-EnsembleTVOpenTab", "library"])
        enterLibrary(app)
        press(.right, gap: 1.5)
        press(.select, gap: 2)
        XCTAssertTrue(app.buttons["tv.track.Field Notes 1"].waitForExistence(timeout: 10), "an album is open")
        gotoTab(app, "Settings", from: "Library", pressing: .right, times: 3)
        press(.down, gap: 1.5)
        focusRow(app, "tv.status.signOut")
        press(.select, gap: 2)
        let confirm = app.buttons["Sign Out"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        press(.right, gap: 1)
        press(.select, gap: 3)
        XCTAssertTrue(app.buttons["tv.status.signIn"].firstMatch.waitForExistence(timeout: 15), "signed out")
        gotoTab(app, "Library", from: "Settings", pressing: .left, times: 3)
        XCTAssertTrue(app.buttons["library.section.Albums"].waitForExistence(timeout: 10), "Library shows its categories")
        XCTAssertFalse(app.buttons["tv.track.Field Notes 1"].exists, "the old album is gone")
    }

    /// Moving between queue rows counts as interaction: ambient mode waits until the browsing stops.
    func testAmbientWaitsWhileBrowsingQueue() {
        let app = launch(["-EnsembleTVSeedQueue", "YES", "-EnsembleTVOpenTab", "nowPlaying", "-ambientDelay", "8"])
        let playPause = app.buttons["nowPlaying.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 20))
        enterControls(playPause)
        let focusedRow = app.cells.matching(NSPredicate(format: "hasFocus == true"))
        press(.down)
        press(.right, times: 4)
        for _ in 0..<3 where focusedRow.count == 0 { press(.up, gap: 0.7) }
        XCTAssertEqual(focusedRow.count, 1, "a queue row has focus")
        for index in 0..<6 {                       // 18 seconds of row moves, more than twice the delay
            press(index.isMultiple(of: 2) ? .down : .up, gap: 3)
            XCTAssertFalse(app.buttons["nowPlaying.wake"].exists, "browsing the queue is not idle")
        }
        XCTAssertTrue(app.buttons["nowPlaying.wake"].waitForExistence(timeout: 20), "idle again: ambient mode starts")
    }
}
