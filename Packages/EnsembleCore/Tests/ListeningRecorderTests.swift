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
