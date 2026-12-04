import XCTest
@testable import EnsembleCore

final class HighlightReelTests: XCTestCase {
    private func entry(_ kind: StatsEntry.Kind, _ id: String, seconds: TimeInterval = 600) -> StatsEntry {
        StatsEntry(kind: kind, id: id, title: id, subtitle: nil, seconds: seconds, plays: 3, sourceCompositeKey: "s", trackKey: id)
    }

    private func snapshot(seconds: TimeInterval = 3_600) -> StatsSnapshot {
        StatsSnapshot(
            period: StatsPeriod(range: .week), interval: nil, totalSeconds: seconds, previousSeconds: nil,
            songCount: 0, artistCount: 0, buckets: [], songs: [], artists: [], albums: [],
            sources: nil, previousInterval: nil, artistNames: ArtistNameResolver(names: [String?]())
        )
    }

    private func card(_ kind: InsightKind) -> InsightCard {
        InsightCard(kind: kind, headline: "h", number: "1", numberCaption: "c", facts: [], chart: .orbit([]))
    }

    private func names(_ reel: HighlightReel?) -> [String]? { reel?.pages.map(\.name) }

    func testInsightPagesFollowTheUsersCardsWithoutSources() {
        let base = ["total", "artist", "song", "album"]
        let cases: [(String, [InsightCard], [String])] = [
            ("the first two cards in the user's order", [card(.genres), card(.discovery), card(.listeningClock)],
             ["insight.genres", "insight.discovery"]),
            ("Sources stays in Insights", [card(.sources), card(.genres), card(.discovery)],
             ["insight.genres", "insight.discovery"]),
            ("Top Album is said by the album page", [card(.topAlbum), card(.onRepeat)], ["insight.onRepeat"]),
            ("no cards, no insight pages", [], []),
        ]
        let candidates = [entry(.artist, "a1"), entry(.song, "s1"), entry(.album, "b1")]
        for (name, insights, expected) in cases {
            let reel = HighlightReel.make(snapshot: snapshot(), candidates: candidates, items: StatsLibraryItems(), insights: insights)
            XCTAssertEqual(names(reel), base + expected + ["summary"], name)
        }
    }

    // MARK: - Parts

    private func part(
        _ month: Int, seconds: TimeInterval, artists: [String] = [], songs: [String] = [], albums: [String] = []
    ) -> StatsPeriodPart {
        let start = Date(timeIntervalSince1970: Double(month) * 2_600_000)
        return StatsPeriodPart(
            interval: DateInterval(start: start, duration: 2_600_000), seconds: seconds, plays: 10,
            artists: artists.map { entry(.artist, $0) }, songs: songs.map { entry(.song, $0) }, albums: albums.map { entry(.album, $0) }
        )
    }

    func testPagesWithPartsFollowTheProposedOrderAndKeepOneInsight() {
        let parts = StatsPeriodParts(unit: .month, parts: [
            part(0, seconds: 3_000, artists: ["a1"], songs: ["s1"], albums: ["b1"]),
            part(1, seconds: 9_000, artists: ["a2"], songs: ["s2"], albums: ["b2"]),
            part(2, seconds: 0),
        ])
        let candidates = [entry(.artist, "a1"), entry(.song, "s1"), entry(.album, "b1")]
        let reel = HighlightReel.make(
            snapshot: snapshot(), candidates: candidates, items: StatsLibraryItems(),
            insights: [card(.sources), card(.genres), card(.discovery)], parts: parts
        )
        XCTAssertEqual(names(reel), [
            "total", "busiestParts", "artist", "byPart.artist", "song", "byPart.song", "album", "byPart.album",
            "insight.genres", "summary",
        ])
        XCTAssertEqual(reel?.busiestParts.map(\.seconds), [9_000, 3_000], "most first; a part without listening is not ranked")
        XCTAssertEqual(reel?.partTiles[.artist]?.map(\.entry?.id), ["a1", "a2", nil], "every part keeps its tile, empty ones too")

        // A week's days have no leaders: only the busiest-days page joins.
        let week = StatsPeriodParts(unit: .day, parts: [part(0, seconds: 600), part(1, seconds: 1_200)])
        let weekReel = HighlightReel.make(snapshot: snapshot(), candidates: candidates, items: StatsLibraryItems(), insights: [], parts: week)
        XCTAssertEqual(names(weekReel), ["total", "busiestParts", "artist", "song", "album", "summary"])
    }

    func testPartTilesPassOverHiddenMediaAndNeedTwoNamedParts() {
        var items = StatsLibraryItems()
        items.hidden = ["a1"]
        let parts = StatsPeriodParts(unit: .week, parts: [
            part(0, seconds: 3_000, artists: ["a1", "a3"], songs: ["s1"]),
            part(1, seconds: 2_000, artists: ["a2"]),
            part(2, seconds: 50, artists: []),
        ])
        let reel = HighlightReel.make(
            snapshot: snapshot(), candidates: [entry(.artist, "a2"), entry(.song, "s1")], items: items, insights: [], parts: parts
        )
        XCTAssertEqual(reel?.partTiles[.artist]?.map(\.entry?.id), ["a3", "a2", nil], "a hidden leader gives way to the next")
        XCTAssertNil(reel?.partTiles[.song], "one named week is not a page")
        XCTAssertEqual(names(reel), ["total", "busiestParts", "artist", "byPart.artist", "song", "summary"])
    }

    func testByPartPagesGetTheirOwnSongsFromTheBusiestPartFirst() {
        var items = StatsLibraryItems()
        for id in ["s1", "s2", "s3", "s4", "s5"] { items.tracks[id] = Track(id: id, key: id, title: id) }
        let parts = StatsPeriodParts(unit: .month, parts: [
            part(0, seconds: 3_000, songs: ["s1", "s3"]),
            part(1, seconds: 9_000, songs: ["s2"]),
        ])
        let songs = ["s1", "s2", "s3", "s4", "s5"].map { entry(.song, $0) }
        guard let reel = HighlightReel.make(snapshot: snapshot(), candidates: songs, items: items, insights: [], parts: parts) else {
            return XCTFail("no reel")
        }
        let picks = ReelClipPlanner.plan(for: reel).map { $0.first?.id }
        let byPage = Dictionary(uniqueKeysWithValues: zip(reel.pages.map(\.name), picks))
        XCTAssertEqual(byPage["song"], "s1")
        XCTAssertEqual(byPage["byPart.song"], "s2", "the busiest month's top song")
        XCTAssertEqual(Set(picks.compactMap { $0 }).count, picks.compactMap { $0 }.count, "no song repeats while others remain: \(picks)")
    }

    func testEachPageGetsItsOwnSongWhateverInsightsAreChosen() {
        var items = StatsLibraryItems()
        for id in ["s1", "s2", "s3", "s4", "s5", "s6", "s7"] { items.tracks[id] = Track(id: id, key: id, title: id) }
        let songs = items.tracks.keys.sorted().map { entry(.song, $0) }
        // Both insights feature the top song, which the song page also wants.
        var repeatCard = card(.onRepeat)
        repeatCard.featuredEntry = songs[0]
        var skipped = card(.mostSkipped)
        skipped.featuredEntry = songs[0]
        let reel = HighlightReel.make(snapshot: snapshot(), candidates: songs, items: items, insights: [repeatCard, skipped])
        let picks = reel.map { ReelClipPlanner.plan(for: $0).compactMap { $0.first?.id } } ?? []
        XCTAssertEqual(picks.count, reel?.pages.count)
        XCTAssertEqual(Set(picks).count, picks.count, "no song repeats while others remain: \(picks)")
    }

    func testHiddenEntriesNeverAppearAndNeedingThreePagesDropsTheReel() {
        var items = StatsLibraryItems()
        items.hidden = ["a1", "s1"]
        let candidates = [entry(.artist, "a1"), entry(.artist, "a2"), entry(.song, "s1"), entry(.album, "b1")]
        let reel = HighlightReel.make(snapshot: snapshot(), candidates: candidates, items: items, insights: [])
        XCTAssertEqual(reel?.artists.map(\.id), ["a2"])
        XCTAssertEqual(names(reel), ["total", "artist", "album", "summary"])

        items.hidden = ["a1", "a2", "s1", "b1"]
        XCTAssertNil(HighlightReel.make(snapshot: snapshot(), candidates: candidates, items: items, insights: []))
        // A total page and one more is still too few.
        XCTAssertNil(HighlightReel.make(snapshot: snapshot(), candidates: [], items: StatsLibraryItems(), insights: [card(.onRepeat)]))
    }

    func testAnEmptyPeriodHasNoReelAndEachListIsCapped() {
        let artists = (1...8).map { entry(.artist, "a\($0)") }
        XCTAssertNil(HighlightReel.make(snapshot: snapshot(seconds: 0), candidates: artists, items: StatsLibraryItems(), insights: []))
        let reel = HighlightReel.make(snapshot: snapshot(), candidates: artists, items: StatsLibraryItems(), insights: [])
        XCTAssertEqual(reel?.artists.count, 5)
        XCTAssertEqual(names(reel), ["total", "artist", "summary"])
    }
}
