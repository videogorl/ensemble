import EnsemblePersistence
import XCTest
@testable import EnsembleCore

final class StatsInsightsTests: XCTestCase {
    let plex = "plex:acct:srv:3"
    let apple = "appleMusic:device:system:library"

    func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = 2
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text + ":00Z")!
    }

    /// Monday 2026-11-30, noon UTC.
    var now: Date { date("2026-11-30T12:00") }

    func listen(
        _ id: String,
        source: String? = nil,
        track: String = "t1",
        title: String? = nil,
        artist: String = "Artist A",
        album: String = "Album A",
        genres: [String] = [],
        year: Int = 0,
        device: String? = nil,
        platform: String? = nil,
        at: String,
        seconds: TimeInterval = 120,
        completed: Bool = true,
        context: (kind: String, id: String?)? = nil,
        origin: ListenOrigin = .ensemble
    ) -> ListenRecord {
        ListenRecord(
            id: id, sourceCompositeKey: source ?? plex, trackKey: track, title: title ?? "Song \(track)",
            artistName: artist, albumName: album, genreNames: genres, year: year, duration: 200,
            startedAt: date(at), secondsListened: origin == .ensemble ? seconds : 0,
            completed: completed, skipped: !completed, contextKind: context?.kind, contextID: context?.id, deviceName: device, devicePlatform: platform, origin: origin
        )
    }

    /// A service over an on-disk log holding `rows`.
    func makeService(_ rows: [ListenRecord], zone: String = "UTC") async throws -> StatsService {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let repository = ListeningHistoryRepository(coreDataStack: .onDisk(at: directory.appendingPathComponent("Stats.sqlite")))
        for row in rows {
            if row.origin == .ensemble {
                try await repository.record(row)
            } else {
                _ = try await repository.importListens([row])
            }
        }
        return StatsService(reader: repository, calendar: calendar(zone))
    }

    private func cards(
        _ rows: [ListenRecord],
        range: StatsRange = .week,
        offset: Int = 0,
        zone: String = "UTC",
        sources: Set<String>? = nil,
        now override: Date? = nil,
        hidden: Set<String> = [],
        labels: [String: String] = [:],
        playlists: [String: StatsPlaylist] = [:]
    ) async throws -> [InsightKind: InsightCard] {
        let stats = try await makeService(rows, zone: zone)
        let at = override ?? now
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: range, offset: offset), sources: sources, now: at)
        // Before the thin-period gate, so each card's own rules are tested on small logs.
        let result = try await stats.allInsights(
            for: snapshot, sources: sources, sourceLabels: labels, now: at,
            playlists: { ids in playlists.filter { ids.contains($0.key) } },
            hiddenIDs: { entries in Set(entries.filter { hidden.contains($0.title) }.map(\.id)) }
        )
        return Dictionary(uniqueKeysWithValues: result.map { ($0.kind, $0) })
    }

    // MARK: - Listening time

    /// Now is Monday 30 November, noon. November's finished days split into 1–14 and 15–29; today is still going
    /// and is left out. A week's halves are three days each, too short to compare.
    func testListeningTimeComparesOnlyFinishedHalvesOfAWeekOrMoreThatDifferNotably() async throws {
        let today = listen("today", track: "t9", at: "2026-11-30T09:00", seconds: 6_000)
        let cases: [(name: String, rows: [ListenRecord], range: StatsRange, offset: Int, headline: String, trend: StatsTrend?)] = [
            ("more", [listen("a", at: "2026-11-05T09:00", seconds: 60), listen("b", track: "t2", at: "2026-11-20T09:00", seconds: 1_200), today],
             .month, 0, "On average, you listened more during Nov 15", .up),
            ("less", [listen("a", at: "2026-11-05T09:00", seconds: 1_200), listen("b", track: "t2", at: "2026-11-20T09:00", seconds: 60), today],
             .month, 0, "On average, you listened less during Nov 15", .down),
            ("within 10%", [listen("a", at: "2026-11-05T09:00", seconds: 600), listen("b", track: "t2", at: "2026-11-20T09:00", seconds: 600), today],
             .month, 0, "You have listened for 120 minutes so far.", nil),
            ("halves under a week", [listen("a", at: "2026-11-25T09:00", seconds: 60), listen("b", track: "t2", at: "2026-11-29T09:00", seconds: 6_000)],
             .week, 0, "You have listened for 101 minutes so far.", nil),
            ("a finished month", [listen("a", at: "2026-10-05T09:00", seconds: 600), listen("b", track: "t2", at: "2026-10-20T09:00", seconds: 630)],
             .month, -1, "You listened for 21 minutes.", nil),
        ]
        for test in cases {
            let card = try await cards(test.rows, range: test.range, offset: test.offset)[.listeningTime]
            XCTAssertTrue(card?.headline.hasPrefix(test.headline) == true, "\(test.name): \(card?.headline ?? "no card")")
            XCTAssertEqual(card?.trend, test.trend, test.name)
        }

        let more = try await cards(cases[0].rows, range: .month)[.listeningTime]
        guard case let .trend(points, split, earlier, recent, _)? = more?.chart else { return XCTFail("no trend") }
        XCTAssertEqual(points.count, 30)
        XCTAssertEqual(split, 14)
        XCTAssertEqual(points.map(\.isPartial), Array(repeating: false, count: 29) + [true])
        // Today's 100 minutes are drawn but not averaged.
        XCTAssertEqual(earlier, 1.0 / 14, accuracy: 0.001)
        XCTAssertEqual(recent, 20.0 / 15, accuracy: 0.001)
        XCTAssertEqual(more?.number, "1")
        XCTAssertTrue(more?.facts.contains("Today is still going, so it is left out of the averages.") == true)
        XCTAssertTrue(more?.facts.contains { $0.hasPrefix("Busiest day:") } == true)
    }

    func testSixMonthAveragesCountAPartialFirstWeekByItsDays() async throws {
        let card = try await cards(
            [
                listen("early", at: "2026-05-10T09:00", seconds: 80 * 600),
                listen("late", track: "t2", at: "2026-08-10T09:00", seconds: 84 * 636),
            ], range: .sixMonths, now: date("2026-10-15T12:00"))[.listeningTime]
        guard case let .trend(_, split, earlier, recent, _)? = card?.chart else { return XCTFail("no trend") }
        XCTAssertEqual(split, 12)
        XCTAssertEqual(earlier, 70, accuracy: 0.001)
        XCTAssertEqual(recent, 74.2, accuracy: 0.001)
        XCTAssertEqual(card?.number, "72")
        XCTAssertNil(card?.trend, card?.headline ?? "")
    }

    // MARK: - Listening clock

    func testTheClockNamesThePeakHourInLocalTime() async throws {
        // Thursday 26 November 01:30 UTC is Wednesday 17:30 in Los Angeles.
        let found = try await cards([
            listen("a", at: "2026-11-26T01:30", seconds: 60),
            listen("b", track: "t2", at: "2026-11-26T01:40", seconds: 900),
            listen("c", track: "t3", at: "2026-11-26T07:00", seconds: 100),
        ], zone: "America/Los_Angeles")

        let card = try XCTUnwrap(found[.listeningClock])
        // One Wednesday is a day, not a habit.
        XCTAssertEqual(card.headline, "Your peak hour was 5\u{00A0}PM on Wednesday.")
        let twoWednesdays = try await cards([
            listen("a", at: "2026-11-19T01:30", seconds: 900),
            listen("b", track: "t2", at: "2026-11-26T01:40", seconds: 900),
        ], range: .month, zone: "America/Los_Angeles")
        XCTAssertEqual(twoWednesdays[.listeningClock]?.headline, "Your peak hour is 5\u{00A0}PM on Wednesdays.")
        guard case let .clock(minutes, firstWeekday) = card.chart else { return XCTFail("no clock") }
        XCTAssertEqual(firstWeekday, 2)
        XCTAssertEqual(minutes.count, 168)
        XCTAssertEqual(minutes[(4 - 1) * 24 + 17], 16, accuracy: 0.001) // Wednesday is weekday 4, hour 17
    }

    // MARK: - Streak (a fact on Listening Time)

    private func streakFact(_ card: InsightCard?) -> String? {
        card?.facts.first { $0.contains("streak") }
    }

    func testAStreakRunsAcrossLocalMidnightNotUTCMidnight() async throws {
        // 07:30 and 08:30 UTC on 29 November are 23:30 on the 28th and 00:30 on the 29th in Los Angeles.
        let found = try await cards([
            listen("a", at: "2026-11-29T07:30"),
            listen("b", track: "t2", at: "2026-11-29T08:30"),
        ], zone: "America/Los_Angeles", now: date("2026-11-30T03:00"))
        let sameDayUTC = try await cards([
            listen("a", at: "2026-11-29T07:30"),
            listen("b", track: "t2", at: "2026-11-29T08:30"),
        ], now: date("2026-11-30T12:00"))

        XCTAssertEqual(streakFact(found[.listeningTime]), "Current streak 2 days · longest 2 days")
        XCTAssertEqual(streakFact(sameDayUTC[.listeningTime]), "Current streak 1 day · longest 1 day")
        XCTAssertNil(found[.streak], "the Streak card is retired")
    }

    func testTheCurrentStreakCountsOnlyWhileItReachesTodayOrYesterday() async throws {
        let running = try await cards([
            listen("a", at: "2026-11-28T09:00"),
            listen("b", track: "t2", at: "2026-11-29T09:00"),
            listen("c", track: "t3", at: "2026-11-30T09:00"),
            listen("d", track: "t4", at: "2026-11-25T09:00"),
        ])
        let broken = try await cards([
            listen("a", at: "2026-11-24T09:00"),
            listen("b", track: "t2", at: "2026-11-25T09:00"),
            listen("c", track: "t3", at: "2026-11-26T09:00"),
        ])
        let earlierWeek = try await cards([
            listen("a", at: "2026-11-20T09:00"),
            listen("b", track: "t2", at: "2026-11-21T09:00"),
        ], offset: -1)

        XCTAssertEqual(streakFact(running[.listeningTime]), "Current streak 3 days · longest 3 days")
        XCTAssertEqual(streakFact(broken[.listeningTime]), "Longest streak 3 days · no current streak")
        XCTAssertEqual(streakFact(earlierWeek[.listeningTime]), "Longest streak 2 days · no current streak")
    }

    // MARK: - Discovery

    func testDiscoveryLooksAtAllEarlierHistory() async throws {
        let found = try await cards([
            listen("old", artist: "Old Artist", at: "2026-09-01T09:00", seconds: 60),
            listen("old2", track: "t2", artist: "Old Artist", at: "2026-11-30T08:00", seconds: 300),
            listen("new", track: "t3", artist: "New Artist", at: "2026-11-30T09:00", seconds: 100),
        ])
        let nothingEarlier = try await cards([
            listen("a", artist: "New Artist", at: "2026-11-29T09:00"),
        ])

        let card = try XCTUnwrap(found[.discovery])
        XCTAssertEqual(card.number, "1")
        XCTAssertEqual(card.headline, "You discovered 1 new artist, 25% of your listening time.")
        XCTAssertNil(nothingEarlier[.discovery])
    }

    func testDiscoveryIsHiddenWhenEveryArtistIsNewOrNoneIs() async throws {
        let allTime = try await cards([
            listen("a", artist: "A", at: "2026-01-02T09:00"),
            listen("b", track: "t2", artist: "B", at: "2026-11-30T09:00"),
        ], range: .allTime)
        let noneNew = try await cards([
            listen("a", artist: "A", at: "2026-09-02T09:00"),
            listen("b", track: "t2", artist: "A", at: "2026-11-30T09:00"),
        ])

        XCTAssertNil(allTime[.discovery])
        XCTAssertNil(noneNew[.discovery])
    }

    // MARK: - Devices

    func testDevicesShowOnlyRowsThatKnowTheirDevice() async throws {
        let found = try await cards([
            listen("a", device: "Felicity's iPhone", platform: "iOS", at: "2026-11-30T09:00", seconds: 300),
            listen("b", track: "t2", device: "Mac Studio", platform: "macOS", at: "2026-11-30T10:00", seconds: 100),
            listen("c", track: "t3", at: "2026-11-29T10:00", origin: .plexHistory),
        ])
        let none = try await cards([
            listen("c", at: "2026-11-29T10:00", origin: .plexHistory),
        ])

        let card = try XCTUnwrap(found[.devices])
        XCTAssertEqual(card.number, "2")
        // Grouped by kind of device, never by a device's own (host or person) name.
        guard case let .shares(_, deviceShares) = card.chart else { return XCTFail("no shares") }
        XCTAssertEqual(Set(deviceShares.map(\.label)), ["iPhone", "Mac"])
        XCTAssertTrue(card.headline.contains("75% of your listening with a known device"), card.headline)
        XCTAssertTrue(card.facts.contains { $0.hasPrefix("Device information covers") })
        XCTAssertNil(none[.devices])

        // Full coverage says nothing about coverage; one kind of device alone is no share.
        let all = try await cards([
            listen("a", device: "Phone", platform: "iOS", at: "2026-11-30T09:00"),
            listen("b", track: "t2", device: "Mac", platform: "macOS", at: "2026-11-30T10:00"),
        ])
        XCTAssertEqual(all[.devices]?.facts, [])
        let one = try await cards([listen("a", device: "Phone", platform: "iOS", at: "2026-11-30T09:00")])
        XCTAssertNil(one[.devices])
    }

    // MARK: - Genres, decades

    func testGenresSplitTimeAndDecadesGroupYears() async throws {
        let found = try await cards([
            listen("a", genres: ["Rock", "Pop"], year: 1994, at: "2026-11-30T09:00", seconds: 600),
            listen("b", track: "t2", genres: ["Rock"], year: 1999, at: "2026-11-30T10:00", seconds: 600),
            listen("c", track: "t3", genres: ["Jazz"], year: 2011, at: "2026-11-30T11:00", seconds: 300),
            listen("d", track: "t4", at: "2026-11-30T12:00", seconds: 300),
        ])

        let genres = try XCTUnwrap(found[.genres])
        XCTAssertEqual(genres.number, "3")
        guard case let .shares(_, shares) = genres.chart else { return XCTFail("no shares") }
        XCTAssertEqual(shares.first?.label, "Rock")
        XCTAssertEqual(shares.first?.value ?? 0, 15, accuracy: 0.001) // 5 + 10 minutes
        let decades = try XCTUnwrap(found[.decades])
        guard case let .shares(_, decadeShares) = decades.chart else { return XCTFail("no shares") }
        XCTAssertEqual(decadeShares.map(\.label), ["1990s", "2010s"])
        // Shares are of the listening that has the attribute, and say so when that is not all of it.
        XCTAssertEqual(decades.headline, "Music from the 1990s made up 80% of your listening with a known year.")
        XCTAssertEqual(genres.headline, "Rock made up 60% of your listening with a known genre.")
    }

    // MARK: - Sources

    func testSourcesNeedTwoSourcesAndNoSourceFilter() async throws {
        let rows = [
            listen("a", source: plex, at: "2026-11-30T09:00", seconds: 300),
            listen("b", source: apple, track: "t2", at: "2026-11-30T10:00", seconds: 100),
        ]
        let two = try await cards(rows, labels: [plex: "Home Server", apple: "Apple Music"])
        let filtered = try await cards(rows, sources: [plex])
        let one = try await cards([rows[0]])

        // Plex sits beside Apple Music as one "Your library" share, however its libraries are named, and the
        // number is that share, not a count of sources.
        let mixed = try XCTUnwrap(two[.sources])
        XCTAssertEqual(mixed.headline, "Your library accounted for 75% of your listening time.")
        XCTAssertEqual([mixed.number, mixed.numberCaption, mixed.reelLine], ["75%", "from your library", "25% from Apple Music"])
        XCTAssertNil(filtered[.sources])
        XCTAssertNil(one[.sources])

        // Two Plex libraries and Apple Music: still two shares; without Apple Music, the libraries by name.
        let second = "plex:acct:srv:4"
        let threeRows = rows + [listen("c", source: second, track: "t3", at: "2026-11-30T11:00", seconds: 200)]
        let three = try await cards(threeRows, labels: [plex: "Music", second: "Jazz", apple: "Apple Music"])
        guard case let .shares(_, shares)? = three[.sources]?.chart else { return XCTFail("no shares") }
        XCTAssertEqual(shares.map(\.label), ["Your library", "Apple Music"])
        let plexOnly = try await cards([rows[0], threeRows[2]], labels: [plex: "Music", second: "Jazz"])
        XCTAssertEqual(plexOnly[.sources]?.headline, "Music accounted for 60% of your listening time.")
        XCTAssertEqual(plexOnly[.sources]?.reelLine, "40% from Jazz")
    }

    // MARK: - Songs and albums

    func testOnRepeatFindsTheMostPlaysInOneDayAndSkipsHiddenSongs() async throws {
        let rows = [
            listen("a1", track: "spread", at: "2026-11-25T09:00"), listen("a2", track: "spread", at: "2026-11-26T09:00"),
            listen("a3", track: "spread", at: "2026-11-27T09:00"), listen("a4", track: "spread", at: "2026-11-28T09:00"),
            listen("b1", track: "loop", at: "2026-11-29T09:00"), listen("b2", track: "loop", at: "2026-11-29T10:00"),
            listen("b3", track: "loop", at: "2026-11-29T11:00"),
            listen("c1", track: "twice", at: "2026-11-30T09:00"), listen("c2", track: "twice", at: "2026-11-30T10:00"),
        ]
        let found = try await cards(rows)
        let hidingLoop = try await cards(rows, hidden: ["Song loop"])
        let onlyOnce = try await cards([listen("x", at: "2026-11-30T09:00"), listen("y", at: "2026-11-29T09:00")])

        XCTAssertTrue(found[.onRepeat]?.headline.hasPrefix("You played Song loop 3 times on") ?? false, found[.onRepeat]?.headline ?? "")
        XCTAssertTrue(hidingLoop[.onRepeat]?.headline.hasPrefix("You played Song twice 2 times on") ?? false)
        XCTAssertNil(onlyOnce[.onRepeat])
    }

    func testTopAlbumAndMostSkipped() async throws {
        let rows = [
            listen("a", track: "t1", album: "Big Album", at: "2026-11-30T09:00", seconds: 900),
            listen("b", track: "t2", album: "Small Album", at: "2026-11-30T10:00", seconds: 60),
            listen("s1", track: "t3", album: "Small Album", at: "2026-11-30T11:00", seconds: 30, completed: false),
            listen("s2", track: "t3", album: "Small Album", at: "2026-11-30T11:10", seconds: 30, completed: false),
            listen("s3", track: "t4", album: "Small Album", at: "2026-11-30T11:20", seconds: 30, completed: false),
        ]
        let found = try await cards(rows)
        let hidden = try await cards(rows, hidden: ["Big Album", "Song t3"])

        XCTAssertEqual(found[.topAlbum]?.headline, "Big Album by Artist A was your top album.")
        XCTAssertEqual(found[.mostSkipped]?.headline, "Song t3 is the song you skipped most, 2 times.")
        XCTAssertNil(hidden[.topAlbum], "one album left is not a top album")
        XCTAssertEqual(hidden[.mostSkipped]?.number, "1")
    }

    func testOnRepeatCountsEveryCopyOfAMergedSongAndEveryPageOfPlays() async throws {
        var rows = [
            listen("p1", source: plex, track: "p1", title: "Merged", at: "2026-11-28T09:00"),
            listen("p2", source: plex, track: "p1", title: "Merged", at: "2026-11-28T10:00"),
            listen("a1", source: apple, track: "a1", title: "merged", at: "2026-11-28T11:00"),
            listen("a2", source: apple, track: "a1", title: "merged", at: "2026-11-28T12:00"),
            listen("o1", track: "o", title: "Other", at: "2026-11-29T09:00"),
            listen("o2", track: "o", title: "Other", at: "2026-11-29T10:00"),
            listen("o3", track: "o", title: "Other", at: "2026-11-29T11:00"),
        ]
        // More than one scan page of other listening before and after the day in question.
        for index in 0..<2_100 {
            rows.append(listen("f\(index)", track: "f\(index)", title: "Filler \(index)", at: "2026-11-27T08:00", seconds: 5, completed: false))
        }
        let found = try await cards(rows)

        XCTAssertTrue(found[.onRepeat]?.headline.lowercased().hasPrefix("you played merged 4 times on") ?? false, found[.onRepeat]?.headline ?? "")
        guard case let .series(points, _, _)? = found[.onRepeat]?.chart else { return XCTFail("no series") }
        // One bar per day of the week, empty days included, so the field is not a single spike.
        XCTAssertEqual(points.count, 7)
        XCTAssertEqual(points.map(\.value).reduce(0, +), 4)
    }

    // MARK: - Artist Orbit

    func testTheOrbitPutsTheTopArtistInTheMiddleAndSkipsHiddenOnes() async throws {
        let rows = [
            listen("a", track: "t1", artist: "Alpha", at: "2026-11-28T09:00", seconds: 900),
            listen("b", track: "t2", artist: "Beta", at: "2026-11-28T10:00", seconds: 600),
            listen("c", track: "t3", artist: "Gamma", at: "2026-11-28T11:00", seconds: 300),
            listen("d", track: "t4", artist: "Delta", at: "2026-11-28T12:00", seconds: 60),
        ]
        let found = try await cards(rows)
        let card = try XCTUnwrap(found[.artistOrbit])
        guard case let .orbit(shares) = card.chart else { return XCTFail("no orbit") }
        XCTAssertEqual(shares.map(\.label), ["Alpha", "Beta", "Gamma", "Delta"])
        XCTAssertEqual(shares[0].fraction, 900.0 / 1860, accuracy: 0.001)
        XCTAssertEqual(shares[0].entryID, "artist:alpha")
        XCTAssertTrue(card.headline.hasPrefix("Alpha is at the center"), card.headline)
        XCTAssertEqual(card.rows.count, 4)

        let withoutTop = try await cards(rows, hidden: ["Alpha"])
        guard case let .orbit(rest)? = withoutTop[.artistOrbit]?.chart else { return XCTFail("no orbit") }
        XCTAssertEqual(rest.map(\.label), ["Beta", "Gamma", "Delta"])
        let tooFew = try await cards(rows, hidden: ["Alpha", "Beta"])
        XCTAssertNil(tooFew[.artistOrbit])
    }

    // MARK: - Milestones

    func testMilestonesCountEarlierListeningAndFindTheCrossingDay() async throws {
        // 900 earlier minutes, then 60 + 120 minutes this week: 1,000 is passed on the second day.
        let found = try await cards([
            listen("old", at: "2026-10-01T09:00", seconds: 900 * 60),
            listen("a", track: "t2", at: "2026-11-25T09:00", seconds: 60 * 60),
            listen("b", track: "t3", at: "2026-11-26T09:00", seconds: 120 * 60),
            listen("c", track: "t4", at: "2026-11-27T09:00", seconds: 10 * 60),
        ])
        let card = try XCTUnwrap(found[.milestones])
        XCTAssertEqual(card.headline, "You passed 1,000 minutes of listening on Nov 26, 2026.")
        XCTAssertEqual(card.rows.first?.title, "1,000 minutes")
        XCTAssertEqual(card.rows.first(where: { $0.title == "Biggest listening day" })?.detail, "Nov 26, 2026, 120 min")
        XCTAssertEqual(card.rows.first(where: { $0.title == "Longest streak" })?.detail, "3 days, ending Nov 27, 2026")
        XCTAssertEqual(card.rows.first(where: { $0.title == "Variety" })?.detail, "1 artist and 3 songs")
        XCTAssertNil(card.rows.first { $0.title == "Your first listen" })
        guard case let .cumulative(points, marks) = card.chart else { return XCTFail("no cumulative chart") }
        XCTAssertEqual(points.map(\.value), [960, 1_080, 1_090])
        XCTAssertEqual(marks.map(\.date), [date("2026-11-26T00:00")])

        // No threshold passed: the biggest day is the headline. All Time adds the first listen.
        let quiet = try await cards([listen("a", at: "2026-11-25T09:00", seconds: 600)], range: .allTime)
        XCTAssertEqual(quiet[.milestones]?.headline, "Your biggest listening day was Nov 25, 2026, 10 minutes.")
        XCTAssertEqual(quiet[.milestones]?.rows.last?.title, "Your first listen")
    }

    // MARK: - Playlists & Stations

    func testPlaylistsGroupByIdNameThemAndTotalStationsTogether() async throws {
        let road = StatsPlaylist(id: "p1", title: "Road Trip", sourceCompositeKey: plex)
        let secret = StatsPlaylist(id: "p3", title: "Secret", sourceCompositeKey: plex, isHidden: true)
        let rows = [
            listen("a", track: "t1", at: "2026-11-28T09:00", seconds: 600, context: ("playlist", "p1")),
            listen("b", track: "t2", at: "2026-11-28T10:00", seconds: 1_200, context: ("playlist", "p1")),
            listen("c", track: "t3", at: "2026-11-28T11:00", seconds: 300, context: ("playlist", "gone")),
            listen("d", track: "t4", at: "2026-11-28T12:00", seconds: 120, context: ("playlist", "p3")),
            listen("e", track: "t5", at: "2026-11-28T13:00", seconds: 240, context: ("station", nil)),
            listen("f", track: "t6", at: "2026-11-28T14:00", seconds: 600, context: ("album", "al1")),
            listen("g", track: "t7", at: "2026-11-28T15:00", seconds: 600),
        ]
        let found = try await cards(rows, playlists: ["p1": road, "p3": secret])
        let card = try XCTUnwrap(found[.playlists])
        XCTAssertEqual(card.headline, "You spent 30 minutes in Road Trip.")
        XCTAssertEqual(card.rows.map(\.title), ["Road Trip", "Deleted Playlist", "Stations"])
        XCTAssertEqual(card.rows.map(\.detail), ["30 min · 2 plays", "5 min · 1 play", "4 min · 1 play"])
        XCTAssertEqual(card.rows.first?.playlist, road)
        XCTAssertNil(card.rows.last?.playlist)
        // 3,060 of 3,660 seconds came with a recorded origin.
        XCTAssertTrue(card.facts.contains { $0.contains("84%") }, "\(card.facts)")
        guard case let .shares(_, shares) = card.chart else { return XCTFail("no shares") }
        XCTAssertEqual(shares.map(\.label), ["Road Trip", "Deleted Playlist", "Stations"])

        // Plays without any recorded origin leave no card.
        let none = try await cards([listen("a", at: "2026-11-28T09:00")])
        XCTAssertNil(none[.playlists])
    }

    func testAnEmptyLogHasNoCards() async throws {
        let found = try await cards([])
        XCTAssertTrue(found.isEmpty)
    }

    // MARK: - Layout

    func testTheLayoutOrdersHidesAndKeepsNewKinds() throws {
        let layout = InsightsLayout(order: [.genres, .devices], hidden: [.devices, .genres])
        XCTAssertEqual(Array(layout.fullOrder.prefix(2)), [.genres, .devices])
        XCTAssertEqual(Set(layout.fullOrder), Set(InsightKind.allCases))
        // A user who saved the order before the newest kinds existed gets them after their own cards, shown.
        let before = InsightsLayout(order: InsightKind.allCases.filter { ![.artistOrbit, .milestones, .playlists].contains($0) }.reversed(), hidden: [])
        XCTAssertEqual(Array(before.fullOrder.suffix(3)), [.artistOrbit, .milestones, .playlists])
        XCTAssertTrue(before.hidden.isEmpty)

        // A saved layout that names an unknown kind still loads; kinds it lacks are added.
        let saved = Data(#"{"order":["streak","futureCard","discovery"],"hidden":["futureCard","sources"]}"#.utf8)
        let decoded = try JSONDecoder().decode(InsightsLayout.self, from: saved)
        XCTAssertEqual(decoded.order, [.streak, .discovery])
        XCTAssertEqual(decoded.hidden, [.sources])
        XCTAssertEqual(decoded.fullOrder.count, InsightKind.allCases.count)
        // The retired Streak card stays decodable but is never listed or arranged.
        XCTAssertFalse(decoded.fullOrder.contains(.streak))
        XCTAssertEqual(decoded.fullOrder.first, .discovery)
        let old = InsightsLayout(order: [.streak, .devices], hidden: [.streak])
        let streakCard = InsightCard(kind: .streak, headline: "", number: "", numberCaption: "", facts: [], chart: .orbit([]))
        XCTAssertTrue(old.arranged([streakCard]).isEmpty)
        let roundTrip = try JSONDecoder().decode(InsightsLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(roundTrip, layout)
    }
}
