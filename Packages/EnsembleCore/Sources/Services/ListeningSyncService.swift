import EnsembleAPI
import EnsembleCloud
import EnsemblePersistence
import Foundation

/// What the recorder tells the sync about the log.
protocol ListeningSyncing: AnyObject, Sendable {
    /// Names this device in the ids of the rows it writes.
    var deviceID: String { get }
    /// A row was written or updated.
    func recorded(_ listen: ListenRecord)
    /// The log was cleared on this device, with every play started at or before `cutoff`.
    func cleared(at cutoff: Date) async
}

/// The cloud side of the listening sync, so the service is tested without CloudKit.
protocol ListeningCloudStoring: Sendable {
    func configure(
        payload: @escaping ListeningCloudStore.PayloadProvider,
        incoming: @escaping ListeningCloudStore.IncomingHandler,
        marker: @escaping ListeningCloudStore.MarkerHandler,
        emptyPayload: Data,
        reset: @escaping @Sendable () async -> Void
    ) async
    func markDirty(days: [String]) async
    func saveMarker(_ date: Date) async
    func sendPending() async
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

/// A day as the record key `yyyy-MM-dd`, in UTC so a record's rows do not change when the device
/// changes time zone. A day with more rows than one record should hold continues in `yyyy-MM-dd~1`,
/// `~2`, and so on.
enum ListeningDay {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()
    /// Rows beyond this go into a further record; far below CloudKit's 1 MB record limit.
    static let maximumRowsPerRecord = 1_500

    static func key(for date: Date, calendar: Calendar = utc) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The key split into its day and its chunk number (0 for the first record).
    static func split(_ key: String) -> (day: String, chunk: Int)? {
        let pieces = key.split(separator: "~", omittingEmptySubsequences: false)
        guard pieces.count <= 2, let day = pieces.first else { return nil }
        guard pieces.count == 2 else { return (String(day), 0) }
        guard let chunk = Int(pieces[1]), chunk > 0 else { return nil }
        return (String(day), chunk)
    }

    static func chunkKey(day: String, chunk: Int) -> String {
        chunk == 0 ? day : "\(day)~\(chunk)"
    }

    /// The day's span, or nil for a key that is not a day.
    static func interval(forKey key: String, calendar: Calendar = utc) -> (start: Date, end: Date)? {
        guard let day = split(key)?.day else { return nil }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return (start, end)
    }
}

/// Uploads are held back while the Listening History switch is off.
struct ListeningSyncPaused: Error {}

/// Where this install's author id lives. The default is the Keychain with a this-device-only
/// class, so a restore onto another device does not carry it.
protocol ListeningAuthorIDStoring {
    /// The stored id; nil when none; throws when the store cannot be read (never mistaken for none).
    func read() throws -> String?
    func write(_ id: String) -> Bool
}

struct KeychainAuthorID: ListeningAuthorIDStoring {
    private static let key = "listening_sync_author_id"
    func read() throws -> String? { try KeychainService.shared.getThisDeviceOnly(Self.key) }
    func write(_ id: String) -> Bool {
        (try? KeychainService.shared.saveThisDeviceOnly(id, forKey: Self.key)) != nil
    }
}

/// Syncs the Ensemble-origin rows of the listening log through the private iCloud database.
///
/// This device uploads one record per UTC day with the rows it wrote that day (see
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
    let calendar: Calendar
    private let lock = NSLock()
    private var wasEnabled: Bool
    private var observer: NSObjectProtocol?

    /// This install's author id, made once and kept in the Keychain (this device only). An id an
    /// earlier build kept in `UserDefaults` is adopted into the Keychain once and removed from
    /// `UserDefaults`, so a later backup restore cannot copy it. Adoption cannot tell a restored
    /// copy from the original, which is why a conflict on a day record merges rows rather than
    /// replacing them. When the Keychain cannot be written the id stays in `UserDefaults`.
    ///
    /// Nil when the Keychain cannot be read and no id is known (for example before the first
    /// unlock after a restart): a new id must never be made then, because it would orphan the real
    /// one. Listening sync stays off for that launch.
    static func deviceID(in defaults: UserDefaults = .standard, store: ListeningAuthorIDStoring = KeychainAuthorID()) -> String? {
        let stored: String?
        do { stored = try store.read() } catch {
            return defaults.string(forKey: deviceIDKey)
        }
        if let stored { return stored }
        let id = defaults.string(forKey: deviceIDKey) ?? UUID().uuidString
        if store.write(id) {
            defaults.removeObject(forKey: deviceIDKey)
        } else {
            defaults.set(id, forKey: deviceIDKey)
        }
        return id
    }

    init(
        store: ListeningCloudStoring,
        repository: ListeningHistoryRepositoryProtocol,
        defaults: UserDefaults = .standard,
        deviceID: String,
        calendar: Calendar = ListeningDay.utc
    ) {
        self.store = store
        self.repository = repository
        self.defaults = defaults
        self.deviceID = deviceID
        self.calendar = calendar
        wasEnabled = SettingsManager.isListeningHistoryEnabled(in: defaults)
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private var isEnabled: Bool { SettingsManager.isListeningHistoryEnabled(in: defaults) }

    /// Connects the store, queues every day the log already holds the first time, and starts the engine.
    func start() async {
        await store.configure(
            payload: { [weak self] day in try await self?.payload(forDay: day) },
            incoming: { [weak self] days in await self?.apply(days) ?? false },
            marker: { [weak self] date in await self?.clearLocally(through: date) ?? false },
            emptyPayload: (try? ListeningDayCodec.encode([])) ?? Data(),
            reset: { [weak self] in await self?.markAllDays() }
        )
        if !defaults.bool(forKey: Self.backfilledKey), await markAllDays() {
            defaults.set(true, forKey: Self.backfilledKey)
        }
        // A row can be saved without its day being queued (a quit in between): look at the last
        // few days again. A day with nothing new uploads nothing.
        let now = Date()
        await store.markDirty(days: (0..<3).compactMap {
            calendar.date(byAdding: .day, value: -$0, to: now).map { ListeningDay.key(for: $0, calendar: calendar) }
        })
        observeSwitch()
        await store.start()
    }

    /// Uploads held back while the switch was off resume when it is turned on.
    private func observeSwitch() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let enabled = self.isEnabled
            let resumed = self.lock.withLock { () -> Bool in
                defer { self.wasEnabled = enabled }
                return enabled && !self.wasEnabled
            }
            if resumed { Task { [store = self.store] in await store.sendPending() } }
        }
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

    /// Uploads the given days again, after a name refresh changed rows this device wrote.
    func reupload(days starts: Set<Date>) async {
        await store.markDirty(days: starts.map { ListeningDay.key(for: $0, calendar: calendar) })
    }

    /// Clear tells every device through one shared marker; nothing is deleted from iCloud. This
    /// device's days upload again without the cleared plays, and `apply` refuses other devices'
    /// rows from before the Clear.
    func cleared(at cutoff: Date) async {
        await store.saveMarker(cutoff)
    }

    /// Another device cleared the log at `date`: the same Clear here. The cutoff moves first, so
    /// nothing from before it is written meanwhile; a date in the future counts as now.
    func clearLocally(through date: Date) async -> Bool {
        let cutoff = min(date, Date())
        let known = SettingsManager.listeningHistoryClearedAt(in: defaults)
        SettingsManager.setListeningHistoryClearedAt(max(known ?? cutoff, cutoff), in: defaults)
        do {
            try await repository.deleteListens(startedThrough: cutoff)
            return true
        } catch {
            EnsembleLogger.error("Listening sync: could not apply a Clear from another device: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Store callbacks

    /// One record's rows of the day, or nil when there are none. While the Listening History switch
    /// is off nothing uploads: the day stays queued and is built once the switch is on again.
    func payload(forDay key: String) async throws -> Data? {
        guard isEnabled else { throw ListeningSyncPaused() }
        guard let (day, chunk) = ListeningDay.split(key),
              let span = ListeningDay.interval(forKey: key, calendar: calendar) else { return nil }
        let fetched = try await repository.fetchOwnSyncableListens(deviceID: deviceID, from: span.start, to: span.end)
        // Read after the await: nothing at or before a Clear that landed while the rows were read goes up.
        let cutoff = SettingsManager.listeningHistoryClearedAt(in: defaults)
        let rows = fetched.filter { row in cutoff.map { row.startedAt > $0 } ?? true }
        let size = ListeningDay.maximumRowsPerRecord
        let chunks = stride(from: 0, to: rows.count, by: size).map { Array(rows[$0..<min($0 + size, rows.count)]) }
        if chunk == 0, chunks.count > 1 {
            await store.markDirty(days: (1..<chunks.count).map { ListeningDay.chunkKey(day: day, chunk: $0) })
        }
        guard chunk < chunks.count else { return nil }
        return try ListeningDayCodec.encode(chunks[chunk].map { $0.named(forAuthor: deviceID) })
    }

    /// Stores downloaded days: other devices', and this device's own name's (another install that
    /// shares this author id merges in by row id). True when none needs another try. Applied even
    /// while the Listening History switch is off: the switch stops recording and uploading, and a
    /// day that was fetched is not fetched again. The Clear cutoff is checked inside the write.
    func apply(_ days: [IncomingListeningDay]) async -> Bool {
        var complete = true
        for day in days {
            guard let rows = (try? ListeningDayCodec.decode(day.payload)) ?? nil else {
                EnsembleLogger.info("Listening sync: skipped a downloaded day this version cannot read")
                continue
            }
            do {
                // A row must name the device that uploaded it, so no day can plant a row under
                // another device's name, or this device's.
                let accepted = rows.filter { row in
                    ListenOrigin.synced.contains(row.origin)
                        && row.id.hasPrefix(day.deviceID + ListenRecord.authorSeparator)
                }
                _ = try await repository.upsertSyncedListens(accepted, clearedAt: { [defaults] in
                    SettingsManager.listeningHistoryClearedAt(in: defaults)
                })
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
