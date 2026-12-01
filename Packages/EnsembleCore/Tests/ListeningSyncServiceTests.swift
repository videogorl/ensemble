import EnsembleCloud
import EnsemblePersistence
import XCTest
@testable import EnsembleCore

final class ListeningSyncServiceTests: XCTestCase {
    private let source = "plex:acct:server:lib"
    private var utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private func listen(_ id: String, track: String = "t1", at seconds: TimeInterval, origin: ListenOrigin = .ensemble) -> ListenRecord {
        ListenRecord(
            id: id, sourceCompositeKey: source, trackKey: track, title: "Song \(track)", duration: 200,
            startedAt: Date(timeIntervalSince1970: seconds), secondsListened: 180,
            completed: true, origin: origin
        )
    }

    private func makeService(
        repository: ListeningHistoryRepository = ListeningHistoryRepository(coreDataStack: .inMemory()),
        store: FakeCloudStore = FakeCloudStore(),
        defaults: UserDefaults? = nil
    ) -> (ListeningSyncService, FakeCloudStore, ListeningHistoryRepository, UserDefaults) {
        let defaults = defaults ?? makeDefaults()
        let service = ListeningSyncService(
            store: store, repository: repository, defaults: defaults, deviceID: "me", calendar: utc
        )
        return (service, store, repository, defaults)
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "ListeningSyncServiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func incoming(from device: String, rows: [ListenRecord], day: String = "1970-01-01") throws -> IncomingListeningDay {
        IncomingListeningDay(
            recordName: "\(device).\(day)", deviceID: device, day: day, payload: try ListeningDayCodec.encode(rows)
        )
    }

    func testDayRecordsRoundTripAndKeepToLocalDays() throws {
        let rows = [listen("me:1", at: 100), listen("me:2", track: "t2", at: 200)]
        XCTAssertEqual(try ListeningDayCodec.decode(ListeningDayCodec.encode(rows)), rows)

        XCTAssertEqual(ListeningDay.key(for: Date(timeIntervalSince1970: 86_400 + 5), calendar: utc), "1970-01-02")
        let span = try XCTUnwrap(ListeningDay.interval(forKey: "1970-01-02", calendar: utc))
        XCTAssertEqual(span.start, Date(timeIntervalSince1970: 86_400))
        XCTAssertEqual(span.end, Date(timeIntervalSince1970: 172_800))
        XCTAssertNil(ListeningDay.interval(forKey: "garbage", calendar: utc))
    }

    func testOnlyRowsThisDeviceWroteUpload() async throws {
        let (service, _, repository, _) = makeService()
        try await repository.record(listen("me:1", at: 100))
        try await repository.record(listen("legacy-uuid", track: "t2", at: 200))
        try await repository.record(listen("other:1", track: "t3", at: 300))
        _ = try await repository.importListens([listen("plex:1", track: "t4", at: 400, origin: .plexHistory)])

        let maybePayload = try await service.payload(forDay: "1970-01-01")
        let payload = try XCTUnwrap(maybePayload)
        let uploaded = try XCTUnwrap(ListeningDayCodec.decode(payload))
        XCTAssertEqual(uploaded.map(\.id), ["me:1", "me:legacy-uuid"])
        let empty = try await service.payload(forDay: "1970-01-05")
        XCTAssertNil(empty, "a day with no rows of this device's has nothing to upload")
    }

    func testForeignRowsUpsertAreNotUploadedAndCannotPassAsOwn() async throws {
        let (service, _, repository, _) = makeService()
        let theirs = [listen("other:1", at: 100), listen("other:1b", track: "t2", at: 200)]
        let planted = listen("me:planted", track: "t3", at: 300) // claims to be this device's
        let imported = listen("plex:9", track: "t4", at: 400, origin: .plexHistory)

        let applied = await service.apply([try incoming(from: "other", rows: theirs + [planted, imported])])
        XCTAssertTrue(applied)

        let stored = try await repository.fetchListens(limit: 10)
        XCTAssertEqual(stored.map(\.id), ["other:1", "other:1b"])
        let upload = try await service.payload(forDay: "1970-01-01")
        XCTAssertNil(upload, "rows that came from another device are never re-uploaded")

        // The same day arriving again is harmless.
        let again = await service.apply([try incoming(from: "other", rows: theirs)])
        XCTAssertTrue(again)
        let total = try await repository.count()
        XCTAssertEqual(total, 2)
    }

    func testSyncedRowDropsTheServerCopyOfTheSamePlay() async throws {
        let (service, _, repository, _) = makeService()
        _ = try await repository.importListens([listen("plex:1", at: 190, origin: .plexHistory)])

        _ = await service.apply([try incoming(from: "other", rows: [listen("other:1", at: 0)])])

        let ids = try await repository.fetchListens(limit: 10).map(\.id)
        XCTAssertEqual(ids, ["other:1"])
        let added = try await repository.importListens([listen("plex:2", at: 150, origin: .plexHistory)])
        XCTAssertEqual(added, 0)
    }

    func testClearDeletesOwnRecordsAndKeepsOldForeignRowsOut() async throws {
        let defaults = makeDefaults()
        let (service, store, repository, _) = makeService(defaults: defaults)
        try await repository.record(listen("me:1", at: 100))

        let recorder = ListeningRecorder(
            repository: repository, device: .init(name: "Test", platform: "iOS"), sync: service,
            defaults: defaults, now: { Date(timeIntervalSince1970: 1_000) }
        )
        try await recorder.clearHistory()

        XCTAssertEqual(store.deleteCount, 1)
        let afterClear = try await repository.count()
        XCTAssertEqual(afterClear, 0)
        XCTAssertEqual(SettingsManager.listeningHistoryClearedAt(in: defaults), Date(timeIntervalSince1970: 1_000))

        // Another device's day that spans the Clear: only plays after it are applied.
        let applied = await service.apply([try incoming(from: "other", rows: [
            listen("other:old", at: 900), listen("other:edge", track: "t2", at: 1_000), listen("other:new", track: "t3", at: 1_100),
        ])])
        XCTAssertTrue(applied)
        let ids = try await repository.fetchListens(limit: 10).map(\.id)
        XCTAssertEqual(ids, ["other:new"])
    }

    func testRecordedRowsNameTheDeviceAndQueueTheirDay() async throws {
        let (service, store, repository, defaults) = makeService()
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let recorder = ListeningRecorder(
            repository: repository, device: .init(name: "Test", platform: "iOS"), sync: service,
            defaults: defaults, now: { clock }
        )
        let track = Track(id: "t1", key: "/library/metadata/t1", title: "Song", sourceCompositeKey: source)
        for position in 0...95 {
            clock.addTimeInterval(1)
            recorder.observe(track: track, time: Double(position), duration: 100)
        }
        recorder.finish()
        for _ in 0..<200 where store.markedDays.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }

        let stored = try await repository.fetchListens(limit: 10)
        XCTAssertEqual(stored.count, 1)
        XCTAssertTrue(stored[0].id.hasPrefix("me:"))
        XCTAssertEqual(Set(store.markedDays), [ListeningDay.key(for: stored[0].startedAt, calendar: utc)])
    }

    func testStartQueuesTheExistingLogOnceAndAnAccountChangeQueuesItAgain() async throws {
        let (service, store, repository, defaults) = makeService()
        try await repository.record(listen("me:1", at: 100))
        try await repository.record(listen("me:2", track: "t2", at: 86_400 + 100))

        await service.start()
        XCTAssertEqual(Set(store.markedDays), ["1970-01-01", "1970-01-02"])
        XCTAssertEqual(store.startCount, 1)

        store.markedDays = []
        let (second, _, _, _) = makeService(repository: repository, store: store, defaults: defaults)
        await second.start()
        XCTAssertTrue(store.markedDays.isEmpty, "the backfill runs once")

        await store.reset?()
        XCTAssertEqual(Set(store.markedDays), ["1970-01-01", "1970-01-02"])
    }
}

private final class FakeCloudStore: ListeningCloudStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var _marked: [String] = []
    private var _deletes = 0
    private var _starts = 0
    private(set) var reset: (@Sendable () async -> Void)?

    var markedDays: [String] {
        get { lock.withLock { _marked } }
        set { lock.withLock { _marked = newValue } }
    }
    var deleteCount: Int { lock.withLock { _deletes } }
    var startCount: Int { lock.withLock { _starts } }

    func configure(
        payload: @escaping ListeningCloudStore.PayloadProvider,
        incoming: @escaping ListeningCloudStore.IncomingHandler,
        reset: @escaping @Sendable () async -> Void
    ) async {
        self.reset = reset
    }

    func markDirty(days: [String]) async { lock.withLock { _marked += days } }
    func deleteOwnRecords() async { lock.withLock { _deletes += 1 } }
    func start() async { lock.withLock { _starts += 1 } }
    func fetchChanges() async throws {}
}
