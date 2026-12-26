import CloudKit
import EnsembleCloud
import EnsembleDomain
import EnsemblePersistence
import Foundation
import os
#if os(macOS)
import Security
#endif

/// EnsembleCore's adapter for the `EnsembleSettings` CloudKit zone: profile,
/// hidden media and the synced settings, plus the transport state Settings shows.
public actor CloudSyncService {
    public enum ProfileTransportState: Equatable {
        case unknown
        case available
        case notAuthenticated
        case networkUnavailable
        case quotaExceeded
        case rateLimited
        case unavailable
        case error
    }

    // MARK: - State

    /// The `EnsembleSettings` zone. Without the container entitlement it is a
    /// disabled store that never touches CloudKit.
    public nonisolated let settingsStore: SettingsCloudStore
    /// False when the build lacks the CloudKit container entitlement.
    public nonisolated let isCloudKitEnabled: Bool
    /// The `EnsembleListening` zone's sync; nil without the entitlement or a listening log. Nil
    /// means nothing touches that zone.
    public nonisolated let listeningSync: ListeningSyncService?

    private var profileTransportState: ProfileTransportState = .unknown
    private var fetchTask: Task<Bool, Never>?
    private var lastSuccessfulFetch: Date?
    private var lastFailedFetch: Date?
    /// One refresh pass (launch, foreground, manual) reads several records; fetch once for them.
    private static let fetchReuseInterval: TimeInterval = 5
    private static let failureReuseInterval: TimeInterval = 2
    private let fetchChanges: @Sendable () async throws -> Void
    private var accountObserver: NSObjectProtocol?

    public var onRemoteProfileChanged: (@Sendable (UserProfile, Data?) async -> Void)?
    public var onRemoteHiddenMediaChanged: (@Sendable ([HiddenMediaMutation]) async -> Void)?
    public var onRemoteSettingChanged: (@Sendable (String, String) async -> Void)?
    var onSharedPlaylistPersonalChanged: (@Sendable () async -> Void)?
    /// Called for a CloudKit push on the private or shared database, for Shared Playlists.
    public var onDatabaseNotification: (@Sendable () async -> Void)?

    // MARK: - Initialization

    public init(
        containerIdentifier: String = "iCloud.com.videogorl.ensemble",
        isCloudKitAvailable: Bool? = nil,
        directory: URL = SettingsCloudStore.defaultDirectory,
        listeningHistory: ListeningHistoryRepositoryProtocol? = nil,
        fetchChanges: (@Sendable () async throws -> Void)? = nil
    ) {
        let isAvailable = isCloudKitAvailable ?? Self.hasContainerEntitlement(containerIdentifier)
        isCloudKitEnabled = isAvailable
        let settings = SettingsCloudStore(
            containerIdentifier: containerIdentifier,
            directory: directory,
            isEnabled: isAvailable && fetchChanges == nil
        )
        settingsStore = settings
        self.fetchChanges = fetchChanges ?? { try await settings.fetchChanges() }
        // Without a readable author id (Keychain locked before first unlock) listening sync stays
        // off for this launch rather than making a second id.
        listeningSync = listeningHistory.flatMap { history in
            guard isAvailable, let deviceID = ListeningSyncService.deviceID() else { return nil }
            return ListeningSyncService(
                store: ListeningCloudStore(deviceID: deviceID, host: settings, directory: directory),
                repository: history,
                deviceID: deviceID
            )
        }
        if !isAvailable {
            profileTransportState = .unavailable
            EnsembleLogger.error(
                "CloudKit disabled because the app lacks the \(containerIdentifier) container entitlement"
            )
        }
    }

    public func setRemoteChangeHandler(_ handler: @escaping @Sendable (UserProfile, Data?) async -> Void) {
        onRemoteProfileChanged = handler
    }

    public func setHiddenMediaChangeHandler(
        _ handler: @escaping @Sendable ([HiddenMediaMutation]) async -> Void
    ) {
        onRemoteHiddenMediaChanged = handler
    }

    public func setSettingChangeHandler(_ handler: @escaping @Sendable (String, String) async -> Void) {
        onRemoteSettingChanged = handler
    }

    func setSharedPlaylistPersonalChangeHandler(_ handler: @escaping @Sendable () async -> Void) {
        onSharedPlaylistPersonalChanged = handler
    }

    public func setDatabaseNotificationHandler(_ handler: @escaping @Sendable () async -> Void) {
        onDatabaseNotification = handler
    }

    private enum Startup { case idle, wiring, started }
    private nonisolated let startup = OSAllocatedUnfairLock(initialState: Startup.idle)
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    /// Called synchronously before the handlers are wired asynchronously and `start()` follows:
    /// until `start()` returns, fetches wait, so nothing can start the engine without the handlers.
    public nonisolated func beginWiring() {
        startup.withLock { if $0 == .idle { $0 = .wiring } }
    }

    private func waitForStart() async {
        guard startup.withLock({ $0 == .wiring }) else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    /// Starts the sync engine and routes its remote changes to the handlers.
    public func start() async {
        defer {
            startup.withLock { $0 = .started }
            startWaiters.forEach { $0.resume() }
            startWaiters = []
        }
        guard isCloudKitEnabled, !Self.simulatesUnreachableCloudKit else { return }
        await settingsStore.setChangeHandler { [weak self] names in
            await self?.routeRemoteChanges(names)
        }
        if accountObserver == nil {
            accountObserver = NotificationCenter.default.addObserver(
                forName: .CKAccountChanged, object: nil, queue: nil
            ) {
                [weak self] _ in Task { await self?.forgetFailedFetch() }
            }
        }
        await settingsStore.start()
        // The listening zone joins the running engine once the iCloud account is known; that wait
        // never holds up settings. Its first read follows, since the engine only fetches on a push.
        Task { [weak self] in
            await self?.listeningSync?.start()
            await self?.fetchListeningChanges()
        }
    }

    public func currentProfileTransportState() -> ProfileTransportState {
        profileTransportState
    }

    /// Probe the user's iCloud account availability so callers can distinguish
    /// authentication failures from transient CloudKit fetch issues.
    public func currentAccountStatus() async -> CKAccountStatus {
        await settingsStore.accountStatus()
    }

    // MARK: - Fetch

    /// Fetches zone changes. False means the zone's state is unknown: callers
    /// must neither seed nor clear anything on it.
    @discardableResult
    public func refresh(force: Bool = false) async -> Bool {
        guard isCloudKitEnabled else { return false }
        if !force, let lastSuccessfulFetch,
           Date().timeIntervalSince(lastSuccessfulFetch) < Self.fetchReuseInterval {
            return true
        }
        if let fetchTask {
            return await fetchTask.value
        }
        if !force, let lastFailedFetch,
            Date().timeIntervalSince(lastFailedFetch) < Self.failureReuseInterval
        {
            return false
        }
        let task = Task { await self.performFetch() }
        fetchTask = task
        let result = await task.value
        fetchTask = nil
        return result
    }

    private func forgetFailedFetch() {
        lastFailedFetch = nil
    }

    private func performFetch() async -> Bool {
        await waitForStart()
        let fetched: Bool
        do {
            if Self.simulatesUnreachableCloudKit { throw CKError(.networkUnavailable) }
            try await fetchChanges()
            profileTransportState = .available
            lastSuccessfulFetch = Date()
            lastFailedFetch = nil
            fetched = true
        } catch {
            await updateTransportState(for: error)
            Self.logCloudKitError(error, context: "fetchChanges")
            lastFailedFetch = Date()
            fetched = false
        }
        // Not awaited: settings callers get their answer from settings alone, however large the
        // listening backlog is.
        Task { await self.fetchListeningChanges() }
        return fetched
    }

    /// The engine fetch above covers the listening zone too; this retries days it could not apply.
    /// Its failure does not change the settings result.
    private func fetchListeningChanges() async {
        guard let listeningSync, !Self.simulatesUnreachableCloudKit else { return }
        do {
            try await listeningSync.fetchChanges()
        } catch {
            Self.logCloudKitError(error, context: "listening fetchChanges")
        }
    }

    /// Handles an iOS remote notification payload; true when it was a CloudKit one.
    public func handleRemoteNotification(userInfo: [AnyHashable: Any]) async -> Bool {
        guard let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) else {
            return false
        }
        if let database = notification as? CKDatabaseNotification, database.databaseScope != .public {
            await onDatabaseNotification?()
        }
        return await refresh(force: true)
    }

    private func routeRemoteChanges(_ names: Set<String>) async {
        for name in names.sorted() {
            switch name {
            case SettingsCloudRecord.profileName:
                if let profile = await storedProfile() {
                    await onRemoteProfileChanged?(profile.profile, profile.imageData)
                }
            case SettingsCloudRecord.hiddenMediaName:
                if case let .hiddenMedia(mutations)? = await settingsStore.value(for: name) {
                    await onRemoteHiddenMediaChanged?(mutations)
                }
            case SettingsCloudRecord.sharedPlaylistPersonalName:
                await onSharedPlaylistPersonalChanged?()
            default:
                if let payload = await settingsStore.settingPayload(for: name) {
                    await onRemoteSettingChanged?(name, payload)
                }
            }
        }
    }

    /// Debug automation: `ENSEMBLE_AUTOMATION_MODE=1` plus
    /// `ENSEMBLE_AUTOMATION_CLOUDKIT_UNREACHABLE=1` keeps the engine stopped and
    /// fails every fetch, to exercise the "unknown" path at launch.
    static var simulatesUnreachableCloudKit: Bool {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        return environment["ENSEMBLE_AUTOMATION_MODE"] == "1"
            && environment["ENSEMBLE_AUTOMATION_CLOUDKIT_UNREACHABLE"] == "1"
        #else
        return false
        #endif
    }

    // MARK: - Settings

    /// The zone's payload for a key-value setting, and whether the fetch
    /// succeeded. A nil payload after a successful fetch means "not migrated yet".
    public func settingSnapshot(for key: String) async -> (fetched: Bool, payload: String?) {
        let fetched = await refresh()
        guard await settingsStore.hasRecord(key) else { return (fetched, nil) }
        return (fetched, await settingsStore.settingPayload(for: key))
    }

    public func saveSetting(_ payload: String, for key: String) async {
        guard isCloudKitEnabled else { return }
        await settingsStore.saveSetting(payload, for: key)
    }

    func queueSourceInventoryEdit(_ edit: EnsembleSourceInventory.Account) async {
        guard isCloudKitEnabled, !Self.simulatesUnreachableCloudKit else { return }
        await settingsStore.queueSourceInventoryEdit(edit)
    }

    func observeSourceInventory(
        _ accounts: [EnsembleSourceInventory.Account],
        previouslyObserved: [EnsembleSourceInventory.Account]
    ) async {
        guard isCloudKitEnabled, !Self.simulatesUnreachableCloudKit else { return }
        await waitForStart()
        await settingsStore.observeSourceInventory(accounts, previouslyObserved: previouslyObserved)
    }

    /// Copies a value into a record the zone does not have yet. It is dated in
    /// the distant past, so a record another device wrote first wins the conflict.
    /// Returns the payload the zone now holds, which is what the caller applies.
    public func seedSetting(_ payload: String, for key: String) async -> String {
        guard isCloudKitEnabled,
              case let .setting(stored, _)? = await settingsStore.seed(
                .setting(payload: payload, modifiedAt: .distantPast),
                for: key
              ) else { return payload }
        return stored
    }

    /// Records whose sync switch is off must not upload their queued edits.
    public func setSyncFilter(_ filter: @escaping @Sendable (String) async -> Bool) async {
        await settingsStore.setSyncFilter(filter)
    }

    // MARK: - Profile Sync

    public func pushProfile(_ profile: UserProfile, imageData: Data?) async {
        guard isCloudKitEnabled else { return }
        await settingsStore.saveProfile(
            displayName: profile.displayName,
            lastModified: profile.lastModified,
            imageData: imageData,
            clearsImage: imageData == nil && profile.profileImagePath == nil
        )
        EnsembleLogger.info("Profile queued for CloudKit")
    }

    /// The zone's profile; when the zone has none yet, the default-zone record
    /// of earlier builds is copied in. Nil when there is none or the fetch failed.
    public func pullProfile() async -> (profile: UserProfile, imageData: Data?)? {
        guard await refresh() else { return nil }
        if await settingsStore.hasRecord(SettingsCloudRecord.profileName) {
            return await storedProfile()
        }
        do {
            guard try await settingsStore.seedProfileFromDefaultZone() != nil else {
                EnsembleLogger.info("No CloudKit profile record found (first launch)")
                return nil
            }
            return await storedProfile()
        } catch {
            await updateTransportState(for: error)
            Self.logCloudKitError(error, context: "pullProfile legacy")
            return nil
        }
    }

    private func storedProfile() async -> (profile: UserProfile, imageData: Data?)? {
        guard case let .profile(displayName, lastModified, hasImage)? =
            await settingsStore.value(for: SettingsCloudRecord.profileName) else { return nil }
        let imageData = hasImage ? await settingsStore.profileImageData() : nil
        return (Self.profile(displayName, lastModified, hasImage: imageData != nil), imageData)
    }

    private static func profile(_ displayName: String?, _ lastModified: Date, hasImage: Bool) -> UserProfile {
        UserProfile(
            displayName: displayName,
            profileImagePath: hasImage ? "avatar.jpg" : nil,
            lastModified: lastModified
        )
    }

    // MARK: - Hidden Media Sync

    /// The zone's hidden-media mutations, else the default-zone record of earlier
    /// builds, else empty. Nil when the fetch failed: the state is unknown.
    public func pullHiddenMedia() async -> [HiddenMediaMutation]? {
        guard await refresh() else { return nil }
        // A queued local edit is not a migrated record: the default-zone list still has to come in.
        if await settingsStore.hasServerRecord(SettingsCloudRecord.hiddenMediaName),
           case let .hiddenMedia(mutations)? = await settingsStore.value(for: SettingsCloudRecord.hiddenMediaName) {
            return mutations
        }
        do {
            guard case let .hiddenMedia(mutations)? =
                try await settingsStore.legacyDefaultZoneValue(for: SettingsCloudRecord.hiddenMediaName) else {
                return []
            }
            EnsembleLogger.info("Sync hidden items: read \(mutations.count) mutations from the default zone to seed the settings zone")
            return mutations
        } catch {
            await updateTransportState(for: error)
            Self.logCloudKitError(error, context: "pullHiddenMedia legacy")
            return nil
        }
    }

    /// Merges `local` into the zone's value and queues it. Returns the merge.
    public func pushHiddenMedia(_ local: [HiddenMediaMutation]) async -> [HiddenMediaMutation]? {
        guard isCloudKitEnabled else { return nil }
        let name = SettingsCloudRecord.hiddenMediaName
        var remote: [HiddenMediaMutation] = []
        if case let .hiddenMedia(mutations)? = await settingsStore.value(for: name) {
            remote = mutations
        }
        let merged = HiddenMediaMutation.merged(local, remote)
        if await settingsStore.hasRecord(name), merged == HiddenMediaMutation.merged(remote, []) {
            return merged
        }
        await settingsStore.saveHiddenMedia(merged)
        return merged
    }

    // MARK: - Helpers

    /// Log CloudKit errors with appropriate severity
    private static func logCloudKitError(_ error: Error, context: String) {
        if let ckError = error as? CKError {
            switch ckError.code {
            case .networkUnavailable, .networkFailure:
                EnsembleLogger.info("CloudKit \(context): network unavailable (offline mode)")
            case .notAuthenticated:
                EnsembleLogger.info("CloudKit \(context): user not signed into iCloud")
            case .quotaExceeded:
                EnsembleLogger.error("CloudKit \(context): iCloud storage quota exceeded")
            case .requestRateLimited:
                let retryAfter = ckError.retryAfterSeconds ?? 30
                EnsembleLogger.info("CloudKit \(context): rate limited, retry after \(retryAfter)s")
            default:
                EnsembleLogger.error("CloudKit \(context) error: \(ckError.localizedDescription)")
            }
        } else {
            EnsembleLogger.error("CloudKit \(context) error: \(error.localizedDescription)")
        }
    }

    /// Maps a CloudKit failure to the state Settings shows. Retry timing is the
    /// sync engine's job, so this only describes what happened.
    private func updateTransportState(for error: Error) async {
        guard let ckError = error as? CKError else {
            profileTransportState = .error
            return
        }

        switch ckError.code {
        case .networkUnavailable, .networkFailure:
            profileTransportState = .networkUnavailable
        case .notAuthenticated:
            let accountStatus = await settingsStore.accountStatus()
            EnsembleLogger.info(
                "CloudKit transport decision for notAuthenticated: \(Self.describeAccountStatus(accountStatus))"
            )
            switch accountStatus {
            case .noAccount, .restricted:
                profileTransportState = .notAuthenticated
            default:
                // Account churn can report notAuthenticated while the account resolves as available.
                profileTransportState = .error
            }
        case .quotaExceeded:
            profileTransportState = .quotaExceeded
        case .requestRateLimited:
            profileTransportState = .rateLimited
        default:
            profileTransportState = .error
        }
    }

    private static func describeAccountStatus(_ status: CKAccountStatus) -> String {
        switch status {
        case .couldNotDetermine:
            return "couldNotDetermine"
        case .available:
            return "available"
        case .restricted:
            return "restricted"
        case .noAccount:
            return "noAccount"
        case .temporarilyUnavailable:
            return "temporarilyUnavailable"
        @unknown default:
            return "unknown"
        }
    }

    private static func hasContainerEntitlement(_ containerIdentifier: String) -> Bool {
#if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let identifiers = SecTaskCopyValueForEntitlement(
                  task,
                  "com.apple.developer.icloud-container-identifiers" as CFString,
                  nil
              ) as? [String] else {
            return false
        }
        return identifiers.contains(containerIdentifier)
#else
        return true
#endif
    }
}
