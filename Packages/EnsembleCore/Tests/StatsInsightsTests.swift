import EnsemblePersistence
import XCTest
@testable import EnsembleCore

final class StatsInsightsTests: XCTestCase {
    private let plex = "plex:acct:srv:3"
    private let apple = "appleMusic:device:system:library"

    private func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = 2
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    private func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text + ":00Z")!
    }

    /// Monday 2026-11-30, noon UTC.
    private var now: Date { date("2026-11-30T12:00") }

    private func listen(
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
        origin: ListenOrigin = .ensemble
    ) -> ListenRecord {
        ListenRecord(
            id: id, sourceCompositeKey: source ?? plex, trackKey: track, title: title ?? "Song \(track)",
            artistName: artist, albumName: album, genreNames: genres, year: year, duration: 200,
            startedAt: date(at), secondsListened: origin == .ensemble ? seconds : 0,
            completed: completed, skipped: !completed, deviceName: device, devicePlatform: platform, origin: origin
        )
    }

    private func cards(
        _ rows: [ListenRecord],
        range: StatsRange = .week,
        offset: Int = 0,
        zone: String = "UTC",
        sources: Set<String>? = nil,
        now override: Date? = nil,
        hidden: Set<String> = [],
        labels: [String: String] = [:]
    ) async throws -> [InsightKind: InsightCard] {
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
        let stats = StatsService(reader: repository, calendar: calendar(zone))
        let at = override ?? now
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: range, offset: offset), sources: sources, now: at)
        let result = try await stats.insights(
            for: snapshot, sources: sources, sourceLabels: labels, now: at,
            hiddenIDs: { entries in Set(entries.filter { hidden.contains($0.title) }.map(\.id)) }
        )
        return Dictionary(uniqueKeysWithValues: result.map { ($0.kind, $0) })
    }

    // MARK: - Listening time

    func testTrendComparesTheRecentStretchWithTheEarlierOne() async throws {
        let more = try await cards([
            listen("a", at: "2026-11-25T09:00", seconds: 60),
            listen("b", track: "t2", at: "2026-11-29T09:00", seconds: 600),
            listen("c", track: "t3", at: "2026-11-30T09:00", seconds: 600),
        ])
        let less = try await cards([
            listen("a", at: "2026-11-24T09:00", seconds: 600),
            listen("b", track: "t2", at: "2026-11-25T09:00", seconds: 600),
            listen("c", track: "t3", at: "2026-11-30T09:00", seconds: 60),
        ])
        let same = try await cards([
            listen("a", at: "2026-11-25T09:00", seconds: 450),
            listen("b", track: "t2", at: "2026-11-29T09:00", seconds: 600),
        ])

        XCTAssertEqual(more[.listeningTime]?.headline, "On average, you listened more over the past 4 days.")
        XCTAssertEqual(less[.listeningTime]?.headline, "On average, you listened less over the past 4 days.")
        XCTAssertEqual(same[.listeningTime]?.headline, "You listened about the same throughout this period.")
        guard case let .trend(points, split, earlier, recent, _)? = more[.listeningTime]?.chart else { return XCTFail("no trend") }
        XCTAssertEqual(points.count, 7)
        XCTAssertEqual(split, 3)
        XCTAssertLessThan(earlier, recent)
        XCTAssertTrue(more[.listeningTime]?.facts.contains { $0.hasPrefix("Busiest day:") } ?? false)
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
        XCTAssertTrue(card.headline.contains("Wednesdays"), card.headline)
        guard case let .clock(minutes, firstWeekday) = card.chart else { return XCTFail("no clock") }
        XCTAssertEqual(firstWeekday, 2)
        XCTAssertEqual(minutes.count, 168)
        XCTAssertEqual(minutes[(4 - 1) * 24 + 17], 16, accuracy: 0.001) // Wednesday is weekday 4, hour 17
    }

    // MARK: - Streak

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

        XCTAssertEqual(found[.streak]?.number, "2")
        XCTAssertEqual(sameDayUTC[.streak]?.number, "1")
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

        XCTAssertEqual(running[.streak]?.headline, "You are on a 3 days listening streak.")
        XCTAssertEqual(broken[.streak]?.headline, "Your longest listening streak was 3 days.")
        XCTAssertEqual(earlierWeek[.streak]?.headline, "Your longest listening streak was 2 days.")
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
        XCTAssertTrue(card.headline.contains("75%"), card.headline)
        XCTAssertTrue(card.facts.contains { $0.hasPrefix("Device information covers") })
        XCTAssertNil(none[.devices])

        // Full coverage says nothing about coverage.
        let all = try await cards([listen("a", device: "Phone", platform: "iOS", at: "2026-11-30T09:00")])
        XCTAssertEqual(all[.devices]?.facts, [])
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
        XCTAssertEqual(decades.headline, "Music from the 1990s made up 80% of your listening time.")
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

        XCTAssertEqual(two[.sources]?.headline, "Home Server accounted for 75% of your listening time.")
        XCTAssertNil(filtered[.sources])
        XCTAssertNil(one[.sources])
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
        XCTAssertEqual(hidden[.topAlbum]?.headline, "Small Album by Artist A was your top album.")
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
        XCTAssertEqual(points.map(\.value), [4])
    }

    func testAnEmptyLogHasNoCards() async throws {
        let found = try await cards([])
        XCTAssertTrue(found.isEmpty)
    }

    // MARK: - Layout

    func testTheLayoutOrdersHidesAndKeepsNewKinds() throws {
        let layout = InsightsLayout(order: [.streak, .devices], hidden: [.devices, .genres])
        XCTAssertEqual(Array(layout.fullOrder.prefix(2)), [.streak, .devices])
        XCTAssertEqual(Set(layout.fullOrder), Set(InsightKind.allCases))

        // A saved layout that names an unknown kind still loads; kinds it lacks are added.
        let saved = Data(#"{"order":["streak","futureCard","discovery"],"hidden":["futureCard","sources"]}"#.utf8)
        let decoded = try JSONDecoder().decode(InsightsLayout.self, from: saved)
        XCTAssertEqual(decoded.order, [.streak, .discovery])
        XCTAssertEqual(decoded.hidden, [.sources])
        XCTAssertEqual(decoded.fullOrder.count, InsightKind.allCases.count)
        let roundTrip = try JSONDecoder().decode(InsightsLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(roundTrip, layout)
    }
}
