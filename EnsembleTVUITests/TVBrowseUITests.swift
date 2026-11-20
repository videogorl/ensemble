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
}
