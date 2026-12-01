import CloudKit
import EnsembleCloud
import Foundation
import Observation

/// One row of the Shared Playlists list. The index holds no titles, so these are
/// built from the saved playlist files.
public struct CloudPlaylistSummary: Identifiable, Equatable, Sendable {
    /// The playlist's UUID, which is also in its zone name.
    public let id: UUID
    public let zoneName: String
    /// Nil only while the root is unreadable.
    public let title: String?
    public let itemCount: Int
    /// The playlist itself can't be edited (deleted elsewhere, newer format, reset iCloud data).
    /// Editing is also off while `CloudPlaylistService.availability` isn't `.available`.
    public let isReadOnly: Bool
    public let readOnlyReason: String?
}

public enum CloudPlaylistServiceError: Error, Equatable {
    /// iCloud Sync is off or CloudKit is unavailable; edits need a connection.
    case syncUnavailable
}

/// Shared Playlists' list state and commands. Owns the one `CloudPlaylistStore` and
/// fetches at the moments design section 4.1 names. The saved local copy stays
/// visible whatever the sync switch or the network says; only an authoritative
/// answer from the store changes it.
@MainActor
@Observable
public final class CloudPlaylistService {
    public enum Availability: Equatable, Sendable {
        case available
        /// The main iCloud Sync switch is off: playlists are read-only.
        case syncOff
        /// No CloudKit entitlement, or the Debug "unreachable" option.
        case unavailable
    }

    public enum RefreshReason: String, Sendable {
        case launch, foreground, listOpened, playlistOpened, pullToRefresh, timer, account, debug
    }

    /// Screens whose visibility keeps the Mac's periodic fetch running.
    public enum Surface: Hashable, Sendable {
        case list, detail
    }

    public private(set) var playlists: [CloudPlaylistSummary] = []
    public private(set) var isRefreshing = false

    public var availability: Availability {
        if store == nil || CloudSyncService.simulatesUnreachableCloudKit { return .unavailable }
        return syncSettings.isMasterSyncEnabled ? .available : .syncOff
    }

    /// Nil when the build lacks the CloudKit entitlement. Debug route only.
    let store: CloudPlaylistStore?
    private let syncSettings: SyncSettingsManager
    private var refreshTask: Task<Void, Never>?
    /// Advances on an account change so a read that started before it can't publish.
    private var epoch = 0
    private var accountObserver: NSObjectProtocol?
    private var hasStarted = false
    private var isActive = false
    private var visibleSurfaces: Set<Surface> = []
    private var pollTask: Task<Void, Never>?
    private static let pollInterval: Duration = .seconds(60)

    public init(cloudSync: CloudSyncService, syncSettings: SyncSettingsManager) {
        self.syncSettings = syncSettings
        store = cloudSync.isCloudKitEnabled
            ? CloudPlaylistStore(container: CKContainer(identifier: "iCloud.com.videogorl.ensemble"))
            : nil
    }

    /// Shows the saved copy and watches for account changes. Idempotent; never touches CloudKit.
    public func start() {
        guard !hasStarted, let store else { return }
        hasStarted = true
        accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { [weak self] _ in
            // Outside the lane and the main actor, so queued work is stale at once.
            store.accountDidChange()
            Task { @MainActor in await self?.accountDidChange() }
        }
        Task { await reload() }
    }

    // MARK: - Lifecycle

    /// The Mac's active phase. Its periodic fetch runs only while active.
    public func setActive(_ active: Bool) {
        isActive = active
        updatePolling()
    }

    /// A screen that shows Shared Playlists appeared or disappeared.
    public func setSurface(_ surface: Surface, visible: Bool) {
        if visible { visibleSurfaces.insert(surface) } else { visibleSurfaces.remove(surface) }
        updatePolling()
    }

    private func updatePolling() {
        #if os(macOS)
        guard isActive, !visibleSurfaces.isEmpty else {
            pollTask?.cancel()
            pollTask = nil
            return
        }
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard !Task.isCancelled else { return }
                await self?.refresh(.timer)
            }
        }
        #endif
    }

    // MARK: - Fetch

    /// Fetches and republishes the list. A trigger that arrives during a fetch waits for it.
    /// With sync off or CloudKit unreachable, only the saved copy is reloaded.
    public func refresh(_ reason: RefreshReason) async {
        if let refreshTask {
            EnsembleLogger.info("Shared playlists: refresh reason=\(reason.rawValue) joined the running fetch")
            await refreshTask.value
            return
        }
        let task = Task { await self.performRefresh(reason) }
        refreshTask = task
        isRefreshing = true
        await task.value
        refreshTask = nil
        isRefreshing = false
    }

    private func performRefresh(_ reason: RefreshReason) async {
        guard let store else { return }
        let availability = availability
        EnsembleLogger.info("Shared playlists: refresh reason=\(reason.rawValue) availability=\(String(describing: availability))")
        if availability == .available {
            do {
                try await store.checkAccount()
                try await store.fetch()
            } catch {
                // The store keeps everything on a failed or partial fetch.
                EnsembleLogger.info("Shared playlists: refresh reason=\(reason.rawValue) failed: \(Self.describe(error)); keeping the saved copy")
            }
        }
        await reload()
    }

    private func reload() async {
        guard let store else { return }
        let started = epoch
        publish(await store.playlists(), readAt: started)
    }

    /// The one place a read reaches main-actor state: dropped when an account change
    /// came after the read began.
    private func publish(_ snapshots: [CloudPlaylistSnapshot], readAt readEpoch: Int) {
        guard readEpoch == epoch else { return }
        playlists = snapshots.compactMap(Self.summary)
        EnsembleLogger.info("Shared playlists: list shows \(playlists.count)")
    }

    /// Hides the old account's playlists at once, then shows the new account's.
    private func accountDidChange() async {
        epoch += 1
        playlists = []
        guard let store else { return }
        _ = try? await store.checkAccount()
        await refreshTask?.value
        await refresh(.account)
    }

    private static func summary(_ snapshot: CloudPlaylistSnapshot) -> CloudPlaylistSummary? {
        guard let id = CloudPlaylistRecord.playlistID(ofZone: snapshot.zoneName) else { return nil }
        return CloudPlaylistSummary(
            id: id,
            zoneName: snapshot.zoneName,
            title: snapshot.title,
            itemCount: snapshot.items.count,
            isReadOnly: !snapshot.isEditable,
            readOnlyReason: snapshot.readOnlyReason
        )
    }

    // MARK: - Edits

    /// Each command needs a connection and changes the list only after CloudKit confirms.
    /// The store refuses a playlist that can't be edited.
    public func create(title: String) async throws -> String {
        try await edit { try await $0.create(title: title) }
    }

    public func rename(zone: String, title: String) async throws {
        try await edit { try await $0.rename(zone: zone, title: title) }
    }

    public func add(_ items: [CloudPlaylistItem], to zone: String) async throws -> CloudPlaylistAddResult {
        try await edit { try await $0.add(items, to: zone) }
    }

    @discardableResult
    public func remove(_ recordNames: [String], from zone: String) async throws -> [String] {
        try await edit { try await $0.remove(recordNames, from: zone) }
    }

    /// Call only after the user confirmed.
    public func delete(zone: String) async throws {
        try await edit { try await $0.delete(zone: zone) }
    }

    /// Reads only; see `CloudPlaylistStore.resolveCreates`.
    public func resolveCreates() async throws -> [String: Int] {
        try await edit { try await $0.resolveCreates() }
    }

    public func finishCreate(zone: String) async throws {
        try await edit { try await $0.finishCreate(zone: zone) }
    }

    /// Never touches CloudKit.
    public func discardCreate(zone: String) async throws {
        try await edit { try await $0.discardCreate(zone: zone) }
    }

    /// Runs an edit, then republishes the list even when the edit failed part-way.
    private func edit<T>(_ work: (CloudPlaylistStore) async throws -> T) async throws -> T {
        guard availability == .available, let store else { throw CloudPlaylistServiceError.syncUnavailable }
        do {
            let result = try await work(store)
            await reload()
            return result
        } catch {
            await reload()
            throw error
        }
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? CKError { return "CKError \(error.code.rawValue)" }
        return String(describing: type(of: error))
    }
}
