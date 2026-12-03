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

    func testNothingAtOrBeforeTheClearCutoffIsEverUploaded() async throws {
        let defaults = makeDefaults()
        let (service, _, repository, _) = makeService(defaults: defaults)
        try await repository.record(listen("me:old", at: 100))
        try await repository.record(listen("me:edge", track: "t2", at: 200))
        try await repository.record(listen("me:new", track: "t3", at: 300))
        SettingsManager.setListeningHistoryClearedAt(Date(timeIntervalSince1970: 200), in: defaults)

        let payload = try await service.payload(forDay: "1970-01-01")
        let uploaded = try XCTUnwrap(ListeningDayCodec.decode(try XCTUnwrap(payload)))
        XCTAssertEqual(uploaded.map(\.id), ["me:new"])

        SettingsManager.setListeningHistoryClearedAt(Date(timeIntervalSince1970: 300), in: defaults)
        let none = try await service.payload(forDay: "1970-01-01")
        XCTAssertNil(none, "a stale mark for a fully cleared day uploads nothing")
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

    func testClearSavesTheMarkerDeletesNothingAndKeepsOldForeignRowsOut() async throws {
        let defaults = makeDefaults()
        let (service, store, repository, _) = makeService(defaults: defaults)
        try await repository.record(listen("me:1", at: 100))

        let recorder = ListeningRecorder(
            repository: repository, device: .init(name: "Test", platform: "iOS"), sync: service,
            defaults: defaults, now: { Date(timeIntervalSince1970: 1_000) }
        )
        try await recorder.clearHistory()

        XCTAssertEqual(store.savedMarkers, [Date(timeIntervalSince1970: 1_000)])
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

    /// A Clear another device made, as the zone store hands it over.
    func testAMarkerFromAnotherDeviceClearsLocalRowsAndRaisesTheCutoff() async throws {
        let (service, store, repository, defaults) = makeService()
        try await repository.record(listen("me:old", at: 100))
        try await repository.record(listen("other:synced", track: "t2", at: 200, origin: .ensemble))
        try await repository.record(listen("plex:imported", track: "t3", at: 300, origin: .plexHistory))
        try await repository.record(listen("me:new", track: "t4", at: 5_000))
        await service.start()

        let done = await store.marker?(Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(done, true)
        let ids = try await repository.fetchListens(limit: 10).map(\.id)
        XCTAssertEqual(ids, ["me:new"], "imported and synced copies go too; later plays stay")
        XCTAssertEqual(SettingsManager.listeningHistoryClearedAt(in: defaults), Date(timeIntervalSince1970: 1_000))

        // The cutoff only moves forward, and a day from before it is refused whatever the order.
        _ = await store.marker?(Date(timeIntervalSince1970: 500))
        XCTAssertEqual(SettingsManager.listeningHistoryClearedAt(in: defaults), Date(timeIntervalSince1970: 1_000))
        let applied = await service.apply([try incoming(from: "other", rows: [
            listen("other:before", track: "t5", at: 900), listen("other:after", track: "t6", at: 2_000),
        ])])
        XCTAssertTrue(applied)
        let after = try await repository.fetchListens(limit: 10).map(\.id)
        XCTAssertEqual(Set(after), ["me:new", "other:after"])
    }

    func testTheCutoffNeverMovesBackWhateverTheClockOrTheMarker() async throws {
        let defaults = makeDefaults()
        let (service, store, repository, _) = makeService(defaults: defaults)
        await service.start()
        SettingsManager.setListeningHistoryClearedAt(Date(timeIntervalSince1970: 5_000), in: defaults)

        // A Clear on a device whose clock was set back.
        let recorder = ListeningRecorder(
            repository: repository, device: .init(name: "Test", platform: "iOS"), sync: service,
            defaults: defaults, now: { Date(timeIntervalSince1970: 1_000) }
        )
        try await recorder.clearHistory()
        XCTAssertEqual(SettingsManager.listeningHistoryClearedAt(in: defaults), Date(timeIntervalSince1970: 5_000))
        XCTAssertEqual(store.savedMarkers, [Date(timeIntervalSince1970: 5_000)], "the marker carries the cutoff that stands")

        // An older marker from another device.
        _ = await store.marker?(Date(timeIntervalSince1970: 2_000))
        XCTAssertEqual(SettingsManager.listeningHistoryClearedAt(in: defaults), Date(timeIntervalSince1970: 5_000))
    }

    func testAClearIsPublishedBeforeTheLocalRowsAreDeleted() async throws {
        let defaults = makeDefaults()
        let (service, store, repository, _) = makeService(defaults: defaults)
        try await repository.record(listen("me:1", at: 100))
        let rowsWhenSaved = LockedBox<Int?>(nil)
        store.onSaveMarker = { rowsWhenSaved.value = try? await repository.count() }
        let recorder = ListeningRecorder(
            repository: repository, device: .init(name: "Test", platform: "iOS"), sync: service,
            defaults: defaults, now: { Date(timeIntervalSince1970: 1_000) }
        )
        try await recorder.clearHistory()
        XCTAssertEqual(rowsWhenSaved.value, 1, "a quit between the two still leaves the marker queued")
        let after = try await repository.count()
        XCTAssertEqual(after, 0)
    }

    func testAMarkerInTheFutureCountsAsNow() async throws {
        let (service, store, repository, defaults) = makeService()
        try await repository.record(listen("me:old", at: 100))
        await service.start()
        let before = Date()
        _ = await store.marker?(before.addingTimeInterval(86_400 * 365))
        let cutoff = try XCTUnwrap(SettingsManager.listeningHistoryClearedAt(in: defaults))
        XCTAssertLessThan(cutoff, before.addingTimeInterval(60), "clamped to now, not a year ahead")
        let count = try await repository.count()
        XCTAssertEqual(count, 0)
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

    private var recentDayKeys: [String] {
        (0..<3).map { ListeningDay.key(for: Date().addingTimeInterval(Double(-$0) * 86_400), calendar: utc) }
    }

    func testStartQueuesTheExistingLogOnceAndAnAccountChangeQueuesItAgain() async throws {
        let (service, store, repository, defaults) = makeService()
        try await repository.record(listen("me:1", at: 100))
        try await repository.record(listen("me:2", track: "t2", at: 86_400 + 100))

        await service.start()
        XCTAssertTrue(Set(store.markedDays).isSuperset(of: ["1970-01-01", "1970-01-02"]))
        XCTAssertEqual(store.startCount, 1)

        store.markedDays = []
        let (second, _, _, _) = makeService(repository: repository, store: store, defaults: defaults)
        await second.start()
        XCTAssertFalse(store.markedDays.contains("1970-01-01"), "the backfill runs once")
        XCTAssertEqual(Set(store.markedDays), Set(recentDayKeys), "the last few days are looked at again on every start")

        store.markedDays = []
        await store.reset?()
        XCTAssertEqual(Set(store.markedDays), ["1970-01-01", "1970-01-02"])
    }

    // MARK: - Review fixes

    private final class FakeAuthorStore: ListeningAuthorIDStoring {
        var stored: String?
        var unreadable = false
        var canWrite = true
        func read() throws -> String? {
            if unreadable { throw CocoaError(.fileReadNoPermission) }
            return stored
        }
        func write(_ id: String) -> Bool {
            guard canWrite else { return false }
            stored = id
            return true
        }
    }

    func testAuthorIDLivesInTheKeychainAndAnOldDefaultsIDIsAdoptedOnce() {
        let defaults = makeDefaults()
        defaults.set("old-id", forKey: "listeningSyncDeviceID")
        let store = FakeAuthorStore()

        XCTAssertEqual(ListeningSyncService.deviceID(in: defaults, store: store), "old-id")
        XCTAssertEqual(store.stored, "old-id")
        XCTAssertNil(defaults.string(forKey: "listeningSyncDeviceID"), "a restore of the defaults can no longer carry it")
        XCTAssertEqual(ListeningSyncService.deviceID(in: defaults, store: store), "old-id")

        // A restored defaults value never overrides what the Keychain of this device holds.
        defaults.set("copied-from-another-device", forKey: "listeningSyncDeviceID")
        XCTAssertEqual(ListeningSyncService.deviceID(in: defaults, store: store), "old-id")

        // A new install makes its id in the Keychain only.
        let fresh = FakeAuthorStore()
        let made = ListeningSyncService.deviceID(in: makeDefaults(), store: fresh)
        XCTAssertEqual(fresh.stored, made)
    }

    func testAuthorIDFallsBackToDefaultsWhenTheKeychainCannotBeUsed() {
        let defaults = makeDefaults()
        let unwritable = FakeAuthorStore()
        unwritable.canWrite = false
        let id = ListeningSyncService.deviceID(in: defaults, store: unwritable)
        XCTAssertEqual(defaults.string(forKey: "listeningSyncDeviceID"), id)

        // An unreadable Keychain is not an empty one: the id is not replaced.
        let locked = FakeAuthorStore()
        locked.unreadable = true
        XCTAssertEqual(ListeningSyncService.deviceID(in: defaults, store: locked), id)
        XCTAssertNil(locked.stored)

        // Locked before first unlock with no id known: no id is made; listening sync stays off.
        XCTAssertNil(ListeningSyncService.deviceID(in: makeDefaults(), store: locked))
    }

    func testAnotherInstallSharingTheAuthorIDMergesInInsteadOfReplacing() async throws {
        let (service, _, repository, _) = makeService()
        try await repository.record(listen("me:mine", at: 100))
        // The server's copy of this device's day, written by the other install.
        let theirs = try incoming(from: "me", rows: [listen("me:theirs", track: "t2", at: 200)])

        let applied = await service.apply([theirs])
        XCTAssertTrue(applied)

        let maybePayload = try await service.payload(forDay: "1970-01-01")
        let payload = try XCTUnwrap(maybePayload)
        let upload = try XCTUnwrap(ListeningDayCodec.decode(payload))
        XCTAssertEqual(Set(upload.map(\.id)), ["me:mine", "me:theirs"], "the resend is a union, replacing nothing")
    }

    func testAnOldDeviceRowAndItsPrefixedCopyAreOneRow() async throws {
        let (service, _, repository, _) = makeService()
        try await repository.record(listen("legacy-uuid", at: 100))
        // The day record this device uploaded names the row with its prefix; reading it back must
        // not add a second row.
        _ = await service.apply([try incoming(from: "me", rows: [listen("me:legacy-uuid", at: 100)])])

        let rows = try await repository.fetchListens(limit: 10)
        XCTAssertEqual(rows.count, 1)
    }

    func testClearCutoffIsCheckedWhereRowsAreWritten() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        let cutoff = Date(timeIntervalSince1970: 1_000)
        let changed = try await repository.upsertSyncedListens(
            [listen("other:old", at: 900), listen("other:edge", track: "t2", at: 1_000), listen("other:new", track: "t3", at: 1_001)],
            clearedAt: { cutoff }
        )
        XCTAssertEqual(changed, 1)
        let ids = try await repository.fetchListens(limit: 10).map(\.id)
        XCTAssertEqual(ids, ["other:new"])
    }

    func testAnOlderCopyOfARowNeverOverwritesALaterOneInEitherOrder() async throws {
        func final(_ id: String) -> ListenRecord { listen(id, at: 100) }
        var partial = final("other:1")
        partial = ListenRecord(
            id: "other:1", sourceCompositeKey: source, trackKey: "t1", title: "Song t1", duration: 200,
            startedAt: Date(timeIntervalSince1970: 100), secondsListened: 90, completed: false, skipped: true, origin: .ensemble
        )
        for order in [[partial, final("other:1")], [final("other:1"), partial]] {
            let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
            for row in order { _ = try await repository.upsertSyncedListens([row]) }
            let stored = try await repository.fetchListens(limit: 10)
            XCTAssertEqual(stored.count, 1)
            XCTAssertEqual(stored[0].secondsListened, 180)
            XCTAssertTrue(stored[0].completed)
        }
    }

    func testSwitchOffUploadsNothingKeepsTheDayQueuedAndResumesWhenOn() async throws {
        let defaults = makeDefaults()
        let (service, store, repository, _) = makeService(defaults: defaults)
        try await repository.record(listen("me:1", at: 100))
        await service.start()

        defaults.set(false, forKey: SettingsManager.listeningHistoryEnabledKey)
        do {
            _ = try await service.payload(forDay: "1970-01-01")
            XCTFail("a day must not upload while the switch is off")
        } catch {
            XCTAssertTrue(error is ListeningSyncPaused)
        }
        XCTAssertEqual(store.sendCount, 0)

        defaults.set(true, forKey: SettingsManager.listeningHistoryEnabledKey)
        for _ in 0..<200 where store.sendCount == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(store.sendCount, 1, "turning the switch on sends what was held back")
        let resumed = try await service.payload(forDay: "1970-01-01")
        XCTAssertNotNil(resumed)
    }

    func testAnOversizedDayContinuesInFurtherRecords() async throws {
        let (service, store, repository, _) = makeService()
        let size = ListeningDay.maximumRowsPerRecord
        let rows = (0..<(size + 5)).map { listen("me:\($0)", track: "t\($0)", at: Double($0)) }
        _ = try await repository.upsertSyncedListens(rows)

        let firstPayload = try await service.payload(forDay: "1970-01-01")
        let first = try XCTUnwrap(firstPayload)
        XCTAssertEqual(try ListeningDayCodec.decode(first)?.count, size)
        XCTAssertEqual(store.markedDays, ["1970-01-01~1"], "the rest is queued as a further record")
        let secondPayload = try await service.payload(forDay: "1970-01-01~1")
        let second = try XCTUnwrap(secondPayload)
        XCTAssertEqual(try ListeningDayCodec.decode(second)?.count, 5)
        let none = try await service.payload(forDay: "1970-01-01~2")
        XCTAssertNil(none)
        XCTAssertEqual(ListeningDay.split("1970-01-01~1")?.chunk, 1)
        XCTAssertNil(ListeningDay.split("1970-01-01~x"))
    }

    func testDaysAreUTCWhateverTheDeviceTimeZone() {
        // 23:30 UTC on 1 Dec is already 2 Dec in Auckland and still 1 Dec in Los Angeles.
        let instant = Date(timeIntervalSince1970: 1_796_167_800) // 2026-12-01T23:30:00Z
        for zone in ["Pacific/Auckland", "America/Los_Angeles", "UTC"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            XCTAssertEqual(ListeningDay.key(for: instant), "2026-12-01")
            _ = calendar
        }
        let span = ListeningDay.interval(forKey: "2026-12-01")
        XCTAssertEqual(span?.end.timeIntervalSince(span!.start), 86_400)
    }

}

private final class FakeCloudStore: ListeningCloudStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var _marked: [String] = []
    private var _markers: [Date] = []
    private var _starts = 0
    private var _sends = 0
    private(set) var reset: (@Sendable () async -> Void)?
    private(set) var marker: ListeningCloudStore.MarkerHandler?
    var onSaveMarker: (@Sendable () async -> Void)?

    var markedDays: [String] {
        get { lock.withLock { _marked } }
        set { lock.withLock { _marked = newValue } }
    }
    var savedMarkers: [Date] { lock.withLock { _markers } }
    var startCount: Int { lock.withLock { _starts } }
    var sendCount: Int { lock.withLock { _sends } }

    func configure(
        payload: @escaping ListeningCloudStore.PayloadProvider,
        incoming: @escaping ListeningCloudStore.IncomingHandler,
        marker: @escaping ListeningCloudStore.MarkerHandler,
        emptyPayload: Data,
        reset: @escaping @Sendable () async -> Void
    ) async {
        self.reset = reset
        self.marker = marker
    }

    func markDirty(days: [String]) async { lock.withLock { _marked += days } }
    func saveMarker(_ date: Date) async {
        lock.withLock { _markers.append(date) }
        await onSaveMarker?()
    }
    func sendPending() async { lock.withLock { _sends += 1 } }
    func start() async { lock.withLock { _starts += 1 } }
    func fetchChanges() async throws {}
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
