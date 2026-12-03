import EnsemblePersistence
import XCTest
@testable import EnsembleCore

/// What made up each card's number, on a fixed log. Monday 2026-11-30 is "now"; the week is 24 to 30 November.
extension StatsInsightsTests {
    private func breakdown(
        _ kind: InsightKind,
        _ rows: [ListenRecord],
        range: StatsRange = .week,
        hidden: Set<String> = [],
        labels: [String: String] = [:]
    ) async throws -> InsightBreakdown {
        let stats = try await makeService(rows)
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: range), now: now)
        return try await stats.breakdown(
            for: kind, snapshot: snapshot, sourceLabels: labels, now: now,
            hiddenIDs: { entries in Set(entries.filter { hidden.contains($0.title) }.map(\.id)) }
        )
    }

    func testDiscoveryListsNewAndFamiliarArtists() async throws {
        let found = try await breakdown(.discovery, [
            listen("old", artist: "Old Artist", at: "2026-09-01T09:00", seconds: 60),
            listen("old2", track: "t2", artist: "Old Artist", at: "2026-11-30T08:00", seconds: 300),
            listen("n1", track: "t3", artist: "New One", at: "2026-11-30T09:00", seconds: 600),
            listen("n2", track: "t4", artist: "New Two", at: "2026-11-29T09:00", seconds: 120),
            listen("n3", track: "t5", artist: "Hidden New", at: "2026-11-29T10:00", seconds: 900),
        ], hidden: ["Hidden New"])

        XCTAssertEqual(found.rows.map(\.title), ["New One", "New Two", "Old Artist"])
        XCTAssertEqual(found.rows.map(\.section), ["New Artists", nil, "Familiar Artists"])
        XCTAssertEqual(found.rows[0].detail, "10 min")
        XCTAssertEqual(found.rows[0].subtitle, "First heard Nov 30, 2026")
        XCTAssertEqual(found.rows[2].subtitle, "Since Sep 2026")
        XCTAssertEqual(found.rows[0].entryID, "artist:new one")
        XCTAssertEqual(found.entries.count, 3)
    }

    func testDevicesListMinutesPlaysShareAndTopArtist() async throws {
        let found = try await breakdown(.devices, [
            listen("a", artist: "A", device: "iPhone", platform: "iOS", at: "2026-11-30T09:00"),
            listen("b", track: "t2", artist: "A", device: "iPhone", platform: "iOS", at: "2026-11-30T10:00"),
            listen("c", track: "t3", artist: "B", device: "Mac", platform: "macOS", at: "2026-11-30T11:00"),
        ])
        // The bars already name the devices; the list below is the artists heard on each.
        XCTAssertEqual(found.rows.map(\.title), ["A", "B"])
        XCTAssertEqual(found.rows.map(\.detail), ["4 min", "2 min"])
        XCTAssertEqual(found.rows.map(\.section), ["iPhone · 4 min · 2 plays · 67%", "Mac · 2 min · 1 play · 33%"])
    }

    func testGenresAndDecadesNameTheirTopArtists() async throws {
        let genres = try await breakdown(.genres, [
            listen("a", artist: "A", genres: ["Rock", "Pop"], at: "2026-11-30T09:00", seconds: 240),
            listen("b", track: "t2", artist: "B", genres: ["Rock"], at: "2026-11-30T10:00", seconds: 120),
        ])
        XCTAssertEqual(genres.rows.map(\.title), ["A", "B", "A"])
        XCTAssertEqual(genres.rows.map(\.detail), ["2 min", "2 min", "2 min"])
        XCTAssertEqual(genres.rows.map(\.section), ["Rock · 4 min · 67%", nil, "Pop · 2 min · 33%"])
        XCTAssertEqual(Set(genres.rows.map(\.id)).count, 3, "an artist in two genres is two rows")

        let decades = try await breakdown(.decades, [
            listen("a", artist: "A", year: 1995, at: "2026-11-30T09:00"),
            listen("b", track: "t2", artist: "B", year: 1999, at: "2026-11-30T10:00", seconds: 240),
            listen("c", track: "t3", artist: "C", year: 2003, at: "2026-11-30T11:00"),
        ])
        XCTAssertEqual(decades.rows.map(\.title), ["B", "A", "C"])
        XCTAssertEqual(decades.rows.map(\.section), ["1990s · 6 min · 75%", nil, "2000s · 2 min · 25%"])
    }

    func testSpellingsOfOneArtistAreOneNameAndTheHeavierCleanOneShows() async throws {
        let found = try await breakdown(.genres, [
            listen("a", artist: "Beyonce", genres: ["R&B"], at: "2026-11-30T09:00", seconds: 120),
            listen("b", track: "t2", artist: "Beyoncé", genres: ["R&B"], at: "2026-11-30T10:00", seconds: 240),
            listen("c", track: "t3", artist: "Mon\u{FFFD}e", genres: ["R&B"], at: "2026-11-30T11:00", seconds: 600),
        ])
        // The damaged spelling is its own name (nothing ties it to a clean one) but never replaces a clean spelling.
        XCTAssertEqual(found.rows.map(\.title), ["Mon\u{FFFD}e", "Beyoncé"])
    }

    func testADamagedArtistSpellingIsTheCleanArtistItMatches() async throws {
        let rows = [
            listen("a", artist: "Janelle Monáe", genres: ["R&B"], at: "2026-11-30T09:00", seconds: 240),
            listen("b", track: "t2", artist: "Janelle Mon\u{FFFD}e", genres: ["R&B"], at: "2026-11-30T10:00", seconds: 120),
            // No clean "Zo\u{FFFD}" exists, so this stays as stored.
            listen("c", track: "t3", artist: "Zo\u{FFFD}", genres: ["R&B"], at: "2026-11-30T11:00", seconds: 60),
        ]
        let found = try await breakdown(.genres, rows)
        XCTAssertEqual(found.rows.map(\.title), ["Janelle Monáe", "Zo\u{FFFD}"])

        let stats = try await makeService(rows)
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)
        XCTAssertEqual(snapshot.artistCount, 2)
        XCTAssertEqual(snapshot.topArtists(by: .minutes).first?.title, "Janelle Monáe")
        XCTAssertEqual(snapshot.topArtists(by: .minutes).first?.seconds, 360)
    }

    func testSourcesListMinutesPlaysAndTopArtist() async throws {
        let found = try await breakdown(.sources, [
            listen("a", artist: "A", at: "2026-11-30T09:00", seconds: 240),
            listen("b", source: apple, track: "t2", artist: "B", at: "2026-11-30T10:00"),
        ], labels: [plex: "Plex", apple: "Apple Music"])
        XCTAssertEqual(found.rows.map(\.title), ["A", "B"])
        XCTAssertEqual(found.rows.map(\.section), ["Plex · 4 min · 1 play · 67%", "Apple Music · 2 min · 1 play · 33%"])
    }

    func testTheClockListsTopHoursAndWeekdayTotals() async throws {
        let found = try await breakdown(.listeningClock, [
            listen("a", at: "2026-11-25T17:00", seconds: 600),
            listen("b", track: "t2", at: "2026-11-30T09:00", seconds: 120),
        ])
        // The hour has a full no-break space before AM and PM (the system's narrow one vanishes at display sizes).
        XCTAssertEqual(found.rows.prefix(2).map { $0.title.replacingOccurrences(of: "\u{00A0}", with: " ") }, ["5 PM, Wednesdays", "9 AM, Mondays"])
        XCTAssertEqual(found.rows[0].detail, "10 min")
        XCTAssertEqual(found.rows[0].section, "Top Hours")
        let weekdays = found.rows.filter { $0.section == "By Weekday" || $0.section == nil }.suffix(7)
        XCTAssertEqual(weekdays.first?.title, "Monday")
        XCTAssertEqual(weekdays.first?.detail, "2 min")
        XCTAssertEqual(weekdays.first(where: { $0.title == "Wednesday" })?.detail, "10 min")
    }

    func testOnRepeatListsEveryRepeatDayAndMostSkippedItsRanking() async throws {
        let repeats = try await breakdown(.onRepeat, [
            listen("a", title: "Loop", at: "2026-11-30T08:00"),
            listen("b", title: "Loop", at: "2026-11-30T09:00"),
            listen("c", title: "Loop", at: "2026-11-30T10:00"),
            listen("d", title: "Loop", at: "2026-11-29T09:00"),
            listen("e", title: "Loop", at: "2026-11-29T10:00"),
            listen("f", track: "t2", title: "Once", at: "2026-11-28T10:00"),
        ])
        XCTAssertEqual(repeats.rows.map(\.detail), ["3 plays", "2 plays"])
        XCTAssertEqual(repeats.rows[0].subtitle, "Artist A · Nov 30, 2026")
        XCTAssertEqual(repeats.rows[0].section, "Biggest Repeat Days")

        let skipped = try await breakdown(.mostSkipped, [
            listen("a", title: "Skip me", at: "2026-11-30T08:00", completed: false),
            listen("b", title: "Skip me", at: "2026-11-30T09:00", completed: false),
            listen("c", title: "Skip me", at: "2026-11-30T10:00"),
            listen("d", track: "t2", title: "Once", at: "2026-11-29T09:00", completed: false),
        ])
        XCTAssertEqual(skipped.rows.map(\.title), ["Skip me", "Once"])
        XCTAssertEqual(skipped.rows[0].detail, "2 skips · 1 play")
        XCTAssertEqual(skipped.rows[1].detail, "1 skip · 0 plays")
    }

    func testTopAlbumListsItsSongs() async throws {
        let found = try await breakdown(.topAlbum, [
            listen("a", track: "t1", title: "One", album: "Big", at: "2026-11-30T08:00", seconds: 600),
            listen("b", track: "t2", title: "Two", album: "Big", at: "2026-11-30T09:00", seconds: 300),
            listen("c", track: "t3", title: "Other", album: "Small", at: "2026-11-30T10:00", seconds: 60),
        ])
        XCTAssertEqual(found.rows.map(\.title), ["One", "Two"])
        XCTAssertEqual(found.rows[0].detail, "1 play · 10 min")
        XCTAssertEqual(found.rows[0].section, "Songs on Big")
    }

    func testListeningTimeListsEachPeriodAndGivesTheCalendar() async throws {
        let found = try await breakdown(.listeningTime, [
            listen("a", at: "2026-11-28T09:00", seconds: 600),
            listen("b", track: "t2", at: "2026-11-29T09:00", seconds: 120),
            listen("c", track: "t3", at: "2026-11-30T09:00", seconds: 120),
        ])
        XCTAssertEqual(found.rows.count, 7)
        XCTAssertEqual(found.rows.first?.section, "By Day")
        XCTAssertEqual(found.rows.last?.title, "Mon, Nov 30")
        XCTAssertEqual(found.rows.last?.detail, "2 min")
        let calendar = try XCTUnwrap(found.calendar)
        XCTAssertEqual(calendar.minutes.count, 3)
        XCTAssertEqual(calendar.currentStreak, 3)
        XCTAssertEqual(calendar.longestStreak, 3)
        XCTAssertNil(calendar.note)

        // All time shows only the last 53 weeks, and says so.
        let allTime = try await breakdown(.listeningTime, [
            listen("old", at: "2020-03-01T09:00"),
            listen("new", track: "t2", at: "2026-11-30T09:00"),
        ], range: .allTime)
        let span = try XCTUnwrap(allTime.calendar?.span)
        XCTAssertEqual(allTime.calendar?.note, "Showing the last 53 weeks.")
        XCTAssertLessThanOrEqual(span.duration, 53 * 7 * 86_400 + 86_400)
        XCTAssertEqual(allTime.calendar?.longestStreak, 1)
    }

    func testCardsWithTheirOwnRowsHaveNoBreakdown() async throws {
        let found = try await breakdown(.milestones, [listen("a", at: "2026-11-30T09:00")])
        XCTAssertTrue(found.rows.isEmpty)
    }
}
