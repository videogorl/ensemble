import EnsembleCloud
import EnsemblePersistence
import XCTest
@testable import EnsembleCore

final class ListeningRecorderTests: XCTestCase {
    private struct Scenario {
        let name: String
        let duration: TimeInterval
        /// (position, seconds of clock since the previous tick)
        let ticks: [(Double, Double)]
        let expected: (completed: Bool, skipped: Bool, seconds: TimeInterval)?
    }

    /// One tick per second over `range`, the first tick `gap` seconds after the previous one.
    private func run(_ range: ClosedRange<Int>, gap: Double = 1) -> [(Double, Double)] {
        range.enumerated().map { (Double($1), $0 == 0 ? gap : 1) }
    }

    func testRecorderRules() async throws {
        let scenarios = [
            Scenario(name: "plays to the end", duration: 100, ticks: run(0...97), expected: (true, false, 97)),
            Scenario(name: "reaches ninety percent", duration: 100, ticks: run(0...90), expected: (true, false, 90)),
            Scenario(name: "moves on before ninety percent", duration: 100, ticks: run(0...30), expected: (false, true, 30)),
            Scenario(name: "moves on after two seconds", duration: 100, ticks: run(0...2), expected: (false, true, 2)),
            Scenario(name: "under two seconds writes nothing", duration: 100, ticks: run(0...1), expected: nil),
            Scenario(name: "a long seek is not listening", duration: 100, ticks: run(0...10) + run(80...85), expected: (false, true, 15)),
            Scenario(name: "a short forward seek adds nothing", duration: 100, ticks: run(0...5) + run(8...10), expected: (false, true, 8)),
            Scenario(name: "rewinding after ninety percent is one listen", duration: 100, ticks: run(0...95) + run(50...55), expected: (true, false, 100)),
        ]

        for scenario in scenarios {
            let store = StubListeningStore()
            let clock = Clock()
            let recorder = makeRecorder(store: store, clock: clock, context: .init(kind: "playlist", id: "p1"))
            let track = makeTrack(id: "t1")

            for (position, elapsed) in scenario.ticks {
                clock.advance(elapsed)
                recorder.observe(track: track, time: position, duration: scenario.duration)
            }
            recorder.finish()

            guard let expected = scenario.expected else {
                try await Task.sleep(nanoseconds: 50_000_000)
                XCTAssertEqual(store.calls.count, 0, scenario.name)
                continue
            }
            let record = try await store.waitForLastRecord(scenario.name)
            XCTAssertEqual(Set(store.calls.map(\.id)).count, 1, "\(scenario.name): one row")
            XCTAssertEqual(record.completed, expected.completed, scenario.name)
            XCTAssertEqual(record.skipped, expected.skipped, scenario.name)
            XCTAssertEqual(record.secondsListened, expected.seconds, accuracy: 0.001, scenario.name)
            XCTAssertEqual(record.trackKey, "t1")
            XCTAssertEqual(record.sourceCompositeKey, "plex:a:s:l")
            XCTAssertEqual(record.contextKind, "playlist")
            XCTAssertEqual(record.contextID, "p1")
            XCTAssertEqual(record.deviceName, "Test Device")
            XCTAssertEqual(record.devicePlatform, "iOS")
            XCTAssertEqual(record.origin, .ensemble)
        }
    }

    func testEveryPlayIsCreditedToTheAlbumArtist() async throws {
        let store = StubListeningStore()
        let clock = Clock()
        let recorder = makeRecorder(store: store, clock: clock)
        var track = makeTrack(id: "1")
        track = Track(
            id: "1", key: track.key, title: track.title, artistName: "Guest Artist", albumArtistName: "Various Artists",
            duration: 100, sourceCompositeKey: track.sourceCompositeKey
        )
        for second in 0...95 {
            recorder.observe(track: track, time: Double(second), duration: 100)
            clock.advance(1)
        }
        recorder.finish()
        try await store.waitForRows(1)
        XCTAssertEqual(store.rows.first?.artistName, "Various Artists")
    }

    func testClearDropsTheListenInProgressAndTheNextOneCountsFromTheClear() async throws {
        let store = StubListeningStore()
        let clock = Clock()
        let defaults = makeDefaults()
        let recorder = makeRecorder(store: store, clock: clock, defaults: defaults)
        let track = makeTrack(id: "t1")
        for position in 0...10 {
            clock.advance(1)
            recorder.observe(track: track, time: Double(position), duration: 100)
        }

        let clearedAt = clock.date
        try await recorder.clearHistory()
        recorder.finish()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.calls.count, 0, "the 10 seconds heard before the Clear are not saved")
        XCTAssertEqual(SettingsManager.listeningHistoryClearedAt(in: defaults), clearedAt)

        for position in 11...15 {
            clock.advance(1)
            recorder.observe(track: track, time: Double(position), duration: 100)
        }
        recorder.finish()
        let record = try await store.waitForLastRecord("after the Clear")
        XCTAssertEqual(record.secondsListened, 4, accuracy: 0.001)
        XCTAssertGreaterThan(record.startedAt, clearedAt)
    }

    func testRepeatOneOfAShortTrackWritesOneRowPerLoop() async throws {
        let store = StubListeningStore()
        let clock = Clock()
        let recorder = makeRecorder(store: store, clock: clock)
        let track = makeTrack(id: "short")
        let loop: [Double] = [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5, 3.9]

        for _ in 0..<2 {
            for position in loop {
                clock.advance(0.5)
                recorder.observe(track: track, time: position, duration: 4)
            }
        }
        recorder.finish()

        _ = try await store.waitForLastRecord("loops")
        try await store.waitForRows(2)
        XCTAssertEqual(store.rows.count, 2)
        XCTAssertTrue(store.rows.allSatisfy(\.completed))
    }

    func testRowIsSavedAtNinetyPercentAndUpdatedByIDAfterwards() async throws {
        let store = StubListeningStore()
        let clock = Clock()
        let recorder = makeRecorder(store: store, clock: clock)
        let track = makeTrack(id: "t1")

        for second in 0...91 {
            clock.advance(1)
            recorder.observe(track: track, time: Double(second), duration: 100)
        }
        // Nothing more happens: the app quits here. The completed row is already stored.
        _ = try await store.waitForLastRecord("saved at ninety percent")
        XCTAssertEqual(store.calls.count, 1)
        XCTAssertTrue(store.calls[0].completed)

        for second in 92...97 {
            clock.advance(1)
            recorder.observe(track: track, time: Double(second), duration: 100)
        }
        recorder.finish()
        try await store.waitForCalls(2)
        XCTAssertEqual(store.calls[1].id, store.calls[0].id)
        XCTAssertEqual(store.calls[1].secondsListened, 97, accuracy: 0.001)
    }

    func testAPausedPlayIsStoredAndResumingUpdatesTheSameRow() async throws {
        let store = StubListeningStore()
        let clock = Clock()
        let recorder = makeRecorder(store: store, clock: clock)
        let controller = PlaybackReportingController(
            defaults: makeDefaults(), reportTimelineThrowing: { _, _, _ in }, fallbackScrobbler: { _ in }
        )
        controller.setListeningRecorder(recorder)
        let track = makeTrack(id: "t1")
        func play(_ range: ClosedRange<Int>) {
            for second in range {
                clock.advance(1)
                controller.observePlayingProgress(
                    track: track, time: Double(second), duration: 200, isNetworkConnected: false)
            }
        }

        play(0...1)
        controller.reportState(track: track, state: "paused", time: 1)
        play(2...47)
        controller.reportState(track: track, state: "paused", time: 47)
        try await store.waitForCalls(1)
        controller.reportState(track: track, state: "paused", time: 47)
        recorder.saveProgress()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.calls.map(\.secondsListened), [47], "one write, and none for a play under two seconds")
        XCTAssertEqual(store.calls.first?.completed, false)

        clock.advance(600)
        play(48...60)
        controller.resetForTrack()
        try await store.waitForCalls(2)
        XCTAssertEqual(store.rows.map(\.secondsListened), [60])
    }

    func testAPlayStillRunningIsStoredAndQueuedForUploadBeforeQuitReturns() throws {
        let store = StubListeningStore()
        let clock = Clock()
        let cloud = QueuedDays()
        let defaults = makeDefaults()
        let recorder = ListeningRecorder(
            repository: store,
            device: .init(name: "Test Device", platform: "iOS"),
            sync: ListeningSyncService(store: cloud, repository: store, defaults: defaults, deviceID: "dev-1"),
            defaults: defaults,
            now: { clock.date }
        )
        for second in 0...20 {
            clock.advance(1)
            recorder.observe(track: makeTrack(id: "a"), time: Double(second), duration: 200)
        }
        let quit = try XCTUnwrap(ListeningRecorder.quitNotification)
        NotificationCenter.default.post(name: quit, object: nil)
        XCTAssertEqual(store.calls.map(\.secondsListened), [20])
        XCTAssertEqual(cloud.days, ["1970-01-12"])
    }

    func testAPlayResumedAfterARelaunchIsOneRowUnlessItStartsOver() async throws {
        typealias Resumed = (name: String, track: String, ticks: [(Double, Double)], rows: [TimeInterval])
        let cases: [(heard: Int, resumed: [Resumed])] = [
            (
                60,
                [
                    ("where it stopped", "a", run(60...80), [80]),
                    ("further on, played in the background", "a", run(90...110), [80]),
                    ("after seeking back while paused", "a", run(30...50), [80]),
                    ("through to the end", "a", run(60...100), [100]),
                    ("from the beginning", "a", run(0...20), [60, 20]),
                    ("another song", "b", run(60...80), [60, 20]),
                ]
            ),
            (95, [("past ninety percent", "a", run(95...98), [98])]),
            (
                3,
                [
                    ("stopped near the start", "a", run(3...20), [20]),
                    ("near the start, over again", "a", run(0...20), [3, 20]),
                ]
            ),
        ]
        for (heard, resumptions) in cases {
            for resumed in resumptions {
                let store = StubListeningStore()
                let clock = Clock()
                let defaults = makeDefaults()
                let beforeQuit = makeRecorder(
                    store: store, clock: clock, defaults: defaults, context: .init(kind: "album", id: "al"))
                for (position, elapsed) in run(0...heard) {
                    clock.advance(elapsed)
                    beforeQuit.observe(track: makeTrack(id: "a"), time: position, duration: 100)
                }
                beforeQuit.saveProgress()
                try await store.waitForRows(1)
                clock.advance(3_600)

                let relaunched = makeRecorder(store: store, clock: clock, defaults: defaults)
                for (position, elapsed) in resumed.ticks {
                    clock.advance(elapsed)
                    relaunched.observe(track: makeTrack(id: resumed.track), time: position, duration: 100)
                }
                relaunched.finish()
                try await store.waitForSettledRows(resumed.rows.count)
                XCTAssertEqual(store.rows.map(\.secondsListened), resumed.rows, resumed.name)
                XCTAssertEqual(store.rows.first?.contextID, "al", resumed.name)
            }
        }
    }

    func testAPlayResumedADayLaterMatchesItsPlexPlayAndScrobblesOnce() async throws {
        for stoppedAt in [60, 95] {
            let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
            let clock = Clock()
            let defaults = makeDefaults()
            let cloud = QueuedDays()
            let track = makeTrack(id: "a")
            let plexPlays = PlexPlays()
            func launchAndPlay(_ range: ClosedRange<Int>) async throws {
                let recorder = ListeningRecorder(
                    repository: repository,
                    device: .init(name: "Test Device", platform: "iOS"),
                    sync: ListeningSyncService(
                        store: cloud, repository: repository, defaults: defaults, deviceID: "dev-1"),
                    defaults: defaults,
                    now: { clock.date }
                )
                let controller = PlaybackReportingController(
                    defaults: defaults, reportTimelineThrowing: { _, _, _ in },
                    fallbackScrobbler: { _ in plexPlays.add(clock.date) }
                )
                controller.setListeningRecorder(recorder)
                for (position, elapsed) in run(range) {
                    clock.advance(elapsed)
                    controller.observePlayingProgress(
                        track: track, time: position, duration: 100, isNetworkConnected: false)
                }
                controller.reportState(track: track, state: "paused", time: Double(range.upperBound))
                try await Task.sleep(nanoseconds: 100_000_000)
            }

            try await launchAndPlay(0...stoppedAt)
            clock.advance(86_400)
            try await launchAndPlay(stoppedAt...99)

            XCTAssertEqual(plexPlays.dates.count, 1, "stopped at \(stoppedAt)")
            let imported = plexPlays.dates.map {
                ListenRecord(
                    id: "plex:1", sourceCompositeKey: "plex:a:s:l", trackKey: "a", title: "Song a", duration: 100,
                    startedAt: $0, completed: true, origin: .plexHistory
                )
            }
            _ = try await repository.importListens(imported)
            let rows = try await repository.fetchListens(limit: 10)
            XCTAssertEqual(rows.map(\.secondsListened), [99], "stopped at \(stoppedAt)")
            XCTAssertEqual(Set(cloud.days), stoppedAt == 60 ? ["1970-01-12", "1970-01-13"] : ["1970-01-12"])
        }
    }

    func testAPlayRestoredFromAnotherDeviceIsNotResumed() async throws {
        let store = StubListeningStore()
        let clock = Clock()
        let defaults = makeDefaults()
        for deviceID in ["old-phone", "new-phone"] {
            let recorder = ListeningRecorder(
                repository: store,
                device: .init(name: "Test Device", platform: "iOS"),
                sync: ListeningSyncService(
                    store: QueuedDays(), repository: store, defaults: defaults, deviceID: deviceID),
                defaults: defaults,
                now: { clock.date }
            )
            for (position, elapsed) in run(30...50) {
                clock.advance(elapsed)
                recorder.observe(track: makeTrack(id: "a"), time: position, duration: 100)
            }
            recorder.saveProgress()
        }
        try await store.waitForSettledRows(2)
        XCTAssertEqual(store.rows.map { $0.id.prefix(9) }, ["old-phone", "new-phone"])
    }

    func testAClearThatArrivesAfterResumingStillRemovesWhatWasHeardBeforeIt() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        let clock = Clock()
        let defaults = makeDefaults()
        func launch() -> ListeningRecorder {
            ListeningRecorder(
                repository: repository, device: .init(name: "Test Device", platform: "iOS"), defaults: defaults,
                now: { clock.date })
        }
        func play(_ range: ClosedRange<Int>, on recorder: ListeningRecorder) {
            for (position, elapsed) in run(range) {
                clock.advance(elapsed)
                recorder.observe(track: makeTrack(id: "a"), time: position, duration: 100)
            }
        }
        let beforeQuit = launch()
        play(0...30, on: beforeQuit)
        beforeQuit.saveProgress()
        clock.advance(1_800)
        let clearedElsewhereAt = clock.date
        clock.advance(1_800)
        let relaunched = launch()
        play(30...40, on: relaunched)
        try await Task.sleep(nanoseconds: 50_000_000)
        try await repository.deleteListens(
            startedThrough: SettingsManager.setListeningHistoryClearedAt(clearedElsewhereAt, in: defaults))
        play(41...50, on: relaunched)
        relaunched.finish()
        try await Task.sleep(nanoseconds: 100_000_000)
        let count = try await repository.count()
        XCTAssertEqual(count, 0)
    }

    func testAPlayBeforeAClearIsNotResumedAfterARelaunch() async throws {
        let store = StubListeningStore()
        let clock = Clock()
        let defaults = makeDefaults()
        let track = makeTrack(id: "a")
        let beforeQuit = makeRecorder(store: store, clock: clock, defaults: defaults)
        for second in 0...30 {
            clock.advance(1)
            beforeQuit.observe(track: track, time: Double(second), duration: 100)
        }
        beforeQuit.saveProgress()
        try await store.waitForRows(1)
        SettingsManager.setListeningHistoryClearedAt(clock.date, in: defaults)

        let relaunched = makeRecorder(store: store, clock: clock, defaults: defaults)
        for second in 31...40 {
            clock.advance(1)
            relaunched.observe(track: track, time: Double(second), duration: 100)
        }
        relaunched.finish()
        try await store.waitForSettledRows(2)
        XCTAssertEqual(store.rows.map(\.secondsListened), [30, 9])
    }

    func testReplacingTheTrackEndsItsListen() async throws {
        let store = StubListeningStore()
        let clock = Clock()
        let recorder = makeRecorder(store: store, clock: clock)
        for second in 0...20 {
            clock.advance(1)
            recorder.observe(track: makeTrack(id: "a"), time: Double(second), duration: 200)
        }
        recorder.observe(track: makeTrack(id: "b"), time: 0, duration: 200)

        let record = try await store.waitForLastRecord("replaced")
        XCTAssertEqual(record.trackKey, "a")
        XCTAssertTrue(record.skipped)
    }

    func testSwitchOffDiscardsTheListenAndTimeHeardWhileOffIsNeverSaved() async throws {
        let defaults = makeDefaults()
        let store = StubListeningStore()
        let clock = Clock()
        let recorder = makeRecorder(store: store, clock: clock, defaults: defaults)
        let track = makeTrack(id: "a")
        func play(_ range: ClosedRange<Int>) {
            for second in range {
                clock.advance(1)
                recorder.observe(track: track, time: Double(second), duration: 100)
            }
        }

        play(0...20)
        defaults.set(false, forKey: SettingsManager.listeningHistoryEnabledKey)
        play(21...30)
        recorder.finish()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.calls.count, 0)

        defaults.set(true, forKey: SettingsManager.listeningHistoryEnabledKey)
        play(31...40)
        recorder.finish()
        let record = try await store.waitForLastRecord("after switching on")
        XCTAssertEqual(record.secondsListened, 9, accuracy: 0.001)
    }

    func testListeningHistoryDefaultsOn() {
        XCTAssertTrue(SettingsManager.isListeningHistoryEnabled(in: makeDefaults()))
    }

    // MARK: - Helpers

    private final class Clock: @unchecked Sendable {
        private(set) var date = Date(timeIntervalSince1970: 1_000_000)
        func advance(_ seconds: Double) { date = date.addingTimeInterval(seconds) }
    }

    private func makeRecorder(
        store: StubListeningStore,
        clock: Clock,
        defaults: UserDefaults? = nil,
        context: ListeningRecorder.Context? = nil
    ) -> ListeningRecorder {
        let recorder = ListeningRecorder(
            repository: store,
            device: .init(name: "Test Device", platform: "iOS"),
            defaults: defaults ?? makeDefaults(),
            now: { clock.date }
        )
        recorder.context = context
        return recorder
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "ListeningRecorderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeTrack(id: String) -> Track {
        Track(id: id, key: "/library/metadata/\(id)", title: "Song \(id)", sourceCompositeKey: "plex:a:s:l")
    }
}

private final class PlexPlays: @unchecked Sendable {
    private let lock = NSLock()
    private var played: [Date] = []
    var dates: [Date] { lock.withLock { played } }
    func add(_ date: Date) { lock.withLock { played.append(date) } }
}

private final class QueuedDays: ListeningCloudStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [String] = []
    var days: [String] { lock.withLock { queued } }

    func markDirty(days: [String]) async { lock.withLock { queued += days } }
    func configure(
        payload: @escaping ListeningCloudStore.PayloadProvider,
        incoming: @escaping ListeningCloudStore.IncomingHandler,
        marker: @escaping ListeningCloudStore.MarkerHandler,
        emptyPayload: Data,
        reset: @escaping @Sendable () async -> Void
    ) async {}
    func saveMarker(_ date: Date) async {}
    func sendPending() async {}
    func start() async {}
    func fetchChanges() async throws {}
}

/// Keeps every `record` call in order and, like the repository, one row per id.
private final class StubListeningStore: ListeningHistoryRepositoryProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ListenRecord] = []

    var calls: [ListenRecord] { lock.withLock { stored } }
    var rows: [ListenRecord] {
        lock.withLock {
            var byID: [String: ListenRecord] = [:]
            var order: [String] = []
            for call in stored {
                if byID[call.id] == nil { order.append(call.id) }
                byID[call.id] = call
            }
            return order.compactMap { byID[$0] }
        }
    }

    func waitForCalls(_ count: Int) async throws {
        for _ in 0..<200 where calls.count < count { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertGreaterThanOrEqual(calls.count, count)
    }

    func waitForRows(_ count: Int) async throws {
        for _ in 0..<200 where rows.count < count { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    func waitForSettledRows(_ count: Int) async throws {
        try await waitForRows(count)
        try await Task.sleep(nanoseconds: 50_000_000)
    }

    func waitForLastRecord(_ message: String) async throws -> ListenRecord {
        for _ in 0..<200 {
            try await Task.sleep(nanoseconds: 10_000_000)
            if let last = calls.last, lock.withLock({ true }) {
                try await Task.sleep(nanoseconds: 20_000_000)
                return calls.last ?? last
            }
        }
        throw XCTSkip("No record written: \(message)")
    }

    func record(_ listen: ListenRecord) async throws { lock.withLock { stored.append(listen) } }
    func importListens(_ listens: [ListenRecord], clearedAt: @escaping @Sendable () -> Date?) async throws -> Int { 0 }
    func importCountDeltas(sourceCompositeKey: String, _ deltas: [CountDelta], clearedAt: @escaping @Sendable () -> Date?) async throws -> Int { 0 }
    func upsertSyncedListens(_ listens: [ListenRecord], clearedAt: @escaping @Sendable () -> Date?) async throws -> Int { 0 }
    func fetchOwnSyncableListens(deviceID: String, from: Date, to: Date) async throws -> [ListenRecord] { [] }
    func ownSyncableDayStarts(deviceID: String, calendar: Calendar) async throws -> Set<Date> { [] }
    func count() async throws -> Int { rows.count }
    func fetchListens(limit: Int) async throws -> [ListenRecord] { rows }
    func deleteAll() async throws {}
}
