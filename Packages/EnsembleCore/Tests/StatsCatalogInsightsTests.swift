import XCTest
@testable import EnsembleCore

final class StatsCatalogInsightsTests: XCTestCase {
    private func song(_ title: String, artist: String, minutes: Double, plays: Int = 3) -> StatsEntry {
        StatsEntry(
            kind: .song, id: "song:\(artist)|\(title)", title: title, subtitle: artist,
            seconds: minutes * 60, plays: plays, sourceCompositeKey: "s", trackKey: title
        )
    }

    private func artist(_ name: String, minutes: Double) -> StatsEntry {
        StatsEntry(
            kind: .artist, id: "artist:\(StatsArtistKey.key(name))", title: name, subtitle: nil,
            seconds: minutes * 60, plays: 9, sourceCompositeKey: "s", trackKey: name
        )
    }

    private func snapshot(songs: [StatsEntry], artists: [StatsEntry]) -> StatsSnapshot {
        StatsSnapshot(
            period: StatsPeriod(range: .week), interval: nil, totalSeconds: 36_000, previousSeconds: nil,
            songCount: songs.count, artistCount: artists.count, buckets: [], songs: songs, artists: artists, albums: [],
            sources: nil, previousInterval: nil, artistNames: ArtistNameResolver(names: [String?]())
        )
    }

    func testTitlesMatchAcrossReleasesButNotAcrossRecordings() {
        let same: [(String, String)] = [
            ("Midnight City", "midnight city"),
            ("Midnight City (Remastered 2011)", "Midnight City"),
            ("Hotel California - 2013 Remaster", "Hotel California"),
            ("Africa - Single Version", "Africa"),
            ("Get Lucky (feat. Pharrell Williams)", "Get Lucky"),
            ("Ride (Radio Edit)", "Ride"),
            ("Get Lucky feat. Pharrell", "Get Lucky"),
            ("Don't Stop Believin'", "Dont Stop Believin"),
            ("Café del Mar [Deluxe Edition]", "Cafe del Mar"),
        ]
        for (lhs, rhs) in same {
            XCTAssertEqual(StatsCatalogInsights.normalizedTitle(lhs), StatsCatalogInsights.normalizedTitle(rhs), "\(lhs) vs \(rhs)")
        }
        let different: [(String, String)] = [("Creep", "Creep (Acoustic)"), ("Intro", "Outro"), ("Dance (With Me)", "Dance")]
        for (lhs, rhs) in different {
            XCTAssertNotEqual(StatsCatalogInsights.normalizedTitle(lhs), StatsCatalogInsights.normalizedTitle(rhs), "\(lhs) vs \(rhs)")
        }
        XCTAssertEqual(StatsCatalogInsights.normalizedTitle("(Remastered)"), "remastered", "a title that is only a mark keeps it")
    }

    func testAnAlternateTakeMatchesItsBaseTitleOnlyForTheTopSongsTest() {
        let takes: [(String, String)] = [
            ("Sophie's House (acoustic)", "Sophie's House"),
            ("Automatic (Live From Vevo)", "Automatic"),
            ("Therefore I Am - Live", "Therefore I Am"),
            ("Next Semester - Demo", "Next Semester"),
            ("Heathens (Some DJ Remix)", "Heathens"),
            ("Sunflower (From \"Spider-Man\")", "Sunflower"),
            ("Africa - From the Motion Picture", "Africa"),
            ("Get Lucky (Live) (feat. Pharrell)", "Get Lucky"),
        ]
        for (take, base) in takes {
            XCTAssertEqual(StatsCatalogInsights.baseTitle(take), StatsCatalogInsights.baseTitle(base), take)
            XCTAssertNotEqual(StatsCatalogInsights.normalizedTitle(take), StatsCatalogInsights.normalizedTitle(base), "\(take) stays its own song when merging")
        }
        XCTAssertEqual(StatsCatalogInsights.baseTitle("Dance (With Me)"), "dance with me")
        XCTAssertEqual(StatsCatalogInsights.baseTitle("Live Forever"), "live forever")
    }

    func testCopiesAndCreditsOfOneSongAreOneDeepCutUnderTheShortestTitle() {
        let moon = StatsCatalogInsights.deepCuts(
            artist: artist("Gorillaz", minutes: 40),
            songs: [
                song("The Moon Cave (feat. Asha Puthli, Bobby Womack)", artist: "Gorillaz", minutes: 10, plays: 2),
                song("The Moon Cave", artist: "Gorillaz", minutes: 20, plays: 4),
                song("Sophie's House (acoustic)", artist: "Gorillaz", minutes: 10),
                song("Feel Good Inc.", artist: "Gorillaz", minutes: 10),
            ],
            topTitles: [StatsCatalogInsights.baseTitle("Feel Good Inc."), StatsCatalogInsights.baseTitle("Sophie's House")], topCount: 50
        )
        XCTAssertEqual(moon.deepSongs.map(\.title), ["The Moon Cave"], "the acoustic take of a hit is not a deep cut")
        XCTAssertEqual(moon.deepSongs.first?.plays, 6)
        XCTAssertEqual(moon.deepSongs.first?.seconds, 1_800)
        XCTAssertEqual(moon.songCount, 3)
        XCTAssertEqual(moon.share, 0.6, accuracy: 0.0001)
    }

    func testDeepCutShareIsMinutesOutsideTheTopSongsAndTheCardNamesTheStandout() throws {
        let hits = Set(["midnight city", "wait"].map(StatsCatalogInsights.baseTitle))
        let m83 = StatsCatalogInsights.deepCuts(
            artist: artist("M83", minutes: 100),
            songs: [
                song("Midnight City (Remastered)", artist: "M83", minutes: 20), song("Wait", artist: "M83", minutes: 10),
                song("Sitting", artist: "M83", minutes: 50), song("Cell", artist: "M83", minutes: 20),
            ],
            topTitles: hits, topCount: 50
        )
        XCTAssertEqual(m83.share, 0.7, accuracy: 0.0001)
        XCTAssertEqual(m83.deepSongs.map(\.title), ["Sitting", "Cell"])

        let beck = StatsCatalogInsights.deepCuts(
            artist: artist("Beck", minutes: 60), songs: [song("Loser", artist: "Beck", minutes: 60)], topTitles: ["loser"], topCount: 20
        )
        XCTAssertEqual(beck.share, 0)

        let card = try XCTUnwrap(StatsCatalogInsights.deepCutsCard([m83, beck], considered: 3))
        XCTAssertEqual(card.number, "44%", "70 of 160 minutes")
        XCTAssertEqual(card.headline, "44% deep cuts across 2 artists.", "too few songs and minutes to name a standout")
        XCTAssertEqual(card.facts.first, "A deep cut is a song you played that is not among Apple Music's top 50 songs (fewer for some, as few as 20) for that artist.")
        XCTAssertEqual(card.entries.map(\.title), ["Sitting", "Cell"])
        XCTAssertTrue(card.facts.contains { $0.hasPrefix("Covers 2 of your top 3 artists.") && $0.contains("no confident match") })
        XCTAssertEqual(card.rows.first?.section, "M83 · 70% · 100 min")
        XCTAssertEqual(card.rows.first { $0.title == "No deep cuts this period" }?.section, "Beck · 0% · 60 min")
        XCTAssertNil(StatsCatalogInsights.deepCutsCard([m83], considered: 3), "one artist is not a pattern")

        let wide = (1...5).map { song("Deep \($0)", artist: "Lord Huron", minutes: 8) }
        let huron = StatsCatalogInsights.deepCuts(artist: artist("Lord Huron", minutes: 40), songs: wide, topTitles: ["hit"], topCount: 50)
        let named = try XCTUnwrap(StatsCatalogInsights.deepCutsCard([m83, huron], considered: 2))
        XCTAssertEqual(named.headline, "79% deep cuts. Most of all with Lord Huron: 100%.")
        XCTAssertEqual(named.facts.first, "A deep cut is a song you played that is not among Apple Music's top 50 songs for that artist.")
    }

    func testChartOverlapMatchesByTitleAndArtistAndTheHeadlineReadsAtZero() throws {
        let mine = [
            song("Get Lucky", artist: "Daft Punk", minutes: 90), song("Sitting", artist: "M83", minutes: 80),
            song("Wait", artist: "M83", minutes: 70),
        ]
        let chart = [
            CatalogChartEntry(title: "Blinding Lights", artist: "The Weeknd"),
            CatalogChartEntry(title: "Get Lucky (feat. Pharrell Williams & Nile Rodgers)", artist: "Daft Punk, Pharrell Williams & Nile Rodgers"),
            CatalogChartEntry(title: "Wait", artist: "Maroon 5"),
        ]
        let overlap = StatsCatalogInsights.overlap(
            name: "United States Top 200", chart: chart, songs: mine, artists: [artist("Daft Punk", minutes: 1), artist("M83", minutes: 1)]
        )
        XCTAssertEqual(overlap.matches.map(\.song.title), ["Get Lucky"], "Wait by M83 is not Wait by Maroon 5")
        XCTAssertEqual(overlap.matches.first?.userRank, 1)
        XCTAssertEqual(overlap.matches.first?.chartRank, 2)
        XCTAssertEqual(overlap.artists.map(\.artist.title), ["Daft Punk"], "M83 is not credited on the chart")
        XCTAssertEqual(overlap.artists.first?.chartRank, 2)

        let global = StatsCatalogInsights.overlap(name: "Global Top 100", chart: [chart[0]], songs: mine, artists: [])
        let card = try XCTUnwrap(StatsCatalogInsights.chartsCard([overlap, global], songCount: 3, artistCount: 2))
        XCTAssertEqual(card.headline, "1 of your top 3 songs is in the United States Top 200 · none in the Global Top 100.")
        XCTAssertEqual(card.compactRowCount, 2)
        XCTAssertTrue(card.rows.contains { $0.title == "Daft Punk" && $0.detail == "Best: Chart #2" && $0.section == "Your artists in the United States Top 200" })

        let none = StatsCatalogInsights.overlap(name: "Global Top 100", chart: [chart[0]], songs: mine, artists: [])
        XCTAssertEqual(
            StatsCatalogInsights.chartsCard([none], songCount: 3, artistCount: 2)?.headline,
            "None of your top songs are charting right now."
        )
    }

    func testLoaderLooksUpOnlyVisibleMatchedArtistsOncePerSessionAndLeavesTheCardOutWhenFewMatch() async throws {
        let lookups = Lookups()
        let client = AppleMusicCatalogInsightsClient(
            isAvailable: { true },
            searchArtists: { name in
                await lookups.record(name)
                // Only M83 and Beck are in the catalog, and Beck is spelled differently there.
                switch name {
                case "M83": return [CatalogArtist(id: "1", name: "M83")]
                case "Beck": return [CatalogArtist(id: "2", name: "BECK")]
                default: return [CatalogArtist(id: "3", name: "Someone Else")]
                }
            },
            topSongTitles: { _ in ["Midnight City", "Loser"] },
            storefront: { "us" },
            chart: { _ in [CatalogChartEntry(title: "Midnight City", artist: "M83")] }
        )
        let loader = AppleMusicCatalogInsightsLoader(client: client)
        func songs(_ artist: String) -> [StatsEntry] {
            [song("Midnight City", artist: artist, minutes: 5), song("B", artist: artist, minutes: 5), song("C", artist: artist, minutes: 5)]
        }
        let names = ["M83", "Beck", "Obscure Band", "Hidden One", "Tiny"]
        let artists = zip(names, [100, 90, 80, 70, 5]).map { artist($0, minutes: Double($1)) }
        let snap = snapshot(songs: names.flatMap(songs), artists: artists)
        let hidden: @Sendable ([StatsEntry]) async -> Set<String> = { entries in Set(entries.filter { $0.id.lowercased().contains("hidden one") }.map(\.id)) }

        let card = await loader.deepCuts(for: snap, hiddenIDs: hidden)
        XCTAssertEqual(card?.kind, .deepCuts)
        XCTAssertEqual(card?.facts[1], "Covers 2 of your top 3 artists. The rest had no confident match in Apple Music's catalog.")
        let first = await lookups.names
        XCTAssertEqual(first, ["M83", "Beck", "Obscure Band"], "hidden and under-floor artists are never looked up")

        _ = await loader.deepCuts(for: snap, hiddenIDs: hidden)
        let second = await lookups.names
        XCTAssertEqual(second, first, "the session remembers Apple's answers, matched or not")

        let unavailable = AppleMusicCatalogInsightsLoader(client: AppleMusicCatalogInsightsClient(
            isAvailable: { false }, searchArtists: { _ in [] }, topSongTitles: { _ in [] },
            storefront: { "us" }, chart: { _ in [] }
        ))
        let none = await unavailable.deepCuts(for: snap, hiddenIDs: hidden)
        XCTAssertNil(none)

        let charts = await loader.charts(for: snap, hiddenIDs: hidden)
        XCTAssertEqual(charts?.kind, .charts)
        XCTAssertTrue(charts?.headline.hasPrefix("1 of your top 12 songs is in the") == true, charts?.headline ?? "nil")
    }
}

private actor Lookups {
    private(set) var names: [String] = []
    func record(_ name: String) { names.append(name) }
}
