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

    func testInsightPagesFollowTheUsersCardsWithMixedSourcesFirst() {
        var mixed = card(.sources)
        mixed.mixesAppleMusicAndPlex = true
        let base = ["total", "artist", "song", "album"]
        let cases: [(String, [InsightCard], [String])] = [
            ("the first two cards in the user's order", [card(.genres), card(.discovery), card(.listeningClock)],
             ["insight.genres", "insight.discovery"]),
            ("Sources leads when Apple Music and Plex both had listening", [card(.genres), card(.discovery), mixed],
             ["insight.sources", "insight.genres"]),
            ("Sources from two Plex libraries keeps its place", [card(.genres), card(.discovery), card(.sources)],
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
