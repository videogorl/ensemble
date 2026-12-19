import XCTest

/// Shared Playlists on Apple TV, against the Debug in-memory iCloud stand-in (no iCloud writes). The seeded library
/// (`-EnsembleTVSeedLibrary`, owned by the fake account) holds the songs, and `-EnsembleTVSeedSharedPlaylist` builds a playlist
/// of five rows from them: a song nobody has, songs A, B and C, then A's metadata hinting B's copy.
@MainActor
final class TVSharedPlaylistUITests: TVUITestCase {
    private static let title = "Zz TV Playlist"
    private let cacheFolder = NSTemporaryDirectory() + "tv-shared-playlists-ui-\(UUID().uuidString)"

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: cacheFolder)
        super.tearDown()
    }

    /// Library > Playlists with the Shared Playlist seeded, focus on its card.
    private func launchOnSharedPlaylistCard() -> (app: XCUIApplication, card: XCUIElement) {
        let app = launch(
            ["-EnsembleTVSeedLibrary", "YES", "-EnsembleTVSeedAccount", "YES", "-EnsembleTVSeedSharedPlaylist", "YES", "-EnsembleTVOpenTab", "library",
             "-ambientDelay", "600", "-sync.masterEnabled", "YES", "-isShuffleEnabled", "NO", "-isSmartMixEnabled", "NO",
             "-isAutoplayEnabled", "NO", "-scrobblingEnabled", "NO"],
            environment: [
                "ENSEMBLE_AUTOMATION_MODE": "1", "ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY": "1",
                "ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_FOLDER": cacheFolder
            ]
        )
        XCTAssertTrue(app.buttons["library.section.Albums"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["tv.album.Field Notes"].waitForExistence(timeout: 30), "the seeded library loaded")
        press(.down, gap: 1.5)
        press(.down, times: 3, gap: 1.2)   // Artists, Songs, Playlists
        XCTAssertTrue(app.buttons["library.section.Playlists"].hasFocus)
        let card = app.buttons["tv.playlist.\(Self.title)"]
        XCTAssertTrue(card.waitForExistence(timeout: 60), "the Shared Playlist is in the playlists grid")
        press(.right, gap: 1.5)
        focus(card, pressing: .right, limit: 6)
        XCTAssertTrue(card.hasFocus)
        return (app, card)
    }

    /// The grid row says it is shared, never merges with the source playlists, and opens by its ID. The song nothing
    /// has is dimmed with its reason, and selecting it explains instead of playing.
    func testRowOpensPageAndUnavailableSongExplains() {
        let (app, card) = launchOnSharedPlaylistCard()
        XCTAssertTrue(card.label.contains("Shared Playlist") || app.images["Shared Playlist"].exists, "the card is marked as shared")
        XCTAssertTrue(app.buttons["tv.playlist.Evening Mix"].exists, "source playlists stay separate")
        press(.select, gap: 2)
        XCTAssertTrue(app.descendants(matching: .any)["cloudPlaylist.detail.title"].waitForExistence(timeout: 20), "the page opened")
        let missing = app.buttons["tv.track.Zz Song Nobody Has"]
        XCTAssertTrue(missing.waitForExistence(timeout: 20), "the missing song is listed")
        XCTAssertTrue(missing.isEnabled, "it can be selected, to say why")
        XCTAssertTrue(missing.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Not in your libraries'")).count > 0, "its row says why")
        press(.right, times: 3, gap: 0.8)   // Shuffle, More, then the nearest row
        focus(missing, pressing: .up, limit: 6)
        XCTAssertTrue(missing.hasFocus)
        press(.select, gap: 1.5)
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5), "selecting it explains")
        XCTAssertTrue(app.alerts.staticTexts["Not in your libraries"].exists)
        XCTAssertFalse(app.buttons["nowPlaying.playPause"].exists, "nothing started playing")
        press(.select, gap: 1.5)
    }

    /// Play starts the first available song and Next moves to the following copy, skipping nothing it can play.
    func testPlayThenSkip() {
        let (app, _) = launchOnSharedPlaylistCard()
        press(.select, gap: 2)
        XCTAssertTrue(app.buttons["tv.track.Zz Song Nobody Has"].waitForExistence(timeout: 20))
        let titles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tv.track.'")).allElementsBoundByIndex
            .map { String($0.identifier.dropFirst("tv.track.".count)) }
        XCTAssertEqual(titles.count, 5, "five rows: \(titles)")
        let play = app.buttons["detail.play"]
        XCTAssertTrue(waitForFocus(play), "Play has default focus")
        press(.select, gap: 3)
        XCTAssertTrue(app.buttons["nowPlaying.playPause"].waitForExistence(timeout: 30), "Play selects Now Playing")
        XCTAssertTrue(app.staticTexts[titles[1]].firstMatch.waitForExistence(timeout: 15), "the first available song plays, not the missing one")
        press(.down, gap: 1.5)
        let next = app.buttons["nowPlaying.Next"]
        focus(next, pressing: .right, limit: 4)
        XCTAssertTrue(next.hasFocus)
        press(.select, gap: 3)
        XCTAssertTrue(app.staticTexts[titles[2]].firstMatch.waitForExistence(timeout: 15), "Next plays the following song")
    }
}
