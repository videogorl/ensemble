import EnsembleCloud
import EnsemblePersistence
import Foundation

/// What the recorder tells the sync about the log.
protocol ListeningSyncing: AnyObject, Sendable {
    /// Names this device in the ids of the rows it writes.
    var deviceID: String { get }
    /// A row was written or updated.
    func recorded(_ listen: ListenRecord)
    /// The log was cleared on this device.
    func cleared() async
}

/// The cloud side of the listening sync, so the service is tested without CloudKit.
protocol ListeningCloudStoring: Sendable {
    func configure(
        payload: @escaping ListeningCloudStore.PayloadProvider,
        incoming: @escaping ListeningCloudStore.IncomingHandler,
        reset: @escaping @Sendable () async -> Void
    ) async
    func markDirty(days: [String]) async
    func deleteOwnRecords() async
    func start() async
    func fetchChanges() async throws
}

extension ListeningCloudStore: ListeningCloudStoring {}

/// One day's rows as they travel in a `ListeningDay` record: JSON, compressed.
enum ListeningDayCodec {
    private struct Payload: Codable {
        var version: Int
        var rows: [ListenRecord]
    }

    static let version = 1

    static func encode(_ rows: [ListenRecord]) throws -> Data {
        let json = try JSONEncoder().encode(Payload(version: version, rows: rows))
        return try (json as NSData).compressed(using: .zlib) as Data
    }

    /// Nil when a newer version wrote the day: this build must not guess at its layout.
    static func decode(_ data: Data) throws -> [ListenRecord]? {
        let json = try (data as NSData).decompressed(using: .zlib) as Data
        let payload = try JSONDecoder().decode(Payload.self, from: json)
        return payload.version <= version ? payload.rows : nil
    }
}

/// A local calendar day as the record key `yyyy-MM-dd`.
enum ListeningDay {
    static func key(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The day's span in the calendar's current time zone, or nil for a key that is not a day.
    static func interval(forKey key: String, calendar: Calendar) -> (start: Date, end: Date)? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return (start, end)
    }
}

/// Syncs the Ensemble-origin rows of the listening log through the private iCloud database.
///
/// This device uploads one record per local day with the rows it wrote that day (see
/// `ListenRecord.makeID` for how a row names its author). Other devices' days are upserted by row
/// id; a row that arrived from elsewhere is never uploaded again because its id names another
/// author. History imported from Plex is not synced; each device reads it from the server.
public final class ListeningSyncService: ListeningSyncing, @unchecked Sendable {
    private static let deviceIDKey = "listeningSyncDeviceID"
    private static let backfilledKey = "listeningSyncBackfilled"

    public let deviceID: String
    private let store: ListeningCloudStoring
    private let repository: ListeningHistoryRepositoryProtocol
    private let defaults: UserDefaults
    private let calendar: Calendar

    /// This install's author id, made once.
    static func deviceID(in defaults: UserDefaults = .standard) -> String {
        if let existing = defaults.string(forKey: deviceIDKey) { return existing }
        let created = UUID().uuidString
        defaults.set(created, forKey: deviceIDKey)
        return created
    }

    init(
        store: ListeningCloudStoring,
        repository: ListeningHistoryRepositoryProtocol,
        defaults: UserDefaults = .standard,
        deviceID: String? = nil,
        calendar: Calendar = .current
    ) {
        self.store = store
        self.repository = repository
        self.defaults = defaults
        self.deviceID = deviceID ?? Self.deviceID(in: defaults)
        self.calendar = calendar
    }

    /// Connects the store, queues every day the log already holds the first time, and starts the engine.
    func start() async {
        await store.configure(
            payload: { [weak self] day in try await self?.payload(forDay: day) },
            incoming: { [weak self] days in await self?.apply(days) ?? false },
            reset: { [weak self] in await self?.markAllDays() }
        )
        if !defaults.bool(forKey: Self.backfilledKey), await markAllDays() {
            defaults.set(true, forKey: Self.backfilledKey)
        }
        await store.start()
    }

    func fetchChanges() async throws {
        try await store.fetchChanges()
    }

    // MARK: - ListeningSyncing

    func recorded(_ listen: ListenRecord) {
        guard ListenOrigin.synced.contains(listen.origin) else { return }
        let day = ListeningDay.key(for: listen.startedAt, calendar: calendar)
        Task { [store] in await store.markDirty(days: [day]) }
    }

    /// Clear deletes this device's day records from iCloud and nothing else; other devices' records
    /// stay, and `apply` refuses their rows from before the Clear.
    func cleared() async {
        await store.deleteOwnRecords()
    }

    // MARK: - Store callbacks

    /// The day's own rows, or nil when there are none.
    func payload(forDay day: String) async throws -> Data? {
        guard let span = ListeningDay.interval(forKey: day, calendar: calendar) else { return nil }
        let rows = try await repository.fetchOwnSyncableListens(deviceID: deviceID, from: span.start, to: span.end)
        guard !rows.isEmpty else { return nil }
        return try ListeningDayCodec.encode(rows.map { $0.named(forAuthor: deviceID) })
    }

    /// Stores other devices' days. True when none needs another try. Applied even while the
    /// Listening History switch is off: the switch stops recording, and a day that was fetched is
    /// not fetched again.
    func apply(_ days: [IncomingListeningDay]) async -> Bool {
        let clearedAt = SettingsManager.listeningHistoryClearedAt(in: defaults)
        var complete = true
        for day in days where day.deviceID != deviceID {
            guard let rows = (try? ListeningDayCodec.decode(day.payload)) ?? nil else {
                EnsembleLogger.info("Listening sync: skipped a downloaded day this version cannot read")
                continue
            }
            do {
                // A row must name the device that uploaded it, so no day can plant a row that
                // this device would take for its own. Rows from before a Clear stay out.
                let accepted = rows.filter { row in
                    ListenOrigin.synced.contains(row.origin)
                        && row.id.hasPrefix(day.deviceID + ListenRecord.authorSeparator)
                        && clearedAt.map { row.startedAt > $0 } ?? true
                }
                _ = try await repository.upsertSyncedListens(accepted)
            } catch {
                EnsembleLogger.error("Listening sync: could not apply a downloaded day: \(error.localizedDescription)")
                complete = false
            }
        }
        return complete
    }

    /// Queues every day that holds a row this device wrote. True when the log could be read.
    @discardableResult
    func markAllDays() async -> Bool {
        do {
            let starts = try await repository.ownSyncableDayStarts(deviceID: deviceID, calendar: calendar)
            await store.markDirty(days: starts.map { ListeningDay.key(for: $0, calendar: calendar) })
            EnsembleLogger.info("Listening sync: queued \(starts.count) days")
            return true
        } catch {
            EnsembleLogger.error("Listening sync: could not list days to upload: \(error.localizedDescription)")
            return false
        }
    }
}
