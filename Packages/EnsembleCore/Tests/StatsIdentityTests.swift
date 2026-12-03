import EnsemblePersistence
import XCTest
@testable import EnsembleCore

/// One identity mapping per load: cards, breakdowns, hidden artists and the copy shown agree. Monday
/// 2026-11-30 is "now"; the week is 24 to 30 November.
extension StatsInsightsTests {
    private func load(
        _ rows: [ListenRecord],
        range: StatsRange = .week,
        hidden: Set<String> = []
    ) async throws -> (stats: StatsService, snapshot: StatsSnapshot, hide: @Sendable ([StatsEntry]) async -> Set<String>) {
        let stats = try await makeService(rows)
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: range), now: now)
        return (stats, snapshot, { entries in Set(entries.filter { hidden.contains($0.title) }.map(\.id)) })
    }

    func testHiddenArtistsAreNamedInNoBreakdownRowButKeepTheirListening() async throws {
        let rows = [
            listen("a", artist: "Hidden", genres: ["Rock"], year: 1995, device: "iPhone", platform: "iOS", at: "2026-11-30T09:00", seconds: 600),
            listen("b", track: "t2", artist: "Shown", genres: ["Rock"], year: 1995, device: "iPhone", platform: "iOS", at: "2026-11-30T10:00", seconds: 60),
            listen("c", source: apple, track: "t3", artist: "Hidden", genres: ["Rock"], year: 1995, device: "iPhone", platform: "iOS", at: "2026-11-30T11:00", seconds: 60),
        ]
        let (stats, snapshot, hide) = try await load(rows, hidden: ["Hidden"])
        // Sources list the larger of its two sources first: Plex, 11 of the 12 minutes.
        for (kind, minutes) in [(InsightKind.devices, "12"), (.genres, "12"), (.decades, "12"), (.sources, "11")] {
            let found = try await stats.breakdown(for: kind, snapshot: snapshot, now: now, hiddenIDs: hide)
            // The Apple source heard only the hidden artist: its group stands alone, unnamed.
            XCTAssertEqual(found.rows.map(\.title), kind == .sources ? ["Shown", apple] : ["Shown"], "\(kind)")
            XCTAssertTrue(found.rows.first?.section?.contains("· ") == true && found.rows.first?.section?.contains("\(minutes) min") == true,
                          "\(kind): hidden listening still counts in the header")
        }
    }

    func testSpellingVotesAddUpBeforeTheyPick() async throws {
        // 6 min under "AC/DC" against two 4-minute listens under "ACDC": ACDC heard longer overall.
        let (stats, snapshot, hide) = try await load([
            listen("a", track: "t1", artist: "AC/DC", device: "Mac", platform: "macOS", at: "2026-11-30T09:00", seconds: 360),
            listen("b", track: "t2", artist: "ACDC", device: "Mac", platform: "macOS", at: "2026-11-30T10:00", seconds: 240),
            listen("c", track: "t3", artist: "ACDC", device: "Mac", platform: "macOS", at: "2026-11-30T11:00", seconds: 240),
        ])
        let found = try await stats.breakdown(for: .devices, snapshot: snapshot, now: now, hiddenIDs: hide)
        XCTAssertEqual(found.rows.map(\.title), ["ACDC"])
        XCTAssertEqual(snapshot.artistCount, 1)
    }

    func testTheCopyShownBelongsToTheSpellingShown() async throws {
        // "Beyoncé" is heard longest overall (two 150 s copies); the single heaviest copy is under "Beyonce".
        let (_, snapshot, _) = try await load([
            listen("a", track: "a", artist: "Beyoncé", at: "2026-11-30T09:00", seconds: 150),
            listen("b", track: "b", artist: "Beyoncé", at: "2026-11-30T10:00", seconds: 150),
            listen("c", track: "c", artist: "Beyonce", at: "2026-11-30T11:00", seconds: 200),
        ])
        let artist = try XCTUnwrap(snapshot.topArtists(by: .minutes).first)
        XCTAssertEqual(artist.title, "Beyoncé")
        XCTAssertEqual(artist.trackKey, "a")
    }

    func testCardsAndDetailsReadDamagedNamesThroughTheSameIdentities() async throws {
        let rows = [
            listen("a", track: "t1", title: "Loop", artist: "Janelle Monáe", album: "Big", at: "2026-11-30T08:00", seconds: 300),
            listen("b", track: "t1", title: "Loop", artist: "Janelle Mon\u{FFFD}e", album: "Big", at: "2026-11-30T09:00", seconds: 300),
            listen("c", track: "t2", title: "Other", artist: "Janelle Mon\u{FFFD}e", album: "Big", at: "2026-11-30T10:00", seconds: 60),
            listen("d", track: "t3", title: "Skip", artist: "Janelle Mon\u{FFFD}e", album: "Small", at: "2026-11-29T10:00", completed: false),
            listen("e", track: "t3", title: "Skip", artist: "Janelle Monáe", album: "Small", at: "2026-11-29T11:00"),
        ]
        let (stats, snapshot, hide) = try await load(rows)
        let cards = Dictionary(uniqueKeysWithValues: try await stats.insights(for: snapshot, now: now, hiddenIDs: hide).map { ($0.kind, $0) })
        // Two plays of one song under two spellings are one song played twice that day.
        XCTAssertEqual(cards[.onRepeat]?.number, "2")
        XCTAssertEqual(cards[.onRepeat]?.featuredEntry?.title, "Loop", "the reel shows the song's cover")

        let album = try await stats.breakdown(for: .topAlbum, snapshot: snapshot, now: now, hiddenIDs: hide)
        XCTAssertEqual(album.rows.map(\.title), ["Loop", "Other"])

        // The clean spelling is only in a completed play; the skip still shows that play.
        let skipped = try await stats.breakdown(for: .mostSkipped, snapshot: snapshot, now: now, hiddenIDs: hide)
        XCTAssertEqual(skipped.rows.first?.detail, "1 skip · 1 play")
    }

    func testAllTimeOverOneYearKeepsListeningTimeWithoutATrend() async throws {
        let (stats, snapshot, hide) = try await load([
            listen("a", at: "2026-11-29T09:00", seconds: 600),
            listen("b", track: "t2", at: "2026-11-30T09:00", seconds: 600),
        ], range: .allTime)
        let card = try await stats.insights(for: snapshot, now: now, hiddenIDs: hide).first { $0.kind == .listeningTime }
        XCTAssertNotNil(card)
        XCTAssertNil(card?.trend)
        XCTAssertEqual(card?.facts.first, "Current streak 2 days · longest 2 days")
    }

    func testASubtitleNeverFallsThroughToAnUncheckedArtist() async throws {
        // Nine artists on one device; the eight most heard are hidden. The ninth was never checked, so no name shows.
        let rows = (1...9).map { index in
            listen("r\(index)", track: "t\(index)", artist: "Artist \(index)", device: "Mac", platform: "macOS",
                   at: "2026-11-30T09:\(String(format: "%02d", index))", seconds: TimeInterval(1_000 - index * 10))
        }
        let (stats, snapshot, hide) = try await load(rows, hidden: Set((1...8).map { "Artist \($0)" }))
        let found = try await stats.breakdown(for: .devices, snapshot: snapshot, now: now, hiddenIDs: hide)
        XCTAssertEqual(found.rows.map(\.title), ["Mac"], "no artist was checked and shown, so the group stands alone")
    }

    func testOnRepeatNeverPicksAWinnerBeyondTheSongsChecked() async throws {
        // 101 songs repeat; all are hidden. Only the top 100 are checked, so the 101st must not win.
        let rows = (0...100).flatMap { index in
            (0..<2).map { play in
                listen("s\(index)-\(play)", track: "t\(index)", title: "Song \(index)", at: "2026-11-30T\(String(format: "%02d", play + 1 + index / 60)):\(String(format: "%02d", index % 60))")
            }
        }
        let (stats, snapshot, hide) = try await load(rows, hidden: Set((0...100).map { "Song \($0)" }))
        let cards = try await stats.insights(for: snapshot, now: now, hiddenIDs: hide)
        XCTAssertNil(cards.first { $0.kind == .onRepeat })
    }

    func testTheOrbitRecentresOnAnArtistAndListsTheirSongs() async throws {
        let rows = (1...4).flatMap { artist in
            (1...2).map { song in
                listen("a\(artist)-\(song)", track: "t\(artist)\(song)", title: "Song \(artist).\(song)", artist: "Artist \(artist)",
                       at: "2026-11-30T0\(artist):0\(song)", seconds: TimeInterval(1_200 - artist * 100 - song * 10))
            }
        }
        let (stats, snapshot, hide) = try await load(rows)
        let cards = try await stats.insights(for: snapshot, now: now, hiddenIDs: hide)
        let orbit = try XCTUnwrap(cards.first { $0.kind == .artistOrbit })
        guard case let .orbit(shares) = orbit.chart else { return XCTFail("no orbit") }
        XCTAssertEqual(shares.first?.label, "Artist 1")

        let third = try XCTUnwrap(shares[2].entryID)
        let moved = orbit.recentred(on: third)
        guard case let .orbit(movedShares) = moved.chart else { return XCTFail("no orbit") }
        XCTAssertEqual(movedShares.map(\.label), ["Artist 3", "Artist 1", "Artist 2", "Artist 4"])
        XCTAssertTrue(moved.headline.hasPrefix("Artist 3 is at the center"))
        XCTAssertEqual(moved.numberCaption, "minutes with Artist 3")
        XCTAssertEqual(orbit.recentred(on: shares[0].entryID ?? ""), orbit, "the centre stays the centre")

        let songs = try await stats.breakdown(for: .artistOrbit, snapshot: snapshot, now: now, artistID: third, hiddenIDs: hide)
        XCTAssertEqual(songs.rows.map(\.title), ["Song 3.1", "Song 3.2"])
        XCTAssertEqual(songs.rows.first?.section, "Top Songs by Artist 3")
    }
}
