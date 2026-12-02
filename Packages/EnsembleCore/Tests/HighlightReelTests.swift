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

    func testPagesFollowTheDataAndInsightPreference() {
        let candidates = [entry(.artist, "a1"), entry(.song, "s1"), entry(.album, "b1")]
        let insights = [card(.genres), card(.discovery), card(.listeningTime), card(.listeningClock), card(.onRepeat)]
        let reel = HighlightReel.make(snapshot: snapshot(), candidates: candidates, items: StatsLibraryItems(), insights: insights)
        XCTAssertEqual(
            names(reel),
            ["total", "artist", "song", "album", "insight.listeningClock", "insight.onRepeat", "summary"]
        )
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
