import CloudKit
import EnsembleCloud
import Foundation
import Observation

public enum CloudPlaylistServiceError: Error, Equatable {
    /// iCloud Sync is off or CloudKit is unavailable; edits need a connection.
    case syncUnavailable
    /// The edit may or may not have happened: the account changed during it, or CloudKit gave
    /// no clear answer. The list was refreshed; show "couldn't confirm" and never retry
    /// automatically. Create, add and remove report the same notion as `.unknown` results.
    case couldNotConfirm
}

/// Shared Playlists' list state and commands. Owns the one `CloudPlaylistStore` and
/// fetches at the moments design section 4.1 names. iCloud is the truth and the device
/// files are a cache: the saved copy stays visible whatever the sync switch or the
/// network says, and only an authoritative answer from the store changes it.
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
        case launch, foreground, listOpened, playlistOpened, pullToRefresh, timer, account, unconfirmedEdit, debug
    }

    /// Screens whose visibility keeps the Mac's periodic fetch running.
    public enum Surface: Hashable, Sendable {
        case list, detail
    }

    /// Identify rows by `zoneName`. A row is read-only when `isNewerSchema` or `isSignedOut`.
    public private(set) var playlists: [CloudPlaylistSummary] = []
    /// The last published read was made while signed out of iCloud.
    public private(set) var isSignedOut = false
    public private(set) var isRefreshing = false

    public var availability: Availability {
        if store == nil || CloudSyncService.simulatesUnreachableCloudKit { return .unavailable }
        return syncSettings.isMasterSyncEnabled ? .available : .syncOff
    }

    public func isReadOnly(_ playlist: CloudPlaylistSummary) -> Bool { playlist.isNewerSchema || isSignedOut }

    /// Nil when the build lacks the CloudKit entitlement.
    private let store: CloudPlaylistStore?
    private let syncSettings: SyncSettingsManager
    private var refreshTask: Task<Void, Never>?
    /// The account generation of the last published read, passed into every edit.
    private var generation = 0
    private var retryAfter: Date?
    private var accountObserver: NSObjectProtocol?
    private var accountTask: Task<Void, Never>?
    private var hasStarted = false
    private var isActive = false
    private var visibleSurfaces: Set<Surface> = []
    private var pollTask: Task<Void, Never>?
    private static let pollInterval: Duration = .seconds(60)

    #if DEBUG
    /// Set when `ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY=1` (with automation mode) replaces CloudKit.
    @ObservationIgnored private(set) var memoryCloud: CloudPlaylistMemoryCloud?
    #endif

    public init(cloudSync: CloudSyncService, syncSettings: SyncSettingsManager) {
        self.syncSettings = syncSettings
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["ENSEMBLE_AUTOMATION_MODE"] == "1", environment["ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY"] == "1" {
            let cloud = CloudPlaylistMemoryCloud(user: Self.memoryUsers[0])
            memoryCloud = cloud
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SharedPlaylists-" + UUID().uuidString)
            store = cloud.makeStore(directory: folder, shouldProbeAccount: { await syncSettings.isMasterSyncEnabled })
            return
        }
        #endif
        guard cloudSync.isCloudKitEnabled else {
            store = nil
            return
        }
        let container = CKContainer(identifier: "iCloud.com.videogorl.ensemble")
        let shouldProbe: @Sendable () async -> Bool = { await syncSettings.isMasterSyncEnabled }
        #if DEBUG
        // Agent test runs keep their own cache, apart from the real account's playlists.
        if let session = ProcessInfo.processInfo.environment["ENSEMBLE_CLOUD_PLAYLIST_DEBUG_SESSION"].flatMap(UUID.init(uuidString:)) {
            store = CloudPlaylistStore(container: container, debugSession: session, shouldProbeAccount: shouldProbe)
            return
        }
        #endif
        store = CloudPlaylistStore(container: container, shouldProbeAccount: shouldProbe)
    }

    /// Shows the saved copy and follows account changes. Idempotent; never touches CloudKit.
    public func start() {
        guard !hasStarted, let store else { return }
        hasStarted = true
        accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { _ in
            store.accountDidChange()
        }
        accountTask = Task { [weak self] in
            for await event in store.accountEvents {
                guard let self else { return }
                await self.handle(event)
            }
        }
        Task { await reload() }
    }

    /// Hides the old account's rows at once; reloads and fetches once the new one settles.
    private func handle(_ event: CloudPlaylistAccountEvent) async {
        switch event {
        case .hidden:
            playlists = []
            isSignedOut = false
        case .settled:
            await refreshTask?.value
            await refresh(.account)
        }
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

    /// Fetches and republishes the list. A trigger that arrives during a fetch waits for it,
    /// and none starts a fetch before CloudKit's retry delay has passed. With sync off or
    /// CloudKit unreachable, only the saved copy is reloaded.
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
            if let retryAfter, retryAfter > Date() {
                EnsembleLogger.info("Shared playlists: refresh reason=\(reason.rawValue) waits for CloudKit's retry delay")
            } else {
                do {
                    try await store.checkAccount()
                    let summary = try await store.fetch()
                    EnsembleLogger.info(
                        "Shared playlists: fetch done reason=\(reason.rawValue) pages=\(summary.databasePages) "
                            + "zonesRead=\(summary.zonesRead) records=\(summary.recordsRead) stuck=\(summary.stuckZones)"
                    )
                    retryAfter = nil
                } catch {
                    // The store keeps everything on a failed or partial fetch.
                    if let seconds = (error as? CKError)?.retryAfterSeconds { retryAfter = Date().addingTimeInterval(seconds) }
                    EnsembleLogger.info("Shared playlists: refresh reason=\(reason.rawValue) failed: \(Self.describe(error)); keeping the saved copy")
                }
            }
        }
        await reload()
    }

    private func reload() async {
        guard let store else { return }
        publish(await store.summaries())
    }

    /// The one place a read reaches main-actor state: dropped when its account is no longer current.
    private func publish(_ read: CloudPlaylistRead<[CloudPlaylistSummary]>) {
        guard let store, store.isCurrent(generation: read.generation) else { return }
        generation = read.generation
        isSignedOut = read.isSignedOut
        playlists = read.value
        EnsembleLogger.info("Shared playlists: list shows \(playlists.count) signedOut=\(isSignedOut)")
    }

    /// One playlist's songs, read on demand. Nil when it isn't saved or the account changed.
    public func playlist(zone: String) async -> CloudPlaylistSnapshot? {
        guard let store else { return nil }
        let read = await store.playlist(zone: zone)
        return store.isCurrent(generation: read.generation) ? read.value : nil
    }

    // MARK: - Edits

    /// Each command needs a connection and changes the list only after CloudKit confirms.
    public func create(title: String) async throws -> CloudPlaylistCreateResult {
        try await edit { try await $0.create(title: title, generation: $1) }
    }

    public func rename(zone: String, title: String) async throws {
        try await edit(unclearIsUnconfirmed: true) { try await $0.rename(zone: zone, title: title, generation: $1) }
    }

    public func add(_ items: [CloudPlaylistItem], to zone: String) async throws -> CloudPlaylistAddResult {
        try await edit { try await $0.add(items, to: zone, generation: $1) }
    }

    public func remove(_ recordNames: [String], from zone: String) async throws -> CloudPlaylistRemoveResult {
        try await edit { try await $0.remove(recordNames, from: zone, generation: $1) }
    }

    /// Call only after the user confirmed.
    public func delete(zone: String) async throws {
        try await edit(unclearIsUnconfirmed: true) { try await $0.delete(zone: zone, generation: $1) }
    }

    /// Runs an edit against the last published read's account, then republishes the list
    /// even when the edit failed part-way. A result from an account that is no longer current
    /// is dropped, so its IDs are never published.
    private func edit<T>(unclearIsUnconfirmed: Bool = false, _ work: (CloudPlaylistStore, Int) async throws -> T) async throws -> T {
        guard availability == .available, let store else { throw CloudPlaylistServiceError.syncUnavailable }
        let used = generation
        do {
            let result = try await work(store, used)
            guard store.isCurrent(generation: used) else { throw CloudPlaylistStoreError.accountChanged }
            await reload()
            return result
        } catch {
            guard Self.isUnconfirmed(error, unclearIsUnconfirmed: unclearIsUnconfirmed) else {
                await reload()
                throw error
            }
            await refresh(.unconfirmedEdit)
            throw CloudPlaylistServiceError.couldNotConfirm
        }
    }

    /// An account change may hide a success. For rename and delete, any error that isn't a
    /// local refusal or a known rejection leaves the outcome unclear too.
    private static func isUnconfirmed(_ error: Error, unclearIsUnconfirmed: Bool) -> Bool {
        if error as? CloudPlaylistStoreError == .accountChanged { return true }
        guard unclearIsUnconfirmed else { return false }
        switch error {
        case CloudPlaylistStoreError.notAPlaylistZone, CloudPlaylistStoreError.notEditable,
             CloudPlaylistStoreError.playlistMissing, CloudPlaylistStoreError.accountNotSettled,
             CloudPlaylistServiceError.syncUnavailable:
            return false
        case let error as CKError:
            return ![.invalidArguments, .permissionFailure, .quotaExceeded, .limitExceeded].contains(error.code)
        default:
            return true
        }
    }

    #if DEBUG
    static let memoryUsers = ["user-a", "user-b"]

    /// Adds a playlist of `count` songs named "<songPrefix> Song n" to a memory-cloud user, then fetches.
    func seedMemoryCloud(user: String, title: String, songPrefix: String, count: Int) async {
        guard let memoryCloud else { return }
        let items = (1...max(1, min(count, 500))).map {
            CloudPlaylistItem(addedAt: Date(), title: "\(songPrefix) Song \($0)", artist: "\(songPrefix) Artist", album: "\(songPrefix) Album",
                              trackNumber: $0, discNumber: 1, durationMs: Int64(180_000 + $0))
        }
        await memoryCloud.seed(user: user, title: title, items: items)
        await refresh(.debug)
    }

    /// Switches the memory cloud's signed-in user; the store reports the account change as it would a real one.
    func switchMemoryCloudUser(_ user: String) async {
        await memoryCloud?.switchUser(user)
    }

    /// Settles the account and publishes, so the debug route can edit before any fetch.
    func settleAccount() async throws -> Bool {
        guard let store else { return false }
        let visible = try await store.checkAccount()
        await reload()
        return visible
    }
    #endif

    private static func describe(_ error: Error) -> String {
        if let error = error as? CKError { return "CKError \(error.code.rawValue)" }
        return String(describing: type(of: error))
    }
}
