import EnsembleDomain
import EnsemblePersistence
import XCTest
@testable import EnsembleCore

final class StatsServiceTests: XCTestCase {
    private let plex = "plex:acct:srv:3"
    private let apple = "appleMusic:device:system:library"

    private func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = 2
        return calendar
    }

    /// UTC time from "2026-11-30T12:00".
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
        artist: String? = "Artist A",
        album: String? = "Album A",
        at: String,
        seconds: TimeInterval = 120,
        duration: TimeInterval = 200,
        completed: Bool = true,
        origin: ListenOrigin = .ensemble
    ) -> ListenRecord {
        ListenRecord(
            id: id,
            sourceCompositeKey: source ?? plex,
            trackKey: track,
            title: title ?? "Song \(track)",
            artistName: artist,
            albumName: album,
            duration: duration,
            startedAt: date(at),
            secondsListened: seconds,
            completed: completed,
            skipped: !completed,
            origin: origin
        )
    }

    private func service(
        _ listens: [ListenRecord],
        zone: String = "UTC"
    ) async throws -> StatsService {
        // On disk: an in-memory store cannot run the grouped fetches.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let repository = ListeningHistoryRepository(
            coreDataStack: .onDisk(at: directory.appendingPathComponent("Stats.sqlite"))
        )
        for listen in listens {
            if listen.origin == .ensemble {
                try await repository.record(listen)
            } else {
                _ = try await repository.importListens([listen])
            }
        }
        return StatsService(reader: repository, calendar: calendar(zone))
    }

    // MARK: - Periods

    func testPeriodsFollowTheCalendarAndStepBack() async throws {
        let stats = StatsService(reader: ListeningHistoryRepository(coreDataStack: .inMemory()), calendar: calendar())
        let cases: [(StatsRange, Int, String, String)] = [
            (.week, 0, "2026-11-24T00:00", "2026-12-01T00:00"),
            (.week, -1, "2026-11-17T00:00", "2026-11-24T00:00"),
            (.month, 0, "2026-11-01T00:00", "2026-12-01T00:00"),
            (.month, -1, "2026-10-01T00:00", "2026-11-01T00:00"),
            (.sixMonths, 0, "2026-06-01T00:00", "2026-12-01T00:00"),
            (.sixMonths, -1, "2025-12-01T00:00", "2026-06-01T00:00"),
            (.year, 0, "2026-01-01T00:00", "2027-01-01T00:00"),
            (.year, -1, "2025-01-01T00:00", "2026-01-01T00:00"),
            (.allTime, 0, "2024-01-01T00:00", "2027-01-01T00:00"),
        ]
        for (range, offset, start, end) in cases {
            let interval = stats.interval(
                for: StatsPeriod(range: range, offset: offset), now: now, earliest: date("2024-05-05T10:00")
            )
            XCTAssertEqual(interval, DateInterval(start: date(start), end: date(end)), "\(range) \(offset)")
        }
    }

    func testAWeekEndsWithTheLocalDayNotTheUTCDay() async throws {
        // 2026-12-01 03:00 UTC is still Monday 30 November in Los Angeles.
        let stats = StatsService(
            reader: ListeningHistoryRepository(coreDataStack: .inMemory()), calendar: calendar("America/Los_Angeles")
        )
        let interval = stats.interval(
            for: StatsPeriod(range: .week), now: date("2026-12-01T03:00"), earliest: nil
        )
        XCTAssertEqual(interval?.end, date("2026-12-01T08:00"))
    }

    func testChartBarsPerRange() {
        let stats = StatsService(reader: ListeningHistoryRepository(coreDataStack: .inMemory()), calendar: calendar())
        let cases: [(StatsRange, Int, Int)] = [(.week, 0, 7), (.month, 0, 30), (.sixMonths, 0, 27), (.year, 0, 12), (.allTime, 0, 3)]
        for (range, offset, count) in cases {
            let period = StatsPeriod(range: range, offset: offset)
            guard let interval = stats.interval(for: period, now: now, earliest: date("2024-05-05T10:00")) else {
                return XCTFail("no interval for \(range)")
            }
            let bars = stats.buckets(for: range, in: interval)
            XCTAssertEqual(bars.count, count, "\(range)")
            XCTAssertEqual(bars.first?.start, interval.start)
            XCTAssertEqual(bars.last?.end, interval.end)
        }
    }

    // MARK: - Minutes and plays

    func testMinutesCountEveryRowAndPlaysOnlyCompletedOnes() async throws {
        let stats = try await service([
            listen("heard", at: "2026-11-30T09:00", seconds: 120),
            listen("skipped", at: "2026-11-30T09:10", seconds: 30, completed: false),
            listen("imported", track: "t2", at: "2026-11-29T09:00", seconds: 0, duration: 200, origin: .plexHistory),
        ])
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)

        XCTAssertEqual(snapshot.totalSeconds, 350)
        XCTAssertEqual(snapshot.songCount, 2)
        XCTAssertEqual(snapshot.artistCount, 1)
        let songs = snapshot.topSongs(by: .minutes)
        XCTAssertEqual(songs.map(\.title), ["Song t2", "Song t1"])
        XCTAssertEqual(songs.map(\.seconds), [200, 150])
        XCTAssertEqual(songs.map(\.plays), [1, 1])
    }

    func testRankingByMinutesAndByPlaysDiffer() async throws {
        let stats = try await service([
            listen("long", track: "long", at: "2026-11-30T09:00", seconds: 600),
            listen("a1", track: "often", at: "2026-11-30T10:00", seconds: 100),
            listen("a2", track: "often", at: "2026-11-30T10:30", seconds: 100),
            listen("a3", track: "often", at: "2026-11-30T11:00", seconds: 100),
            listen("only-skipped", track: "skip", at: "2026-11-30T11:30", seconds: 50, completed: false),
        ])
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)

        XCTAssertEqual(snapshot.topSongs(by: .minutes).map(\.title), ["Song long", "Song often", "Song skip"])
        XCTAssertEqual(snapshot.topSongs(by: .plays).map(\.title), ["Song often", "Song long"])
        XCTAssertEqual(snapshot.topArtists(by: .plays).map(\.plays), [4])
        XCTAssertEqual(snapshot.topAlbums(by: .minutes).first?.subtitle, "Artist A")
    }

    func testRankingsAreCappedAtOneHundred() async throws {
        let rows = (0..<120).map { listen("l\($0)", track: "t\($0)", at: "2026-11-30T09:00", seconds: Double(60 + $0)) }
        let stats = try await service(rows)
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)

        XCTAssertEqual(snapshot.songCount, 120)
        let top = snapshot.topSongs(by: .minutes)
        XCTAssertEqual(top.count, 100)
        XCTAssertEqual(top.first?.title, "Song t119")
    }

    // MARK: - Sources and merging

    func testSourceFilterLimitsEverythingToOneSource() async throws {
        let stats = try await service([
            listen("p", source: plex, track: "p1", at: "2026-11-30T09:00", seconds: 120),
            listen("a", source: apple, track: "a1", at: "2026-11-30T09:10", seconds: 60),
        ])
        let all = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)
        let onlyApple = try await stats.snapshot(for: StatsPeriod(range: .week), sources: [apple], now: now)

        XCTAssertEqual(all.totalSeconds, 180)
        XCTAssertEqual(onlyApple.totalSeconds, 60)
        XCTAssertEqual(onlyApple.topSongs(by: .minutes).map(\.sourceCompositeKey), [apple])
    }

    func testTheSameSongOnTwoSourcesCountsOnce() async throws {
        let stats = try await service([
            listen("p", source: plex, track: "p1", title: "Same Song", artist: "The Artist", at: "2026-11-30T09:00", seconds: 120),
            listen("a", source: apple, track: "a1", title: "same  song", artist: "THE ARTIST", at: "2026-11-30T10:00", seconds: 200),
            listen("other", source: apple, track: "a2", title: "Different", artist: "The Artist", at: "2026-11-30T11:00", seconds: 10),
        ])
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)

        XCTAssertEqual(snapshot.songCount, 2)
        XCTAssertEqual(snapshot.artistCount, 1)
        let merged = try XCTUnwrap(snapshot.topSongs(by: .minutes).first)
        XCTAssertEqual(merged.seconds, 320)
        XCTAssertEqual(merged.plays, 2)
        // The copy heard longest is the one shown.
        XCTAssertEqual(merged.sourceCompositeKey, apple)
        XCTAssertEqual(merged.trackKey, "a1")
    }

    func testAnEmptyTitleGetsAFallbackLabel() async throws {
        let stats = try await service([
            listen("blank", track: "t9", title: "   ", artist: nil, album: nil, at: "2026-11-30T09:00", seconds: 90),
        ])
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)

        XCTAssertEqual(snapshot.topSongs(by: .minutes).first?.title, StatsService.unknownSongTitle)
        XCTAssertEqual(snapshot.topSongs(by: .minutes).first?.subtitle, StatsService.unknownArtistName)
        XCTAssertEqual(snapshot.topArtists(by: .minutes).first?.title, StatsService.unknownArtistName)
        XCTAssertTrue(snapshot.topAlbums(by: .minutes).isEmpty)
    }

    // MARK: - Buckets and boundaries

    func testListensLandInTheBarOfTheirLocalDay() async throws {
        // 07:30 UTC on 1 December is 23:30 on 30 November in Los Angeles.
        let rows = [
            listen("late", at: "2026-12-01T07:30", seconds: 60),
            listen("next", at: "2026-12-01T08:00", seconds: 60),
        ]
        let stats = try await service(rows, zone: "America/Los_Angeles")
        let snapshot = try await stats.snapshot(
            for: StatsPeriod(range: .week), now: date("2026-12-01T20:00")
        )

        // `now` is 1 December 12:00 local, so the week is 25 November to 1 December.
        let bars = snapshot.buckets
        XCTAssertEqual(bars.count, 7)
        XCTAssertEqual(bars[5].seconds, 60) // Mon 30 Nov, local
        XCTAssertEqual(bars[6].seconds, 60) // Tue 1 Dec, local
        XCTAssertEqual(snapshot.totalSeconds, 120)
    }

    func testTheLastAndFirstSecondsOfAPeriodBelongToDifferentPeriods() async throws {
        let stats = try await service([
            listen("dec31", at: "2025-12-31T23:59", seconds: 60),
            listen("jan1", track: "t2", at: "2026-01-01T00:00", seconds: 120),
        ])
        let thisYear = try await stats.snapshot(for: StatsPeriod(range: .year), now: now)
        let lastYear = try await stats.snapshot(for: StatsPeriod(range: .year, offset: -1), now: now)

        XCTAssertEqual(thisYear.totalSeconds, 120)
        XCTAssertEqual(thisYear.buckets.count, 12)
        XCTAssertEqual(thisYear.buckets.first?.seconds, 120)
        XCTAssertEqual(lastYear.totalSeconds, 60)
        XCTAssertEqual(lastYear.buckets.last?.seconds, 60)
    }

    func testAWeekAndMonthBoundary() async throws {
        let stats = try await service([
            listen("oct31", at: "2026-10-31T23:59", seconds: 60),
            listen("nov1", track: "t2", at: "2026-11-01T00:00", seconds: 120),
        ])
        let november = try await stats.snapshot(for: StatsPeriod(range: .month), now: now)
        let october = try await stats.snapshot(for: StatsPeriod(range: .month, offset: -1), now: now)

        XCTAssertEqual(november.totalSeconds, 120)
        XCTAssertEqual(november.buckets.first?.seconds, 120)
        XCTAssertEqual(october.totalSeconds, 60)
        XCTAssertEqual(october.buckets.last?.seconds, 60)
    }

    // MARK: - Comparison and empty log

    func testThePreviousPeriodExistsOnlyAfterListeningBegan() async throws {
        let stats = try await service([
            listen("old", at: "2026-11-20T09:00", seconds: 300),
            listen("new", track: "t2", at: "2026-11-30T09:00", seconds: 600),
        ])
        let thisWeek = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)
        let previousWeek = try await stats.snapshot(for: StatsPeriod(range: .week, offset: -1), now: now)
        let allTime = try await stats.snapshot(for: StatsPeriod(range: .allTime), now: now)

        XCTAssertEqual(thisWeek.previousInterval, previousWeek.interval)
        XCTAssertEqual(thisWeek.totalSeconds, 600)
        // Nothing was listened to before the week of 17 November.
        XCTAssertNil(previousWeek.previousInterval)
        XCTAssertNil(allTime.previousInterval)
        XCTAssertEqual(allTime.totalSeconds, 900)
    }

    /// A period still going is set against the same stretch of the one before, and only where listening history
    /// covers all of that stretch.
    func testThePreviousPeriodIsComparedOverTheSameStretch() async throws {
        let stats = try await service([
            listen("start", at: "2025-03-01T09:00", seconds: 600),
            listen("sep", track: "t2", at: "2026-09-10T09:00", seconds: 60),
            listen("oct5", track: "t3", at: "2026-10-05T09:00", seconds: 300),
            listen("oct31", track: "t4", at: "2026-10-31T09:00", seconds: 600),
            listen("nov18", track: "t5", at: "2026-11-18T09:00", seconds: 200),
            listen("nov23", track: "t6", at: "2026-11-23T15:00", seconds: 100),
        ])
        let early = date("2026-11-03T12:00")
        let cases: [(StatsRange, Int, Date, StatsPeriodComparison?)] = [
            // 24–30 Nov to noon against 17–23 Nov to noon: the 23rd's afternoon listen is past that point.
            (.week, 0, now, StatsPeriodComparison(previousSeconds: 200, days: 7, isPartial: true)),
            // 1–30 Nov to noon against 1–30 Oct to noon: 31 October is not counted.
            (.month, 0, now, StatsPeriodComparison(previousSeconds: 300, days: 30, isPartial: true)),
            (.month, 0, early, StatsPeriodComparison(previousSeconds: 0, days: 3, isPartial: true)),
            // October is over, so all of September.
            (.month, -1, now, StatsPeriodComparison(previousSeconds: 60, days: 31, isPartial: false)),
            // History begins in March 2025, partway through the year before.
            (.year, 0, now, nil),
            (.allTime, 0, now, nil),
        ]
        for (range, offset, at, expected) in cases {
            let snapshot = try await stats.snapshot(for: StatsPeriod(range: range, offset: offset), now: at)
            XCTAssertEqual(snapshot.comparison, expected, "\(range) \(offset) at \(at)")
        }
    }

    func testAComparisonIsVoicedOnlyOverAWeekOrMoreAndAtLeastTenPercent() {
        let cases: [(current: Double, previous: Double, days: Int, expected: Double?)] = [
            (110, 100, 7, 0.10),
            (89, 100, 30, -0.11),
            (109, 100, 30, nil), // rounds to 9%
            (91, 100, 30, nil),
            (200, 100, 6, nil), // under a week
            (50, 0, 30, nil), // nothing before
        ]
        for test in cases {
            let change = StatsService.notableChange(current: test.current, previous: test.previous, days: test.days)
            XCTAssertEqual(change.map { ($0 * 100).rounded() }, test.expected.map { ($0 * 100).rounded() }, "\(test)")
        }
    }

    func testAnEmptyLogGivesAnEmptySnapshot() async throws {
        let stats = try await service([])
        for range in StatsRange.allCases {
            let snapshot = try await stats.snapshot(for: StatsPeriod(range: range), now: now)
            XCTAssertTrue(snapshot.isEmpty, "\(range)")
            XCTAssertTrue(snapshot.topSongs(by: .minutes).isEmpty)
        }
        let hasListens = try await stats.hasListens()
        XCTAssertFalse(hasListens)
    }

    // MARK: - Hidden media

    func testHiddenSongsAlbumsAndArtistsAreMarkedButStillCounted() async throws {
        let stats = try await service([
            listen("a", track: "t1", artist: "Hidden Artist", album: "Album 1", at: "2026-11-30T09:00", seconds: 60),
            listen("b", track: "t2", artist: "Artist B", album: "Hidden Album", at: "2026-11-30T09:10", seconds: 60),
            listen("c", track: "t3", artist: "Artist C", album: "Album 3", at: "2026-11-30T09:20", seconds: 60),
            listen("d", track: "t4", artist: "Artist D", album: "Album 4", at: "2026-11-30T09:30", seconds: 60),
        ])
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)
        let songs = snapshot.topSongs(by: .minutes)
        let artists = snapshot.topArtists(by: .minutes)
        let albums = snapshot.topAlbums(by: .minutes)

        var items = StatsLibraryItems()
        for song in songs {
            items.tracks[song.id] = Track(
                id: song.trackKey, key: song.trackKey, title: song.title,
                albumRatingKey: "al-\(song.trackKey)", artistRatingKey: "ar-\(song.trackKey)", sourceCompositeKey: plex
            )
        }
        for artist in artists {
            items.artists[artist.id] = Artist(id: "ar-\(artist.trackKey)", key: "k", name: artist.title, sourceCompositeKey: plex)
        }
        for album in albums {
            items.albums[album.id] = Album(
                id: "al-\(album.trackKey)", key: "k", title: album.title,
                artistRatingKey: "ar-\(album.trackKey)", sourceCompositeKey: plex
            )
        }
        let hiddenSnapshot = HiddenMediaSnapshot(identities: [
            .init(kind: .track, itemID: "t3", sourceCompositeKey: plex),
            .init(kind: .album, itemID: "al-t2", sourceCompositeKey: plex),
            .init(kind: .artist, itemID: "ar-t1", sourceCompositeKey: plex),
        ])
        items.markHidden(songs + artists + albums, in: hiddenSnapshot)

        // A hidden artist hides their track, and a hidden album hides its track; their time still counts.
        XCTAssertEqual(items.visible(songs).map(\.trackKey), ["t4"])
        XCTAssertEqual(items.visible(artists).map(\.title), ["Artist B", "Artist C", "Artist D"])
        XCTAssertEqual(items.visible(albums).map(\.title), ["Album 3", "Album 4"])
        XCTAssertEqual(snapshot.totalSeconds, 240)
        XCTAssertEqual(snapshot.songCount, 4)
    }

    // MARK: - Songs, sources, daylight saving

    func testSongsWithTheSameTitleOnDifferentAlbumsStaySeparateButCopiesOfOneAlbumTrackMerge() async throws {
        let stats = try await service([
            listen("a", source: plex, track: "p1", title: "Intro", artist: "Band", album: "First", at: "2026-11-30T09:00", seconds: 60),
            listen("b", source: plex, track: "p2", title: "Intro", artist: "Band", album: "Second", at: "2026-11-30T09:10", seconds: 60),
            listen("c", source: apple, track: "a1", title: "intro", artist: "BAND", album: "first", at: "2026-11-30T09:20", seconds: 60),
        ])
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)

        XCTAssertEqual(snapshot.songCount, 2)
        XCTAssertEqual(snapshot.topSongs(by: .minutes).map(\.seconds), [120, 60])
    }

    func testAllSourcesMeansOnlyTheConnectedOnes() async throws {
        let stats = try await service([
            listen("p", source: plex, track: "p1", at: "2026-11-30T09:00", seconds: 120),
            listen("gone", source: "plex:old:server:1", track: "g1", at: "2026-11-30T09:10", seconds: 600),
        ])
        let connected: Set<String> = [plex]
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), sources: connected, now: now)
        let everything = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)
        let none = try await stats.snapshot(for: StatsPeriod(range: .week), sources: [], now: now)
        let hasConnected = try await stats.hasListens(sources: connected)
        let hasNone = try await stats.hasListens(sources: [])

        XCTAssertEqual(snapshot.totalSeconds, 120)
        XCTAssertEqual(everything.totalSeconds, 720)
        XCTAssertTrue(none.isEmpty)
        XCTAssertTrue(hasConnected)
        XCTAssertFalse(hasNone)
    }

    func testTheChangeGenerationMovesWhenAListenIsStored() async throws {
        let stats = try await service([])
        let before = stats.changeGeneration
        _ = try await service([listen("a", at: "2026-11-30T09:00")])
        XCTAssertGreaterThan(stats.changeGeneration, before)
    }

    func testAWeekAcrossASkippedMidnightStillHasSevenDays() async throws {
        // Santiago's clocks jumped from midnight to 01:00 on 6 September 2026.
        let stats = try await service([
            listen("a", at: "2026-09-05T16:00"), listen("b", track: "t2", at: "2026-09-06T15:00"),
            listen("c", track: "t3", at: "2026-09-07T15:00"),
        ], zone: "America/Santiago")
        let at = date("2026-09-07T18:00")
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: at)
        let earlier = try await stats.snapshot(for: StatsPeriod(range: .week, offset: -1), now: at)

        XCTAssertEqual(snapshot.buckets.count, 7)
        XCTAssertEqual(snapshot.buckets.map(\.seconds).filter { $0 > 0 }.count, 3)
        XCTAssertEqual(earlier.buckets.count, 7)
        XCTAssertEqual(snapshot.totalSeconds, 360)
    }

    /// The Feed's Your Stats cards: week, month, year, with the year first through December, in the Stats calendar's
    /// own time zone at the month's edges.
    func testFeedOrderPutsYearFirstInDecember() {
        let regular: [StatsRange] = [.week, .month, .year]
        let december: [StatsRange] = [.year, .week, .month]
        let cases: [(String, String, [StatsRange])] = [
            ("2026-01-15T12:00:00Z", "UTC", regular),
            ("2026-06-30T12:00:00Z", "UTC", regular),
            ("2026-11-30T23:59:59Z", "UTC", regular),
            ("2026-12-01T00:00:00Z", "UTC", december),
            ("2026-12-31T23:59:59Z", "UTC", december),
            ("2027-01-01T00:00:00Z", "UTC", regular),
            // 08:00 UTC on Dec 1 is still Nov 30 in Los Angeles; 06:00 UTC on Jan 1 is still Dec 31 there.
            ("2026-12-01T07:00:00Z", "America/Los_Angeles", regular),
            ("2027-01-01T06:00:00Z", "America/Los_Angeles", december),
        ]
        for (text, zone, expected) in cases {
            let instant = ISO8601DateFormatter().date(from: text)!
            XCTAssertEqual(StatsRange.feedOrder(on: instant, calendar: calendar(zone)), expected, "\(text) in \(zone)")
        }
    }

    // MARK: - Reel parts

    func testAYearSplitsIntoMonthsWhoseLeadersAgreeWithThatMonthsRanking() async throws {
        var listens: [ListenRecord] = []
        // January: Artist A leads; Artist B a little behind.
        for day in 1...6 { listens.append(listen("jan-a\(day)", track: "a\(day % 2)", artist: "Artist A", at: "2026-01-0\(day)T20:00", seconds: 400)) }
        for day in 1...4 { listens.append(listen("jan-b\(day)", track: "b1", artist: "Artist B", album: "Album B", at: "2026-01-1\(day)T20:00", seconds: 400)) }
        // February: Artist B leads.
        for day in 1...8 { listens.append(listen("feb-b\(day)", track: "b1", artist: "Artist B", album: "Album B", at: "2026-02-0\(day)T20:00", seconds: 300)) }
        // March: one long play is not enough to name anyone.
        listens.append(listen("mar", track: "c1", artist: "Artist C", album: "Album C", at: "2026-03-03T20:00", seconds: 3_000))
        let stats = try await service(listens)
        let year = try await stats.snapshot(for: StatsPeriod(range: .year), now: now)
        let partsLoaded = try await stats.periodParts(for: year, now: now)
        let parts = try XCTUnwrap(partsLoaded)

        XCTAssertEqual(parts.unit, .month)
        XCTAssertEqual(parts.parts.count, 11, "January to November; December is still to come")
        XCTAssertEqual(parts.parts[0].artists.first?.title, "Artist A")
        XCTAssertEqual(parts.parts[1].artists.first?.title, "Artist B")
        XCTAssertEqual(parts.parts[2].seconds, 3_000)
        XCTAssertEqual(parts.parts[2].artists, [], "below the minimum, a month names no one")
        XCTAssertEqual(parts.parts[2].songs, [])
        XCTAssertEqual(parts.ranked(limit: 5).map(\.seconds), [4_000, 3_000, 2_400])

        let january = try await stats.snapshot(for: StatsPeriod(range: .month, offset: -10), now: now)
        XCTAssertEqual(parts.parts[0].artists.first?.id, january.topArtists(by: .minutes).first?.id)
        XCTAssertEqual(parts.parts[0].songs.first?.id, january.topSongs(by: .minutes).first?.id)
        XCTAssertEqual(parts.parts[0].albums.first?.id, january.topAlbums(by: .minutes).first?.id)
    }

    func testAMonthSplitsIntoClippedWeeksAndAWeekIntoDaysWithoutLeaders() async throws {
        let stats = try await service((0..<5).map { listen("l\($0)", at: "2026-11-2\($0 + 5)T20:00", seconds: 400) })
        let month = try await stats.snapshot(for: StatsPeriod(range: .month), now: now)
        let weeksLoaded = try await stats.periodParts(for: month, now: now)
        let weeks = try XCTUnwrap(weeksLoaded)
        XCTAssertEqual(weeks.unit, .week)
        // November 2026 starts on a Sunday; weeks start on Monday.
        XCTAssertEqual(weeks.parts.map { Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: $0.interval.start).day }, [1, 2, 9, 16, 23, 30])
        XCTAssertEqual(weeks.parts[4].seconds, 2_000)
        XCTAssertEqual(weeks.parts[4].artists.first?.title, "Artist A")

        let week = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)
        let daysLoaded = try await stats.periodParts(for: week, now: now)
        let days = try XCTUnwrap(daysLoaded)
        XCTAssertEqual(days.unit, .day)
        XCTAssertEqual(days.parts.count, 7)
        XCTAssertEqual(days.parts.map(\.seconds).reduce(0, +), 2_000)
        XCTAssertTrue(days.parts.allSatisfy { $0.artists.isEmpty && $0.songs.isEmpty })

        let allTime = try await stats.snapshot(for: StatsPeriod(range: .allTime), now: now)
        let none = try await stats.periodParts(for: allTime, now: now)
        XCTAssertNil(none)
    }
}
