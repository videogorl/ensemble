import CloudKit
import EnsembleCloud
import EnsembleDomain
import Foundation
import Observation

public enum CloudPlaylistServiceError: Error, Equatable {
    /// The main iCloud Sync switch is off. Edits and joining need it on.
    case syncOff
    /// No CloudKit entitlement, or the Debug "unreachable" option.
    case cloudUnavailable
    /// Signed out of iCloud: the last confirmed copy is readable but nothing can change.
    case signedOut
    /// The edit may or may not have happened: the account changed during it, or CloudKit gave
    /// no clear answer. A refresh was requested; show "couldn't confirm" and never retry
    /// automatically. Create, add and remove report the same notion as `.unknown` results.
    case couldNotConfirm
}

/// What joining a share link came to. One case per row of the design's Accept table (section 7.2), so the
/// app can show each row's message. Nothing here carries the link, names or emails.
public enum CloudPlaylistJoinOutcome: Equatable, Sendable {
    /// Joined: open this playlist. Also when the first read after joining failed and it is still loading.
    case joined(CloudPlaylistID, generation: Int)
    /// The user opened their own link: open their playlist, nothing was accepted.
    case alreadyOwner(CloudPlaylistID, generation: Int)
    case notASharedPlaylist
    case syncOff
    case cloudUnavailable
    case signedOut
    /// Offline, throttled or a service error: opening the link again can work.
    case retryable
    /// A definite rejection, such as a share since removed.
    case noLongerShared
    /// The account changed during the join. The outcome is unclear and a refresh was requested.
    case accountChanged

    var logName: String {
        switch self {
        case .joined: "joined"
        case .alreadyOwner: "alreadyOwner"
        case .notASharedPlaylist: "notASharedPlaylist"
        case .syncOff: "syncOff"
        case .cloudUnavailable: "cloudUnavailable"
        case .signedOut: "signedOut"
        case .retryable: "retryable"
        case .noLongerShared: "noLongerShared"
        case .accountChanged: "accountChanged"
        }
    }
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
        /// A CloudKit push for the private or shared database.
        case push
        /// A share was created, changed, stopped or left, or a save was refused for access.
        case shareChanged
    }

    /// Screens whose visibility keeps the Mac's periodic fetch running.
    public enum Surface: Hashable, Sendable {
        case list, detail
    }

    private struct VisibleSurface: Hashable {
        let surface: Surface
        let id: UUID?
    }

    public var playlists: [CloudPlaylistSummary] { visibleList?.value ?? [] }
    public var isSignedOut: Bool { visibleList?.isSignedOut ?? false }
    /// Capture with the rows or when presenting Create. Pass it back with the action.
    public var generation: Int? { visibleList?.generation }
    public func isCurrent(generation: Int) -> Bool { store?.isCurrent(generation: generation) == true }
    public func account(generation: Int) -> String? { store?.account(generation: generation) }

    public var isRefreshing: Bool { refreshTask != nil }
    public private(set) var lastRefreshReadCloud = false
    /// Advances each time the saved copy is reread. An open page reloads on it, because another
    /// device can change a playlist's songs without changing its title or count.
    public private(set) var revision = 0

    public var availability: Availability {
        if store == nil || CloudSyncService.simulatesUnreachableCloudKit { return .unavailable }
        return syncSettings.isMasterSyncEnabled ? .available : .syncOff
    }

    /// A joined playlist this account may only view. It is not an Add target and every edit of it is refused.
    public func isViewOnly(_ id: CloudPlaylistID) -> Bool { playlists.first { $0.id == id }?.access == .view }

    public func isReadOnly(_ playlist: CloudPlaylistSummary) -> Bool { playlist.isNewerSchema || isSignedOut }

    /// Why edits are off right now, for the explanation next to a disabled control; nil when they are on.
    /// Pass a playlist's ID to include its own read-only state.
    public func editBlockedReason(forPlaylist id: CloudPlaylistID? = nil) -> String? {
        let playlist = id.flatMap { id in playlists.first { $0.id == id } }
        switch availability {
        case .syncOff: return "Turn on iCloud Sync to edit Shared Playlists."
        case .unavailable: return "Shared Playlists can’t be edited without iCloud."
        case .available: break
        }
        if isSignedOut { return "Sign in to iCloud to edit Shared Playlists." }
        if playlist?.isNewerSchema == true { return "Update Ensemble to edit this Shared Playlist." }
        if let id, isViewOnly(id) { return Self.viewOnlyMessage }
        return nil
    }

    public var unreadableReason: String? {
        switch availability {
        case .syncOff: return "Turn on iCloud Sync to open Shared Playlists."
        case .unavailable: return "Shared Playlists need iCloud and a connection."
        case .available: return isSignedOut ? "Sign in to iCloud to open Shared Playlists." : nil
        }
    }

    /// The Shared Playlists shown now as display rows. Take them together with `generation`.
    public var playlistRows: [Playlist] {
        let personal = shownPersonal
        return playlists.compactMap { Playlist(cloudPlaylist: $0, personal: personal[$0.id.playlistRowID]) }
    }

    public struct PersonalTarget: Equatable, Sendable {
        let id: CloudPlaylistID
        let account: String
    }

    public func personalTarget(_ id: CloudPlaylistID) -> PersonalTarget? {
        generation.flatMap { personalTarget(id, generation: $0) }
    }

    func personalTarget(_ id: CloudPlaylistID, generation: Int) -> PersonalTarget? {
        guard editBlockedReason() == nil, playlists.contains(where: { $0.id == id }),
            let account = account(generation: generation)
        else { return nil }
        return PersonalTarget(id: id, account: account)
    }

    private var personal: (generation: Int, entries: [String: SharedPlaylistPersonalEntry])?

    private var shownPersonal: [String: SharedPlaylistPersonalEntry] {
        guard let personal, personal.generation == generation else { return [:] }
        return personal.entries
    }

    func rating(_ id: CloudPlaylistID) -> MediaRating {
        MediaRating(rating: shownPersonal[id.playlistRowID]?.rating ?? 0)
    }

    func setRating(_ rating: MediaRating, for target: PersonalTarget) async -> Bool {
        await updatePersonal(SharedPlaylistPersonalEntry(rating: rating.storedRating, ratedAt: Date()), for: target)
    }

    func recordPlayed(_ target: PersonalTarget) {
        Task { await updatePersonal(SharedPlaylistPersonalEntry(lastPlayed: Date()), for: target) }
    }

    private func updatePersonal(_ entry: SharedPlaylistPersonalEntry, for target: PersonalTarget) async -> Bool {
        guard editBlockedReason() == nil, let cloudSync, let generation,
            account(generation: generation) == target.account
        else { return false }
        let change = [target.id.playlistRowID: entry]
        adoptPersonal(change, generation: generation)
        guard await cloudSync.settingsStore.mergeSharedPlaylistPersonal(change, for: target.account) else {
            if personal?.generation == generation { personal = nil }
            await reloadPersonal()
            return false
        }
        return true
    }

    private func adoptPersonal(_ entries: [String: SharedPlaylistPersonalEntry], generation: Int) {
        let current = personal?.generation == generation ? personal?.entries ?? [:] : [:]
        personal = (generation, SharedPlaylistPersonalEntry.merged(current, entries))
    }

    private func reloadPersonal() async {
        guard let store, let cloudSync else { return }
        let generation = store.accountGeneration
        var entries: [String: SharedPlaylistPersonalEntry]?
        if let account = store.account(generation: generation) {
            entries = await cloudSync.settingsStore.sharedPlaylistPersonal(for: account)
        }
        guard store.isCurrent(generation: generation) else { return }
        guard let entries else {
            if personal?.generation == generation { personal = nil }
            return
        }
        adoptPersonal(entries, generation: generation)
    }

    static let viewOnlyMessage = "You can view this Shared Playlist but not change it."

    /// The playlist and generation an edit action was built for.
    public struct EditTarget: Equatable, Sendable {
        public let id: CloudPlaylistID
        public let title: String
        public let generation: Int
    }

    /// Nil when the playlist isn't in the list shown now or its edits are off.
    public func editTarget(id: CloudPlaylistID) -> EditTarget? {
        guard let generation, let summary = playlists.first(where: { $0.id == id }),
              editBlockedReason(forPlaylist: id) == nil else { return nil }
        return EditTarget(id: id, title: summary.title ?? "Shared Playlist", generation: generation)
    }

    /// Nil when the build lacks the CloudKit entitlement.
    private let store: CloudPlaylistStore?
    private let syncSettings: SyncSettingsManager
    private let cloudSync: CloudSyncService?
    private var list: CloudPlaylistRead<[CloudPlaylistSummary]>?
    private var canPublishCache = false
    private var hiddenGeneration: Int?
    private var storeCommitRevision: Int?
    private var visibleList: CloudPlaylistRead<[CloudPlaylistSummary]>? {
        guard canPublishCache || availability != .available, let list,
              store?.isCurrent(generation: list.generation) == true else { return nil }
        return list
    }
    /// Called with the cached title of a joined playlist that stopped being shared with this account.
    public var onNoLongerShared: (@MainActor (String) -> Void)?
    public var onSavedCopyChanged: (@MainActor () -> Void)?
    /// Joined playlists this device is leaving, so their disappearance isn't announced as a loss.
    private var leaving: Set<CloudPlaylistID> = []
    private var refreshTask: Task<Void, Never>?
    private var pass: (generation: Int, fetching: Bool)?
    private var followUp: RefreshReason?
    private var retryAfter: Date?
    private var accountObserver: NSObjectProtocol?
    private var accountTask: Task<Void, Never>?
    private var hasStarted = false
    private var isActive = false
    private var visibleSurfaces: Set<VisibleSurface> = []
    private var pollTask: Task<Void, Never>?
    private static let pollInterval: Duration = .seconds(60)

    #if DEBUG
    /// Set when `ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY=1` (with automation mode) replaces CloudKit.
    @ObservationIgnored private(set) var memoryCloud: CloudPlaylistMemoryCloud?
    public internal(set) var automationSeededTrackIDs: [String] = []
    #endif

    static let containerIdentifier = "iCloud.com.videogorl.ensemble"

    public convenience init(cloudSync: CloudSyncService, syncSettings: SyncSettingsManager) {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["ENSEMBLE_AUTOMATION_MODE"] == "1", environment["ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY"] == "1" {
            let cloud = CloudPlaylistMemoryCloud(
                user: environment["ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_USER"] ?? Self.memoryUsers[0],
                startsHeld: environment["ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_HOLD"] == "1"
            )
            let folder = environment["ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_FOLDER"].map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.temporaryDirectory.appendingPathComponent("SharedPlaylists-" + UUID().uuidString)
            self.init(store: cloud.makeStore(directory: folder, isSyncAllowed: { await syncSettings.isMasterSyncEnabled }),
                syncSettings: syncSettings, cloudSync: cloudSync)
            memoryCloud = cloud
            return
        }
        #endif
        guard cloudSync.isCloudKitEnabled else {
            self.init(store: nil, syncSettings: syncSettings, cloudSync: cloudSync)
            return
        }
        let container = CKContainer(identifier: Self.containerIdentifier)
        let isSyncAllowed: @Sendable () async -> Bool = {
            guard !CloudSyncService.simulatesUnreachableCloudKit else { return false }
            return await syncSettings.isMasterSyncEnabled
        }
        #if DEBUG
        // Agent test runs keep their own cache, apart from the real account's playlists.
        if let session = ProcessInfo.processInfo.environment["ENSEMBLE_CLOUD_PLAYLIST_DEBUG_SESSION"].flatMap(UUID.init(uuidString:)) {
            self.init(store: CloudPlaylistStore(container: container, debugSession: session, isSyncAllowed: isSyncAllowed),
                syncSettings: syncSettings, cloudSync: cloudSync)
            return
        }
        #endif
        self.init(
            store: CloudPlaylistStore(container: container, isSyncAllowed: isSyncAllowed), syncSettings: syncSettings,
            cloudSync: cloudSync)
    }

    init(store: CloudPlaylistStore?, syncSettings: SyncSettingsManager, cloudSync: CloudSyncService? = nil) {
        self.store = store
        self.syncSettings = syncSettings
        self.cloudSync = cloudSync
    }

    /// Stages the saved copy and follows account changes. Initial publication waits for the launch probe.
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
        if let cloudSync {
            Task { [weak self] in
                await cloudSync.settingsStore.setPlaylistAccount { store.account(generation: store.accountGeneration) }
                await cloudSync.setSharedPlaylistPersonalChangeHandler { await self?.reloadPersonal() }
                await self?.reloadPersonal()
            }
        }
        Task { await reload() }
    }

    private func handle(_ event: CloudPlaylistAccountEvent) async {
        switch event {
        case let .hidden(generation):
            if let list, list.generation <= generation { self.list = nil }
            if let personal, personal.generation <= generation { self.personal = nil }
            guard store?.isCurrent(generation: generation) == true else { return }
            hiddenGeneration = generation
            requestRefresh(.account, afterAccountChange: generation)
        case let .settled(generation):
            if let list, list.generation < generation { self.list = nil }
            guard store?.isCurrent(generation: generation) == true else { return }
            allowCachePublication()
            // The pass that owns the probe also owns the fetch. Reload the cache independently.
            await reload()
            await reloadPersonal()
            await cloudSync?.settingsStore.resendPending()
        }
    }

    // MARK: - Lifecycle

    /// Whether the app is in front. The periodic fetch runs only then.
    public func setActive(_ active: Bool) {
        isActive = active
        updatePolling()
    }

    /// Pass the same ID on appearance and disappearance for each screen instance.
    public func setSurface(_ surface: Surface, visible: Bool, id: UUID? = nil) {
        let key = VisibleSurface(surface: surface, id: id)
        if visible { visibleSurfaces.insert(key) } else { visibleSurfaces.remove(key) }
        updatePolling()
    }

    /// Pushes are not a promise: an owner's iPhone missed a participant's change for minutes, and the Mac's
    /// arrive late. So a visible list or page also fetches on a timer.
    private func updatePolling() {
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
    }

    // MARK: - Fetch

    public func refresh(_ reason: RefreshReason) async {
        await requestRefresh(reason)?.value
    }

    /// Starts or joins a service-owned refresh without holding up the caller.
    public func scheduleRefresh(_ reason: RefreshReason) {
        requestRefresh(reason)
    }

    @discardableResult
    private func requestRefresh(_ reason: RefreshReason, afterAccountChange generation: Int? = nil) -> Task<Void, Never>? {
        guard let store else { return nil }
        if let refreshTask {
            if let generation, let pass, generation != pass.generation {
                followUp = .account
            } else if Self.refetchesWhenJoined.contains(reason), followUp == nil,
                      pass?.fetching == true || Self.waitsForBackoff.contains(reason) && isBackingOff {
                // The current pass can miss this change, especially if it could not fetch during backoff.
                followUp = reason
            }
            return refreshTask
        }
        let task = Task {
            var next: RefreshReason? = reason
            while let reason = next {
                if Self.waitsForBackoff.contains(reason) {
                    while availability == .available, let retryAfter, retryAfter > Date() {
                        do { try await Task.sleep(for: .seconds(max(0, retryAfter.timeIntervalSinceNow))) }
                        catch { break }
                    }
                }
                guard !Task.isCancelled else { break }
                followUp = nil
                let generation = store.accountGeneration
                pass = (generation, false)
                await performRefresh(reason, store: store, generation: generation)
                next = followUp
            }
            pass = nil
            refreshTask = nil
        }
        refreshTask = task
        return task
    }

    private static let refetchesWhenJoined: Set<RefreshReason> = [.unconfirmedEdit, .push, .shareChanged]

    private static let waitsForBackoff: Set<RefreshReason> = [.push, .shareChanged]

    private var isBackingOff: Bool { retryAfter.map { $0 > Date() } ?? false }
    private var canRequest: Bool { availability == .available && !isBackingOff }

    private func performRefresh(_ reason: RefreshReason, store: CloudPlaylistStore, generation: Int) async {
        lastRefreshReadCloud = false
        EnsembleLogger.info("Shared playlists: refresh reason=\(reason.rawValue) availability=\(String(describing: availability))")
        guard canRequest else {
            await reload()
            return
        }
        do {
            try await store.checkAccount(generation: generation)
            if let cloudSync, store.account(generation: generation) != nil,
                await !cloudSync.settingsStore.isAccountConfirmed
            {
                Task { await cloudSync.refresh(force: true) }
            }
            allowCachePublication()
            await reload()
            guard canRequest, visibleList != nil, !isSignedOut else { return }
            pass?.fetching = true
            let summary = try await store.fetch()
            lastRefreshReadCloud = summary.stuckZones == 0
            EnsembleLogger.info(
                "Shared playlists: fetch done reason=\(reason.rawValue) pages=\(summary.databasePages) "
                    + "zonesRead=\(summary.zonesRead) records=\(summary.recordsRead) stuck=\(summary.stuckZones)"
            )
        } catch {
            recordRetryDelay(error)
            if Self.allowsOfflineCache(error) { allowCachePublication() }
            EnsembleLogger.info("Shared playlists: refresh reason=\(reason.rawValue) failed: \(Self.describe(error))")
        }
        await reload()
    }

    private func recordRetryDelay(_ error: Error) {
        guard let seconds = (error as? CKError)?.retryAfterSeconds, seconds.isFinite, seconds > 0 else { return }
        retryAfter = max(retryAfter ?? .distantPast, Date().addingTimeInterval(seconds))
    }

    private func allowCachePublication() {
        if !canPublishCache { EnsembleLogger.info("Shared playlists: launch account check completed") }
        canPublishCache = true
    }

    private static func allowsOfflineCache(_ error: Error) -> Bool {
        guard let code = (error as? CKError)?.code else { return false }
        return [.networkUnavailable, .networkFailure, .serviceUnavailable, .serverResponseLost].contains(code)
    }

    private func reload() async {
        guard let store else { return }
        let read = await store.summaries()
        let commitRevision = await store.commitRevision
        guard read.generation != hiddenGeneration, store.isCurrent(generation: read.generation) else { return }
        let before = visibleList
        list = read
        if before?.generation != read.generation || before?.value != read.value || storeCommitRevision != commitRevision
        {
            onSavedCopyChanged?()
        }
        storeCommitRevision = commitRevision
        // Within one account generation a row only leaves on authoritative evidence. A joined one that
        // did, and that this device didn't just leave, was unshared, removed or deleted by its owner.
        if let before, before.generation == read.generation {
            let remaining = Set(read.value.map(\.id))
            for gone in before.value where !gone.id.isOwned && !remaining.contains(gone.id) && !leaving.contains(gone.id) {
                onNoLongerShared?(gone.title ?? "Shared Playlist")
            }
        }
        revision += 1
        if visibleList != nil {
            EnsembleLogger.info("Shared playlists: list shows \(read.value.count) signedOut=\(read.isSignedOut)")
        }
    }

    /// One playlist's songs and the generation to pass back with actions on this detail.
    public func playlist(id: CloudPlaylistID) async -> (snapshot: CloudPlaylistSnapshot, generation: Int)? {
        guard let store, let generation else { return nil }
        let read = await store.playlist(id: id)
        guard read.generation == generation, store.isCurrent(generation: generation), let snapshot = read.value else { return nil }
        return (snapshot, generation)
    }

    public func isRemoved(_ id: CloudPlaylistID) async -> Bool {
        guard let store, let generation else { return false }
        let read = await store.isRemoved(id)
        return read.generation == generation && store.isCurrent(generation: generation) && read.value
    }

    // MARK: - Edits

    /// Each command needs a connection and changes the list only after CloudKit confirms.
    public func create(title: String, generation: Int) async throws -> CloudPlaylistCreateResult {
        let result = try await edit(generation: generation) { try await $0.create(title: title, generation: generation) }
        if result == .unknown { await refresh(.unconfirmedEdit) }
        return result
    }

    public func editDetails(id: CloudPlaylistID, _ details: PlaylistDetailsEdit, generation: Int) async throws {
        try await edit(generation: generation, unclearIsUnconfirmed: true) {
            try await $0.editDetails(id: id, details, generation: generation)
        }
    }

    public func add(
        _ items: [CloudPlaylistItem], to id: CloudPlaylistID, generation: Int, keepsAddedAt: Bool = false
    ) async throws -> CloudPlaylistAddResult {
        let result = try await edit(generation: generation) {
            try await $0.add(items, to: id, generation: generation, keepsAddedAt: keepsAddedAt)
        }
        if result.accessDenied { scheduleRefresh(.shareChanged) }
        return result
    }

    public func remove(_ recordNames: [String], from id: CloudPlaylistID, generation: Int) async throws -> CloudPlaylistRemoveResult {
        try await edit(generation: generation) { try await $0.remove(recordNames, from: id, generation: generation) }
    }

    public func reorder(_ order: [String], in id: CloudPlaylistID, generation: Int) async throws {
        try await edit(generation: generation, unclearIsUnconfirmed: true) {
            try await $0.reorder(order, in: id, generation: generation)
        }
    }

    /// Owner only. Call only after the user confirmed.
    public func delete(id: CloudPlaylistID, generation: Int) async throws {
        try await edit(generation: generation, unclearIsUnconfirmed: true) { try await $0.delete(id: id, generation: generation) }
    }

    // MARK: - Sharing

    /// Owner only: the zone's share, created if there is none, for the system sharing UI.
    public func prepareShare(
        _ id: CloudPlaylistID, thumbnail: CloudPlaylistShareThumbnail, generation: Int
    ) async throws -> CKShare {
        try await edit(generation: generation, unclearIsUnconfirmed: true) {
            try await $0.prepareShare(id, thumbnail: thumbnail, generation: generation)
        }
    }

    /// Joins the playlist an accepted share link names. The app delegates call this with the metadata
    /// they receive, on a cold launch too: it waits for this service's own account check to settle, then
    /// joins under that generation. It logs nothing from the metadata.
    public func join(_ metadata: CKShare.Metadata) async -> CloudPlaylistJoinOutcome {
        await join { store, generation in try await store.accept(metadata, generation: generation) }
    }

    public func invitations(for urls: [URL], generation: Int?) async -> [URL: SharedPlaylistInvitation?] {
        guard availability == .available, let store, let generation, isCurrent(generation: generation),
            !urls.isEmpty, !Task.isCancelled
        else { return [:] }
        let operation = CKFetchShareMetadataOperation(shareURLs: urls)
        operation.shouldFetchRootRecord = true
        operation.rootRecordDesiredKeys = CloudPlaylistStore.rootValidationKeys
        operation.configuration.timeoutIntervalForResource = Self.invitationTimeout
        let found = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                var found: [URL: SharedPlaylistInvitation?] = [:]
                operation.perShareMetadataResultBlock = { url, result in
                    guard case let .success(metadata) = result else { return }
                    let invitation =
                        metadata.rootRecord == nil
                        ? nil
                        : store.playlistID(sharedBy: metadata).flatMap {
                            SharedPlaylistInvitation(url: url, playlistID: $0, metadata: metadata)
                        }
                    found.updateValue(invitation, forKey: url)
                }
                operation.fetchShareMetadataResultBlock = { _ in continuation.resume(returning: found) }
                CKContainer(identifier: Self.containerIdentifier).add(operation)
            }
        } onCancel: {
            operation.cancel()
        }
        guard !Task.isCancelled, isCurrent(generation: generation) else { return [:] }
        return found
    }

    private static let invitationTimeout: TimeInterval = 30

    /// `CKShare.Metadata` can't be built offline, so tests supply the store call.
    func join(_ accepting: (CloudPlaylistStore, Int) async throws -> CloudPlaylistID) async -> CloudPlaylistJoinOutcome {
        let outcome = await joinOutcome(accepting)
        EnsembleLogger.info("Shared playlists: join outcome=\(outcome.logName)")
        return outcome
    }

    private func joinOutcome(_ accepting: (CloudPlaylistStore, Int) async throws -> CloudPlaylistID) async -> CloudPlaylistJoinOutcome {
        switch availability {
        case .syncOff: return .syncOff
        case .unavailable: return .cloudUnavailable
        case .available: break
        }
        guard let store else { return .cloudUnavailable }
        let calledAt = store.accountGeneration
        let settled = generation
        start()
        // Only the first settlement can finish a join delivered during an unresolved launch.
        if settled == nil { await refresh(.launch) }
        let current = store.accountGeneration
        guard current == calledAt || (settled == nil && current == calledAt + 1 && generation == current) else {
            return .accountChanged
        }
        guard let generation = settled ?? generation, generation == current else { return .retryable }
        if isSignedOut { return .signedOut }
        do {
            let id = try await accepting(store, generation)
            await reload()
            guard isCurrent(generation: generation) else { throw CloudPlaylistStoreError.accountChanged }
            if !id.isOwned, !playlists.contains(where: { $0.id == id }) { scheduleRefresh(.shareChanged) }
            return id.isOwned ? .alreadyOwner(id, generation: generation) : .joined(id, generation: generation)
        } catch {
            recordRetryDelay(error)
            await reload()
            if !store.isCurrent(generation: generation) || error as? CloudPlaylistStoreError == .accountChanged {
                await refresh(.unconfirmedEdit)
                return .accountChanged
            }
            return Self.joinOutcome(for: error, signedOut: isSignedOut)
        }
    }

    private static func joinOutcome(for error: Error, signedOut: Bool) -> CloudPlaylistJoinOutcome {
        switch error {
        case CloudPlaylistStoreError.notAPlaylistZone: return .notASharedPlaylist
        case CloudPlaylistStoreError.syncUnavailable: return .syncOff
        case CloudPlaylistStoreError.accountNotSettled: return signedOut ? .signedOut : .retryable
        case CloudPlaylistStoreError.playlistMissing: return .noLongerShared
        case let error as CKError:
            switch error.code {
            case .unknownItem, .permissionFailure, .invalidArguments: return .noLongerShared
            case .missingEntitlement, .badContainer: return .cloudUnavailable
            default: return .retryable
            }
        default: return .retryable
        }
    }

    /// Participant only. Call only after the user confirmed.
    public func leave(_ id: CloudPlaylistID, generation: Int) async throws {
        leaving.insert(id)
        defer { leaving.remove(id) }
        try await edit(generation: generation, unclearIsUnconfirmed: true) { try await $0.leave(id, generation: generation) }
    }

    private func edit<T>(
        generation: Int, unclearIsUnconfirmed: Bool = false, _ work: (CloudPlaylistStore) async throws -> T
    ) async throws -> T {
        switch availability {
        case .syncOff: throw CloudPlaylistServiceError.syncOff
        case .unavailable: throw CloudPlaylistServiceError.cloudUnavailable
        case .available: break
        }
        guard let store else { throw CloudPlaylistServiceError.cloudUnavailable }
        if isSignedOut { throw CloudPlaylistServiceError.signedOut }
        let outcome: Result<T, Error>
        do {
            guard store.isCurrent(generation: generation) else { throw CloudPlaylistStoreError.accountChanged }
            guard generation == self.generation else { throw CloudPlaylistStoreError.accountNotSettled }
            outcome = .success(try await work(store))
        } catch {
            recordRetryDelay(error)
            // The share may have changed under this edit; the next pass reads the access again.
            if (error as? CKError)?.code == .permissionFailure { scheduleRefresh(.shareChanged) }
            outcome = .failure(error)
        }
        await reload()
        if !store.isCurrent(generation: generation) {
            await refresh(.unconfirmedEdit)
            throw CloudPlaylistServiceError.couldNotConfirm
        }
        if case .failure(CloudPlaylistStoreError.syncUnavailable) = outcome { throw CloudPlaylistServiceError.syncOff }
        if case let .failure(error) = outcome, Self.isUnconfirmed(error, unclearIsUnconfirmed: unclearIsUnconfirmed) {
            await refresh(.unconfirmedEdit)
            throw CloudPlaylistServiceError.couldNotConfirm
        }
        return try outcome.get()
    }

    /// An account change may hide a success. For rename and delete, any error that isn't a
    /// local refusal or a known rejection leaves the outcome unclear too.
    private static func isUnconfirmed(_ error: Error, unclearIsUnconfirmed: Bool) -> Bool {
        if error as? CloudPlaylistStoreError == .accountChanged { return true }
        guard unclearIsUnconfirmed else { return false }
        switch error {
        case CloudPlaylistStoreError.notAPlaylistZone, CloudPlaylistStoreError.notEditable, CloudPlaylistStoreError.viewOnly,
             CloudPlaylistStoreError.playlistMissing, CloudPlaylistStoreError.accountNotSettled:
            return false
        case let error as CKError:
            return ![.invalidArguments, .permissionFailure, .quotaExceeded, .limitExceeded, .serverRecordChanged].contains(error.code)
        default:
            return true
        }
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? CKError { return "CKError \(error.code.rawValue)" }
        return String(describing: type(of: error))
    }
}
