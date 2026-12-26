import CloudKit
import AsyncAlgorithms
import Combine
import EnsembleAPI
import EnsembleCloud
import EnsembleDomain
import EnsembleSupport
import Foundation

/// Owns profile and feature reconciliation, bounded bootstrap retries, and cloud callbacks.
@MainActor
final class CloudSyncCoordinator {
    private let userProfileStore: UserProfileStore
    private let cloudSyncService: CloudSyncService
    private let syncSettingsManager: SyncSettingsManager
    private let kvsSyncService: KVSSyncService
    private let settingsManager: SettingsManager
    private let pinManager: PinManager
    private let hiddenMediaStore: HiddenMediaStore
    private let accountManager: AccountManager
    private let accountDiscoveryService: PlexAccountDiscoveryService
    private let syncCoordinator: SyncCoordinator
    private var kvsSyncCancellables = Set<AnyCancellable>()
    private var kvsSyncSubscriptions: [StreamSubscription] = []
    private var lastSyncedAccentColor: String = AppAccentColor.blue.rawValue
    private var lastSyncedNowPlayingLayout: NowPlayingSecondaryLayout = .default
    private var lastSyncedNowPlayingBackdrop: NowPlayingBackdropMode = .color
    private var lastSyncedSwipeLayout: TrackSwipeLayout = .default
    private var lastSyncedMergingPreferences = EnsembleMergingPreferences.default

    private var lastSyncedPins: [PinnedItem]
    private var lastSyncedHiddenMedia: [HiddenMediaMutation] = []
    private var syncBootstrapTask: Task<Void, Never>?
    private var firstConnectRetryTask: Task<Void, Never>?
    private var firstConnectRetryAttempt = 0
    private var lastKnownICloudAccountStatus: CKAccountStatus = .couldNotDetermine
    private var lastKnownProfileTransportState: CloudSyncService.ProfileTransportState = .unknown
    private static let firstConnectRetryDelays: [TimeInterval] = [5, 15, 30, 60]

    init(
        userProfileStore: UserProfileStore,
        cloudSyncService: CloudSyncService,
        syncSettingsManager: SyncSettingsManager,
        kvsSyncService: KVSSyncService,
        settingsManager: SettingsManager,
        pinManager: PinManager,
        hiddenMediaStore: HiddenMediaStore,
        accountManager: AccountManager,
        accountDiscoveryService: PlexAccountDiscoveryService,
        syncCoordinator: SyncCoordinator
    ) {
        self.userProfileStore = userProfileStore
        self.cloudSyncService = cloudSyncService
        self.syncSettingsManager = syncSettingsManager
        self.kvsSyncService = kvsSyncService
        self.settingsManager = settingsManager
        self.pinManager = pinManager
        self.hiddenMediaStore = hiddenMediaStore
        self.accountManager = accountManager
        self.accountDiscoveryService = accountDiscoveryService
        self.syncCoordinator = syncCoordinator
        lastSyncedAccentColor = settingsManager.accentColorName
        lastSyncedNowPlayingLayout = settingsManager.nowPlayingSecondaryLayout
        lastSyncedNowPlayingBackdrop = settingsManager.nowPlayingBackdropMode
        lastSyncedSwipeLayout = settingsManager.trackSwipeLayout
        lastSyncedMergingPreferences = settingsManager.mergingPreferences
        lastSyncedPins = pinManager.pinnedItems
    }

    deinit {
        syncBootstrapTask?.cancel()
        firstConnectRetryTask?.cancel()
    }

    func wireCallbacks() {
        wireProfileAndCloudCallbacks()
        wireKVSSyncCallbacks()
        wireSourceInventory()
    }

    private func wireSourceInventory() {
        guard cloudSyncService.isCloudKitEnabled else { return }
        let (edits, editContinuation) = AsyncStream.makeStream(of: EnsembleSourceInventory.Account.self)
        accountManager.onSourceInventoryEdit = { editContinuation.yield($0) }
        kvsSyncSubscriptions.append(
            edits.observe(self) { coordinator, edit in
                await coordinator.cloudSyncService.queueSourceInventoryEdit(edit)
            })
        let observations = accountManager.snapshots()
            .map { $0.credentialLoadState == .loaded ? $0.sourceInventoryAccounts : [] }
            .removeDuplicates()
            .adjacentPairs()
        kvsSyncSubscriptions.append(
            observations.observe(self) { coordinator, pair in
                guard coordinator.syncSettingsManager.isFeatureEnabled(.sources) else { return }
                await coordinator.cloudSyncService.observeSourceInventory(pair.1, previouslyObserved: pair.0)
            })
    }

    private func wireProfileAndCloudCallbacks() {
        userProfileStore.onProfileUpdated = { [weak userProfileStore, weak cloudSyncService, weak syncSettingsManager] profile in
            let imageData = userProfileStore?.getProfileImageData()
            Task {
                await cloudSyncService?.pushProfile(profile, imageData: imageData)
                let transportState = await cloudSyncService?.currentProfileTransportState() ?? .unknown
                await MainActor.run {
                    syncSettingsManager?.setProfileStatus(
                        phase: .transport(transportState),
                        direction: .pushedFromThisDevice,
                        detail: "Pushed profile changes from this device."
                    )
                }
            }
        }

        let profileStore = userProfileStore
        let syncSettings = syncSettingsManager
        cloudSyncService.beginWiring()
        Task { [weak cloudSyncService, weak self] in
            await cloudSyncService?.setRemoteChangeHandler { [profileStore] profile, imageData in
                await MainActor.run {
                    profileStore.applyRemoteProfile(profile, imageData: imageData)
                    syncSettings.setProfileStatus(
                        phase: .transport(.available),
                        direction: .pulledFromICloud,
                        detail: "Pulled profile changes from iCloud."
                    )
                }
            }
            await cloudSyncService?.setHiddenMediaChangeHandler { [weak self, syncSettings] mutations in
                await MainActor.run {
                    guard let self, syncSettings.isFeatureEnabled(.hiddenItems) else { return }
                    self.applySyncedHiddenMedia(mutations)
                    syncSettings.recordFeatureActivity(
                        for: .hiddenItems,
                        state: .appliedRemote,
                        direction: .pulledFromICloud,
                        detail: "Pulled hidden items from iCloud."
                    )
                }
            }
            await cloudSyncService?.setSettingChangeHandler { [weak self] key, payload in
                await MainActor.run { self?.applyRemoteSetting(payload, for: key) }
            }
            await cloudSyncService?.setSyncFilter { [weak syncSettings] name in
                await MainActor.run {
                    if name == SettingsCloudRecord.sharedPlaylistPersonalName {
                        return syncSettings?.isMasterSyncEnabled ?? false
                    }
                    guard let feature = Self.syncFeature(forRecordName: name) else { return true }
                    return syncSettings?.isFeatureEnabled(feature) ?? false
                }
            }
            await cloudSyncService?.start()
        }

        kvsSyncSubscriptions.append(
            hiddenMediaStore.snapshots().dropFirst().debounce(for: .milliseconds(500)).observe(self) { coordinator, _ in
                guard coordinator.syncSettingsManager.isFeatureEnabled(.hiddenItems) else { return }
                let mutations = HiddenMediaMutation.merged(coordinator.hiddenMediaStore.exportMutations(), [])
                guard mutations != coordinator.lastSyncedHiddenMedia,
                    let merged = await coordinator.cloudSyncService.pushHiddenMedia(mutations),
                    coordinator.syncSettingsManager.isFeatureEnabled(.hiddenItems)
                else { return }
                coordinator.applySyncedHiddenMedia(merged)
                coordinator.syncSettingsManager.recordFeatureActivity(
                    for: .hiddenItems,
                    state: .seededLocal,
                    direction: .pushedFromThisDevice,
                    detail: "Pushed hidden items from this device."
                )
        })
    }

    private func applySyncedHiddenMedia(_ mutations: [HiddenMediaMutation]) {
        lastSyncedHiddenMedia = HiddenMediaMutation.merged(mutations, [])
        hiddenMediaStore.applyRemote(mutations)
    }

    /// The sync switch that governs a settings-zone record; nil for the profile,
    /// which syncs regardless of the switches.
    nonisolated static func syncFeature(forRecordName name: String) -> SyncSettingsManager.SyncFeature? {
        switch name {
        case EnsembleKVSKey.accentColor: return .accentColor
        case EnsembleKVSKey.swipeLayout: return .swipeActions
        case EnsembleKVSKey.nowPlayingActions: return .nowPlayingActions
        case EnsembleKVSKey.nowPlayingBackdrop: return .nowPlayingBackdrop
        case EnsembleKVSKey.pins: return .pins
        case EnsembleKVSKey.libraryFlags: return .libraries
        case EnsembleKVSKey.mergingPreferences: return .merging
        case EnsembleSourceInventory.recordName: return .sources
        case SettingsCloudRecord.hiddenMediaName: return .hiddenItems
        default: return nil
        }
    }

    /// Routes a remote CloudKit setting through the same apply path the key-value
    /// store used; each callback checks its feature switch.
    private func applyRemoteSetting(_ payload: String, for key: String) {
        let data = Data(payload.utf8)
        switch key {
        case EnsembleKVSKey.accentColor: kvsSyncService.onRemoteAccentColorChanged?(payload)
        case EnsembleKVSKey.swipeLayout: kvsSyncService.onRemoteSwipeLayoutChanged?(data)
        case EnsembleKVSKey.nowPlayingActions: kvsSyncService.onRemoteNowPlayingActionsChanged?(data)
        case EnsembleKVSKey.nowPlayingBackdrop: kvsSyncService.onRemoteNowPlayingBackdropChanged?(payload)
        case EnsembleKVSKey.pins: kvsSyncService.onRemotePinsChanged?(data)
        case EnsembleKVSKey.libraryFlags: kvsSyncService.onRemoteLibraryFlagsChanged?(data)
        case EnsembleKVSKey.mergingPreferences: kvsSyncService.onRemoteMergingPreferencesChanged?(data)
        default: break
        }
    }

    /// Writes a local setting to CloudKit and keeps the key-value copy current
    /// for one release. `seed` dates it in the past so an existing record wins.
    private func pushSetting(_ payload: String, for key: String, seed: Bool = false) {
        if key != EnsembleSourceInventory.recordName, PlatformCapabilities.syncsViaICloudKeychainAndKVS {
            if Self.settingUsesStringInKVS(key) {
                kvsSyncService.pushString(payload, forKey: key)
            } else {
                kvsSyncService.pushData(Data(payload.utf8), forKey: key)
            }
        }
        guard cloudSyncService.isCloudKitEnabled else { return }
        let cloud = cloudSyncService
        Task {
            if seed {
                _ = await cloud.seedSetting(payload, for: key)
            } else {
                await cloud.saveSetting(payload, for: key)
            }
        }
    }

    private func pushSetting(_ data: Data, for key: String, seed: Bool = false) {
        pushSetting(String(decoding: data, as: UTF8.self), for: key, seed: seed)
    }

    func wireKVSSyncCallbacks() {
        // tvOS has no key-value store but still syncs settings through CloudKit,
        // whose apply and upload paths are these callbacks.
        guard PlatformCapabilities.syncsViaICloudKeychainAndKVS || cloudSyncService.isCloudKitEnabled else { return }
        kvsSyncService.deliversRemoteChanges = !cloudSyncService.isCloudKitEnabled
        let settings = settingsManager
        let syncToggles = syncSettingsManager
        let pins = pinManager
        let acctMgr = accountManager
        let discovery = accountDiscoveryService

        kvsSyncService.onRemoteAccentColorChanged = { [weak self] colorName in
            guard let self else { return }
            guard syncToggles.isFeatureEnabled(.accentColor) else { return }
            guard let color = AppAccentColor(rawValue: colorName) else {
                self.lastSyncedAccentColor = settings.accentColorName
                syncToggles.setFeatureState(.error, for: .accentColor)
                return
            }
            self.lastSyncedAccentColor = colorName
            syncToggles.recordFeatureActivity(
                for: .accentColor,
                state: .appliedRemote,
                direction: .pulledFromICloud,
                detail: "Pulled accent color from iCloud."
            )
            guard settings.accentColorName != colorName else { return }
            settings.setAccentColor(color)
        }

        kvsSyncService.onRemoteSwipeLayoutChanged = { [weak self] data in
            guard let self else { return }
            guard syncToggles.isFeatureEnabled(.swipeActions) else { return }
            guard let layout = try? JSONDecoder().decode(TrackSwipeLayout.self, from: data) else {
                syncToggles.setFeatureState(.error, for: .swipeActions)
                return
            }
            self.lastSyncedSwipeLayout = layout
            syncToggles.recordFeatureActivity(
                for: .swipeActions,
                state: .appliedRemote,
                direction: .pulledFromICloud,
                detail: "Pulled swipe actions from iCloud."
            )
            guard settings.trackSwipeLayout != layout else { return }
            settings.trackSwipeLayout = layout
        }

        kvsSyncService.onRemoteNowPlayingActionsChanged = { [weak self] data in
            guard let self else { return }
            guard syncToggles.isFeatureEnabled(.nowPlayingActions) else { return }
            guard let layout = try? JSONDecoder().decode(NowPlayingSecondaryLayout.self, from: data) else {
                syncToggles.recordFeatureActivity(
                    for: .nowPlayingActions,
                    state: .error,
                    direction: .pulledFromICloud,
                    detail: "Could not read Now Playing actions from iCloud. Keeping this device’s layout."
                )
                return
            }
            self.lastSyncedNowPlayingLayout = layout
            syncToggles.recordFeatureActivity(
                for: .nowPlayingActions,
                state: .appliedRemote,
                direction: .pulledFromICloud,
                detail: "Pulled Now Playing actions from iCloud."
            )
            guard settings.nowPlayingSecondaryLayout != layout else { return }
            settings.nowPlayingSecondaryLayout = layout
        }

        kvsSyncService.onRemoteNowPlayingBackdropChanged = { [weak self] value in
            guard let self, syncToggles.isFeatureEnabled(.nowPlayingBackdrop) else { return }
            let mode = NowPlayingBackdropMode.storedValue(value)
            self.lastSyncedNowPlayingBackdrop = mode
            syncToggles.recordFeatureActivity(
                for: .nowPlayingBackdrop,
                state: .appliedRemote,
                direction: .pulledFromICloud,
                detail: "Pulled the Now Playing backdrop from iCloud."
            )
            guard settings.nowPlayingBackdropMode != mode else { return }
            settings.nowPlayingBackdropMode = mode
        }

        kvsSyncService.onRemoteMergingPreferencesChanged = { [weak self] data in
            guard let self else { return }
            guard syncToggles.isFeatureEnabled(.merging) else { return }
            guard let preferences = try? JSONDecoder().decode(EnsembleMergingPreferences.self, from: data) else {
                syncToggles.setFeatureState(.error, for: .merging)
                return
            }
            self.lastSyncedMergingPreferences = preferences
            syncToggles.recordFeatureActivity(
                for: .merging,
                state: .appliedRemote,
                direction: .pulledFromICloud,
                detail: "Pulled merging preferences from iCloud."
            )
            settings.setMergingPreferences(preferences)
        }

        kvsSyncSubscriptions.append(settings.snapshots().dropFirst().debounce(for: .milliseconds(500)).observe(self) { [weak syncToggles] coordinator, settings in
                guard let syncToggles else { return }
                if syncToggles.isFeatureEnabled(.accentColor),
                   settings.accentColorName != coordinator.lastSyncedAccentColor {
                    coordinator.lastSyncedAccentColor = settings.accentColorName
                    syncToggles.recordFeatureActivity(
                        for: .accentColor,
                        state: .seededLocal,
                        direction: .pushedFromThisDevice,
                        detail: "Pushed accent color from this device."
                    )
                    coordinator.pushSetting(settings.accentColorName, for: EnsembleKVSKey.accentColor)
                }

                if syncToggles.isFeatureEnabled(.swipeActions) {
                    let currentLayout = settings.trackSwipeLayout
                    if currentLayout != coordinator.lastSyncedSwipeLayout {
                        coordinator.lastSyncedSwipeLayout = currentLayout
                        syncToggles.recordFeatureActivity(
                            for: .swipeActions,
                            state: .seededLocal,
                            direction: .pushedFromThisDevice,
                            detail: "Pushed swipe actions from this device."
                        )
                        if let data = try? JSONEncoder().encode(currentLayout) {
                            coordinator.pushSetting(data, for: EnsembleKVSKey.swipeLayout)
                        }
                    }
                }

                if syncToggles.isFeatureEnabled(.nowPlayingActions) {
                    let currentLayout = settings.nowPlayingSecondaryLayout
                    if currentLayout != coordinator.lastSyncedNowPlayingLayout {
                        coordinator.lastSyncedNowPlayingLayout = currentLayout
                        syncToggles.recordFeatureActivity(
                            for: .nowPlayingActions,
                            state: .seededLocal,
                            direction: .pushedFromThisDevice,
                            detail: "Pushed Now Playing actions from this device."
                        )
                        if let data = try? JSONEncoder().encode(currentLayout) {
                            coordinator.pushSetting(data, for: EnsembleKVSKey.nowPlayingActions)
                        }
                    }
                }

                if syncToggles.isFeatureEnabled(.nowPlayingBackdrop),
                    settings.nowPlayingBackdropMode != coordinator.lastSyncedNowPlayingBackdrop
                {
                    coordinator.lastSyncedNowPlayingBackdrop = settings.nowPlayingBackdropMode
                    syncToggles.recordFeatureActivity(
                        for: .nowPlayingBackdrop,
                        state: .seededLocal,
                        direction: .pushedFromThisDevice,
                        detail: "Pushed the Now Playing backdrop from this device."
                    )
                    coordinator.pushSetting(
                        settings.nowPlayingBackdropMode.rawValue, for: EnsembleKVSKey.nowPlayingBackdrop)
                }

                guard syncToggles.isFeatureEnabled(.merging) else { return }
                let preferences = settings.mergingPreferences
                guard preferences != coordinator.lastSyncedMergingPreferences,
                      let data = try? JSONEncoder().encode(preferences) else { return }
                coordinator.lastSyncedMergingPreferences = preferences
                syncToggles.recordFeatureActivity(
                    for: .merging,
                    state: .seededLocal,
                    direction: .pushedFromThisDevice,
                    detail: "Pushed merging preferences from this device."
                )
                coordinator.pushSetting(data, for: EnsembleKVSKey.mergingPreferences)
        })

        kvsSyncService.onRemotePinsChanged = { [weak self, weak pins] data in
            guard let self, let pins else { return }
            guard syncToggles.isFeatureEnabled(.pins) else { return }
            guard let remotePins = try? JSONDecoder().decode([PinnedItem].self, from: data) else {
                self.lastSyncedPins = pins.pinnedItems
                syncToggles.recordFeatureActivity(
                    for: .pins,
                    state: .error,
                    direction: .pulledFromICloud,
                    detail: "Could not read pins from iCloud. Keeping this device’s pins."
                )
                return
            }
            self.lastSyncedPins = remotePins
            syncToggles.recordFeatureActivity(
                for: .pins,
                state: .appliedRemote,
                direction: .pulledFromICloud,
                detail: "Pulled pins from iCloud."
            )
            pins.applyRemotePins(remotePins)
        }

        kvsSyncSubscriptions.append(pins.pinnedItemUpdates().dropFirst().debounce(for: .milliseconds(500)).observe(pins) { [weak self, weak syncToggles] pins, _ in
                guard let self, let syncToggles else { return }
                guard syncToggles.isFeatureEnabled(.pins) else { return }
                guard pins.pinnedItems != self.lastSyncedPins,
                    let data = pins.exportPinsData()
                else { return }
                self.lastSyncedPins = pins.pinnedItems
                syncToggles.recordFeatureActivity(
                    for: .pins,
                    state: .seededLocal,
                    direction: .pushedFromThisDevice,
                    detail: "Pushed pins from this device."
                )
                self.pushSetting(data, for: EnsembleKVSKey.pins)
        })

        acctMgr.onNewAccountsFromSync = { [weak self, weak acctMgr, weak syncToggles] newCredentials in
            guard let self, let acctMgr, let syncToggles else { return }
            guard syncToggles.isFeatureEnabled(.sources) else { return }
            syncToggles.recordFeatureActivity(
                for: .sources,
                state: .appliedRemote,
                direction: .pulledFromICloud,
                detail: "Pulled sources from iCloud."
            )

            for credential in newCredentials {
                Task {
                    do {
                        let result = try await discovery.discoverAccount(authToken: credential.authToken)
                        await MainActor.run {
                            let isStillWanted = acctMgr.pullSyncCredentials().contains {
                                $0.accountId == credential.accountId && $0.authToken == credential.authToken
                            }
                            guard isStillWanted else { return }
                            var config = PlexAccountConfig(
                                id: credential.accountId,
                                email: credential.email,
                                plexUsername: credential.plexUsername,
                                displayTitle: credential.displayTitle,
                                authToken: credential.authToken,
                                servers: result.servers
                            )
                            config = acctMgr.applyingCredentialLibrarySelection(to: config, credential: credential)
                            if syncToggles.isFeatureEnabled(.libraries) {
                                config = acctMgr.applyingSyncedLibraryFlags(to: config)
                            }
                            guard acctMgr.addPlexAccount(config, fromCloudSync: true) else {
                                syncToggles.setFeatureState(.error, for: .sources)
                                return
                            }
                            acctMgr.setAwaitingCloudSources(false)
                            self.syncCoordinator.refreshProviders()
                            EnsembleLogger.info("Sync: discovered account \(credential.accountId) with \(result.servers.count) servers")

                            let enabledSources = config.servers.flatMap { server in
                                server.libraries.compactMap { library -> MusicSourceIdentifier? in
                                    guard library.isEnabled else { return nil }
                                    return MusicSourceIdentifier(
                                        type: .plex,
                                        accountId: config.id,
                                        serverId: server.id,
                                        libraryId: library.key
                                    )
                                }
                            }

                            if !enabledSources.isEmpty {
                                Task {
                                    await self.syncCoordinator.sync(sources: enabledSources)
                                }
                            }
                        }
                    } catch {
                        await MainActor.run {
                            syncToggles.recordFeatureActivity(
                                for: .sources,
                                state: .error,
                                direction: nil,
                                detail: "Failed to pull sources from iCloud."
                            )
                        }
                        EnsembleLogger.error("Sync: failed to discover account \(credential.accountId): \(error)")
                    }
                }
            }
        }

        kvsSyncService.onRemoteLibraryFlagsChanged = { [weak self, weak acctMgr] data in
            guard let self, let acctMgr else { return }
            guard syncToggles.isFeatureEnabled(.libraries) else { return }
            Task { @MainActor in
                let result = acctMgr.applyLibraryFlags(data)
                syncToggles.recordFeatureActivity(
                    for: .libraries,
                    state: .appliedRemote,
                    direction: .pulledFromICloud,
                    detail: "Pulled library selection from iCloud."
                )

                if !acctMgr.hasAnySources && !syncToggles.hasCompletedFirstConnect {
                    self.scheduleSyncBootstrap(reason: "remote-library-flags", feature: .sources)
                }

                guard result.hasChanges else { return }

                self.syncCoordinator.refreshProviders()

                let disabledSourcesToCleanup = Array(Set(result.disabledSources))
                if !disabledSourcesToCleanup.isEmpty {
                    for source in disabledSourcesToCleanup {
                        EnsembleLogger.info(
                            "[SourceReconciliation] Cleanup requested source=\(source.compositeKey) reason=icloud-library-disabled"
                        )
                    }
                    await self.syncCoordinator.cleanupRemovedSourcesIfPresent(disabledSourcesToCleanup)
                }

                for server in result.serversNeedingPlaylistCleanup {
                    await self.syncCoordinator.cleanupServerPlaylists(
                        accountId: server.accountId,
                        serverId: server.serverId
                    )
                }

                if !result.enabledSources.isEmpty {
                    await self.syncCoordinator.sync(sources: result.enabledSources)
                }
            }
        }

        kvsSyncSubscriptions.append(acctMgr.snapshots().dropFirst().debounce(for: .milliseconds(500)).observe(acctMgr) { [weak self, weak syncToggles] acctMgr, _ in
                guard let self, let syncToggles else { return }
                guard syncToggles.isFeatureEnabled(.libraries) else { return }
                if let data = acctMgr.exportLibraryFlags() {
                    syncToggles.recordFeatureActivity(
                        for: .libraries,
                        state: .seededLocal,
                        direction: .pushedFromThisDevice,
                        detail: "Pushed library selection from this device."
                    )
                    self.pushSetting(data, for: EnsembleKVSKey.libraryFlags)
                }
        })

        kvsSyncService.onInitialSyncCompleted = { [weak self, weak syncToggles] in
            guard let self, let syncToggles else { return }
            guard syncToggles.isMasterSyncEnabled, !syncToggles.hasCompletedFirstConnect else { return }
            self.scheduleSyncBootstrap(reason: "kvs-initial-sync")
        }

        syncSettingsManager.onMasterSyncEnabled = { [weak self] in
            self?.scheduleSyncBootstrap(reason: "master-enabled")
        }

        syncSettingsManager.onFeatureReEnabled = { [weak self] feature in
            self?.scheduleSyncBootstrap(reason: "feature-reenabled", feature: feature)
        }
    }

    func reconcileSyncOnForeground() async {
        await refreshSyncState(reason: "foreground")
    }

    func runManualSync() async {
        syncSettingsManager.beginManualSync()
        defer { syncSettingsManager.finishManualSync() }
        await refreshSyncState(reason: "manual")
    }

    func refreshSyncState(
        reason: String,
        feature: SyncSettingsManager.SyncFeature? = nil,
        retryUnsettledOnly: Bool = false
    ) async {
        var shouldReconcileProfile = !retryUnsettledOnly
        if syncSettingsManager.isMasterSyncEnabled {
            lastKnownProfileTransportState = await cloudSyncService.currentProfileTransportState()
            lastKnownICloudAccountStatus = await cloudSyncService.currentAccountStatus()
            if retryUnsettledOnly {
                shouldReconcileProfile = profileNeedsRetry
            }
            await performSyncBootstrap(
                reason: reason,
                features: retryUnsettledOnly
                    ? syncSettingsManager.enabledFeaturesNeedingRetry
                    : feature.map { [$0] }
            )
        }

        if shouldReconcileProfile {
            await reconcileProfileSync(reason: reason)
        }
        scheduleFirstConnectRetryIfNeeded(reason: reason)
    }

    private func reconcileProfileSync(reason: String) async {
        if let remote = await cloudSyncService.pullProfile() {
            userProfileStore.applyRemoteProfile(remote.profile, imageData: remote.imageData)
            syncSettingsManager.setProfileStatus(
                phase: .transport(.available),
                direction: .pulledFromICloud,
                detail: "Pulled profile from iCloud."
            )
            return
        }

        let transportState = await resolvedProfileTransportState()
        guard transportState == .available else {
            syncSettingsManager.setProfileStatus(
                phase: .transport(transportState),
                direction: nil,
                detail: profileTransportDetail(for: transportState)
            )
            return
        }

        guard !userProfileStore.profile.isEmpty else {
            let status = Self.missingProfileStatusForEmptyLocalProfile(
                shouldKeepFirstConnectPending: shouldKeepFirstConnectPending
            )
            syncSettingsManager.setProfileStatus(
                phase: status.phase,
                direction: status.direction,
                detail: status.detail
            )
            return
        }

        EnsembleLogger.info("Sync profile: seeding local profile after \(reason)")
        await cloudSyncService.pushProfile(
            userProfileStore.profile,
            imageData: userProfileStore.getProfileImageData()
        )

        let updatedTransportState = await cloudSyncService.currentProfileTransportState()
        syncSettingsManager.setProfileStatus(
            phase: .transport(updatedTransportState),
            direction: updatedTransportState == .available ? .pushedFromThisDevice : nil,
            detail: updatedTransportState == .available
                ? "Pushed local profile to iCloud."
                : profileTransportDetail(for: updatedTransportState)
        )
    }

    private func resolvedProfileTransportState() async -> CloudSyncService.ProfileTransportState {
        let transportState = await cloudSyncService.currentProfileTransportState()
        guard transportState == .notAuthenticated else {
            return transportState
        }

        switch await cloudSyncService.currentAccountStatus() {
        case .available:
            return .available
        case .noAccount, .restricted:
            return .notAuthenticated
        case .temporarilyUnavailable, .couldNotDetermine:
            return .error
        @unknown default:
            return .error
        }
    }

    private func profileTransportDetail(
        for state: CloudSyncService.ProfileTransportState
    ) -> String {
        switch state {
        case .unknown:
            return "Profile sync has not run yet."
        case .available:
            return "CloudKit is available."
        case .notAuthenticated:
            return "Sign in to iCloud and enable iCloud Drive to sync the profile."
        case .networkUnavailable:
            return "Profile sync is waiting for a network connection."
        case .quotaExceeded:
            return "iCloud storage is full for profile sync."
        case .rateLimited:
            return "CloudKit rate-limited the profile sync. Try again shortly."
        case .unavailable:
            return "Profile sync is unavailable in this build."
        case .error:
            return "Profile sync could not confirm iCloud status right now."
        }
    }

    private func scheduleSyncBootstrap(reason: String, feature: SyncSettingsManager.SyncFeature? = nil) {
        syncBootstrapTask?.cancel()
        syncBootstrapTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshSyncState(reason: reason, feature: feature)
        }
    }

    private var shouldKeepFirstConnectPending: Bool {
        !syncSettingsManager.hasCompletedFirstConnect &&
        firstConnectRetryAttempt < Self.firstConnectRetryDelays.count
    }

    private var needsFirstConnectRetry: Bool {
        guard firstConnectRetryAttempt < Self.firstConnectRetryDelays.count else { return false }
        if !syncSettingsManager.enabledFeaturesNeedingRetry.isEmpty {
            return true
        }

        let waitingForSources =
            PlatformCapabilities.syncsViaICloudKeychainAndKVS &&
            Self.shouldRetryFirstConnectForSources(
                sourcesFeatureEnabled: syncSettingsManager.isFeatureEnabled(.sources),
                hasAnySources: accountManager.hasAnySources,
                hasSyncedCloudCredentials: accountManager.hasSyncedCloudCredentials(),
                accountStatus: lastKnownICloudAccountStatus,
                profileTransportState: lastKnownProfileTransportState
            )

        return waitingForSources || profileNeedsRetry
    }

    private var profileNeedsRetry: Bool {
        switch syncSettingsManager.profileStatus.phase {
        case .transport(.networkUnavailable), .transport(.rateLimited), .transport(.error):
            return true
        case .unknown:
            return !syncSettingsManager.hasCompletedFirstConnect &&
                userProfileStore.profile.isEmpty &&
                !Self.isBootstrapTransportUnavailable(
                    accountStatus: lastKnownICloudAccountStatus,
                    profileTransportState: lastKnownProfileTransportState
                )
        case .transport:
            return false
        }
    }

    private func scheduleFirstConnectRetryIfNeeded(reason: String) {
        guard syncSettingsManager.isMasterSyncEnabled else {
            firstConnectRetryTask?.cancel()
            firstConnectRetryTask = nil
            firstConnectRetryAttempt = 0
            return
        }

        guard needsFirstConnectRetry else {
            firstConnectRetryTask?.cancel()
            firstConnectRetryTask = nil
            firstConnectRetryAttempt = 0
            return
        }

        guard firstConnectRetryTask == nil else { return }
        let attemptNumber = firstConnectRetryAttempt + 1
        let delay = Self.firstConnectRetryDelays[firstConnectRetryAttempt]
        firstConnectRetryAttempt += 1

        EnsembleLogger.info(
            "Sync bootstrap: scheduling retry \(attemptNumber)/\(Self.firstConnectRetryDelays.count) in \(Int(delay))s after \(reason)"
        )

        firstConnectRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }

            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }

            self.firstConnectRetryTask = nil
            await self.refreshSyncState(
                reason: "sync-retry-\(attemptNumber)",
                retryUnsettledOnly: true
            )
        }
    }

    private func performSyncBootstrap(
        reason: String,
        features: [SyncSettingsManager.SyncFeature]? = nil
    ) async {
        guard syncSettingsManager.isMasterSyncEnabled else { return }

        let featuresToBootstrap = features ?? SyncSettingsManager.SyncFeature.allCases.filter {
            syncSettingsManager.isFeatureEnabled($0)
        }

        for feature in featuresToBootstrap {
            guard !Task.isCancelled else { return }
            _ = await bootstrapFeature(feature, reason: reason)
        }

        guard !syncSettingsManager.hasCompletedFirstConnect else { return }
        guard enabledFeaturesAreSettled else { return }

        EnsembleLogger.info("Sync bootstrap: first-connect settled after \(reason)")
        syncSettingsManager.markFirstConnectComplete()
    }

    private var enabledFeaturesAreSettled: Bool {
        SyncSettingsManager.SyncFeature.allCases
            .filter { syncSettingsManager.isFeatureEnabled($0) }
            .allSatisfy { feature in
                switch syncSettingsManager.featureState(for: feature) {
                case .idle, .appliedRemote, .seededLocal, .transportUnavailable:
                    return true
                case .bootstrapping, .waitingForTransport, .error:
                    return false
                }
            }
    }

    @discardableResult
    private func bootstrapFeature(
        _ feature: SyncSettingsManager.SyncFeature,
        reason: String
    ) async -> Bool {
        switch feature {
        case .accentColor:
            return await bootstrapAccentColor(reason: reason)
        case .nowPlayingActions:
            return await bootstrapNowPlayingActions(reason: reason)
        case .nowPlayingBackdrop:
            return await bootstrapNowPlayingBackdrop(reason: reason)
        case .swipeActions:
            return await bootstrapSwipeActions(reason: reason)
        case .merging:
            return await bootstrapMergingPreferences(reason: reason)
        case .pins:
            return await bootstrapPins(reason: reason)
        case .hiddenItems:
            return await bootstrapHiddenMedia(reason: reason)
        case .sources:
            let settled = bootstrapSources(reason: reason)
            if syncSettingsManager.isFeatureEnabled(.sources), cloudSyncService.isCloudKitEnabled,
                await cloudSyncService.refresh()
            {
                let accounts =
                    accountManager.credentialLoadState == .loaded ? accountManager.snapshot.sourceInventoryAccounts : []
                await cloudSyncService.observeSourceInventory(accounts, previouslyObserved: [])
            }
            return settled
        case .libraries:
            return await bootstrapLibraryFlags(reason: reason)
        }
    }

    private func bootstrapSources(reason: String) -> Bool {
        guard syncSettingsManager.isFeatureEnabled(.sources) else {
            syncSettingsManager.setFeatureState(.idle, for: .sources)
            return true
        }

        // No keychain sync reaches this platform, so there is nothing to wait for.
        guard PlatformCapabilities.syncsViaICloudKeychainAndKVS else {
            accountManager.setAwaitingCloudSources(false)
            syncSettingsManager.setFeatureState(.idle, for: .sources)
            return true
        }

        guard accountManager.credentialLoadState == .loaded else {
            syncSettingsManager.setFeatureState(.waitingForTransport, for: .sources)
            return false
        }

        syncSettingsManager.setFeatureState(.bootstrapping, for: .sources)

        if accountManager.hasSyncedCloudCredentials() {
            accountManager.setAwaitingCloudSources(false)
            let newAccounts = accountManager.pullSyncCredentials()
            syncSettingsManager.recordFeatureActivity(
                for: .sources,
                state: .appliedRemote,
                direction: .pulledFromICloud,
                detail: "Pulled sources from iCloud."
            )
            if !newAccounts.isEmpty {
                accountManager.onNewAccountsFromSync?(newAccounts)
            }
            return true
        }

        guard accountManager.hasAnySources else {
            if Self.isBootstrapTransportUnavailable(
                accountStatus: lastKnownICloudAccountStatus,
                profileTransportState: lastKnownProfileTransportState
            ) {
                accountManager.setAwaitingCloudSources(false)
                syncSettingsManager.setFeatureState(.transportUnavailable, for: .sources)
                return true
            }

            if shouldKeepFirstConnectPending {
                accountManager.setAwaitingCloudSources(true)
                EnsembleLogger.info("Sync bootstrap: waiting for iCloud sources after \(reason)")
                syncSettingsManager.setFeatureState(.waitingForTransport, for: .sources)
                return false
            }

            accountManager.setAwaitingCloudSources(false)
            syncSettingsManager.setFeatureState(.idle, for: .sources)
            return true
        }

        accountManager.setAwaitingCloudSources(false)
        guard !accountManager.plexAccounts.isEmpty else {
            syncSettingsManager.setFeatureState(.idle, for: .sources)
            return true
        }
        EnsembleLogger.info("Sync bootstrap: seeding local sources after \(reason)")
        guard accountManager.seedCloudSyncCredentialsFromLocal() else {
            syncSettingsManager.setFeatureState(.error, for: .sources)
            return false
        }
        syncSettingsManager.recordFeatureActivity(
            for: .sources,
            state: .seededLocal,
            direction: .pushedFromThisDevice,
            detail: "Pushed sources from this device."
        )
        return true
    }

    enum SettingBootstrapAction: Equatable {
        /// The zone has the record.
        case apply(String)
        /// The zone has no record yet: copy the key-value value into it.
        case seedFromKeyValue(String)
        /// Neither has a value: seed this device's setting.
        case seedLocal
        /// The fetch failed, so the zone's state is unknown: keep local values as they are.
        case wait
    }

    /// A missing record means "not migrated yet"; a failed fetch means "unknown"
    /// and never seeds or clears anything.
    nonisolated static func settingBootstrapAction(
        fetched: Bool,
        cloudPayload: String?,
        keyValuePayload: String?
    ) -> SettingBootstrapAction {
        guard fetched else { return .wait }
        if let cloudPayload { return .apply(cloudPayload) }
        return keyValuePayload.map(SettingBootstrapAction.seedFromKeyValue) ?? .seedLocal
    }

    private static func settingUsesStringInKVS(_ key: String) -> Bool {
        key == EnsembleKVSKey.accentColor || key == EnsembleKVSKey.nowPlayingBackdrop
    }

    private func keyValuePayload(for key: String) -> String? {
        if Self.settingUsesStringInKVS(key) {
            return kvsSyncService.pullString(forKey: key)
        }
        return kvsSyncService.pullData(forKey: key).map { String(decoding: $0, as: UTF8.self) }
    }

    private func bootstrapSetting(
        _ feature: SyncSettingsManager.SyncFeature,
        key: String,
        reason: String,
        label: String,
        seedLocal: () -> Bool
    ) async -> Bool {
        guard syncSettingsManager.isFeatureEnabled(feature) else {
            syncSettingsManager.setFeatureState(.idle, for: feature)
            return true
        }
        guard cloudSyncService.isCloudKitEnabled else {
            return await bootstrapKeyValueSetting(feature, key: key, reason: reason, label: label, seedLocal: seedLocal)
        }
        syncSettingsManager.setFeatureState(.bootstrapping, for: feature)
        let snapshot = await cloudSyncService.settingSnapshot(for: key)
        guard syncSettingsManager.isFeatureEnabled(feature) else {
            syncSettingsManager.setFeatureState(.idle, for: feature)
            return true
        }
        kvsSyncService.synchronize()
        let action = Self.settingBootstrapAction(
            fetched: snapshot.fetched,
            cloudPayload: snapshot.payload,
            keyValuePayload: keyValuePayload(for: key)
        )
        switch action {
        case .apply(var payload):
            // Library flags merge per entry, so key-value entries the zone lacks still come in.
            if key == EnsembleKVSKey.libraryFlags, let keyValue = keyValuePayload(for: key) {
                await cloudSyncService.saveSetting(keyValue, for: key)
                payload = await cloudSyncService.settingSnapshot(for: key).payload ?? payload
            }
            applyRemoteSetting(payload, for: key)
            return true
        case .seedFromKeyValue(let payload):
            return await seedFromKeyValue(payload, key: key, label: label, reason: reason)
        case .seedLocal:
            if kvsSyncService.initialSyncState != .unavailable {
                let didSettle = await kvsSyncService.waitForInitialSync()
                if let payload = keyValuePayload(for: key) {
                    return await seedFromKeyValue(payload, key: key, label: label, reason: reason)
                }
                guard didSettle else {
                    EnsembleLogger.info("Sync bootstrap: waiting for key-value \(label) before seeding after \(reason)")
                    syncSettingsManager.setFeatureState(.waitingForTransport, for: feature)
                    return false
                }
            }
            return seedLocal()
        case .wait:
            if Self.isBootstrapTransportUnavailable(
                accountStatus: lastKnownICloudAccountStatus,
                profileTransportState: lastKnownProfileTransportState
            ) {
                syncSettingsManager.setFeatureState(.transportUnavailable, for: feature)
                return true
            }
            EnsembleLogger.info("Sync bootstrap: waiting for CloudKit \(label) after \(reason)")
            syncSettingsManager.setFeatureState(.waitingForTransport, for: feature)
            return false
        }
    }

    private func seedFromKeyValue(_ payload: String, key: String, label: String, reason: String) async -> Bool {
        if key == EnsembleKVSKey.pins, (try? JSONDecoder().decode([PinnedItem].self, from: Data(payload.utf8))) == nil {
            applyRemoteSetting(payload, for: key)
            return false
        }
        let normalizedPayload =
            key == EnsembleKVSKey.nowPlayingBackdrop
            ? NowPlayingBackdropMode.storedValue(payload).rawValue
            : payload
        EnsembleLogger.info("Sync bootstrap: copying the key-value \(label) into CloudKit after \(reason)")
        // If another device's record arrived meanwhile, the zone keeps it and that is what applies.
        applyRemoteSetting(await cloudSyncService.seedSetting(normalizedPayload, for: key), for: key)
        return true
    }

    /// The key-value-only path, for builds without the CloudKit entitlement.
    private func bootstrapKeyValueSetting(
        _ feature: SyncSettingsManager.SyncFeature,
        key: String,
        reason: String,
        label: String,
        seedLocal: () -> Bool
    ) async -> Bool {
        guard kvsSyncService.isAvailable else {
            syncSettingsManager.setFeatureState(.transportUnavailable, for: feature)
            return true
        }
        syncSettingsManager.setFeatureState(.bootstrapping, for: feature)
        kvsSyncService.synchronize()
        if let payload = keyValuePayload(for: key) {
            applyRemoteSetting(payload, for: key)
            return true
        }
        if Self.isBootstrapTransportUnavailable(accountStatus: lastKnownICloudAccountStatus) {
            syncSettingsManager.setFeatureState(.transportUnavailable, for: feature)
            return true
        }
        let didSettleInitialSync = await kvsSyncService.waitForInitialSync()
        if let payload = keyValuePayload(for: key) {
            applyRemoteSetting(payload, for: key)
            return true
        }
        guard didSettleInitialSync else {
            EnsembleLogger.info("Sync bootstrap: waiting for KVS \(label) after \(reason)")
            syncSettingsManager.setFeatureState(.waitingForTransport, for: feature)
            return false
        }
        return seedLocal()
    }

    private func bootstrapAccentColor(reason: String) async -> Bool {
        await bootstrapSetting(
            .accentColor,
            key: EnsembleKVSKey.accentColor,
            reason: reason,
            label: "accent color",
            seedLocal: {
                lastSyncedAccentColor = settingsManager.accentColorName
                EnsembleLogger.info("Sync bootstrap: seeding local accent color after \(reason)")
                syncSettingsManager.recordFeatureActivity(
                    for: .accentColor,
                    state: .seededLocal,
                    direction: .pushedFromThisDevice,
                    detail: "Pushed accent color from this device."
                )
                pushSetting(settingsManager.accentColorName, for: EnsembleKVSKey.accentColor, seed: true)
                return true
            }
        )
    }

    private func bootstrapSwipeActions(reason: String) async -> Bool {
        await bootstrapSetting(
            .swipeActions,
            key: EnsembleKVSKey.swipeLayout,
            reason: reason,
            label: "swipe layout",
            seedLocal: {
                lastSyncedSwipeLayout = settingsManager.trackSwipeLayout
                guard let data = try? JSONEncoder().encode(settingsManager.trackSwipeLayout) else {
                    syncSettingsManager.setFeatureState(.error, for: .swipeActions)
                    return false
                }

                EnsembleLogger.info("Sync bootstrap: seeding local swipe layout after \(reason)")
                syncSettingsManager.recordFeatureActivity(
                    for: .swipeActions,
                    state: .seededLocal,
                    direction: .pushedFromThisDevice,
                    detail: "Pushed swipe actions from this device."
                )
                pushSetting(data, for: EnsembleKVSKey.swipeLayout, seed: true)
                return true
            }
        )
    }

    func bootstrapNowPlayingBackdrop(reason: String) async -> Bool {
        defer {
            if syncSettingsManager.featureState(for: .nowPlayingBackdrop) == .bootstrapping {
                syncSettingsManager.setFeatureState(.idle, for: .nowPlayingBackdrop)
            }
        }
        return await bootstrapSetting(
            .nowPlayingBackdrop,
            key: EnsembleKVSKey.nowPlayingBackdrop,
            reason: reason,
            label: "Now Playing backdrop",
            seedLocal: {
                guard syncSettingsManager.isFeatureEnabled(.nowPlayingBackdrop) else {
                    syncSettingsManager.setFeatureState(.idle, for: .nowPlayingBackdrop)
                    return true
                }
                lastSyncedNowPlayingBackdrop = settingsManager.nowPlayingBackdropMode
                syncSettingsManager.recordFeatureActivity(
                    for: .nowPlayingBackdrop,
                    state: .seededLocal,
                    direction: .pushedFromThisDevice,
                    detail: "Pushed the Now Playing backdrop from this device."
                )
                pushSetting(
                    settingsManager.nowPlayingBackdropMode.rawValue, for: EnsembleKVSKey.nowPlayingBackdrop, seed: true)
                return true
            }
        )
    }

    func bootstrapNowPlayingActions(reason: String) async -> Bool {
        await bootstrapSetting(
            .nowPlayingActions,
            key: EnsembleKVSKey.nowPlayingActions,
            reason: reason,
            label: "Now Playing layout",
            seedLocal: {
                guard syncSettingsManager.isFeatureEnabled(.nowPlayingActions) else {
                    syncSettingsManager.setFeatureState(.idle, for: .nowPlayingActions)
                    return true
                }
                lastSyncedNowPlayingLayout = settingsManager.nowPlayingSecondaryLayout
                guard let data = try? JSONEncoder().encode(settingsManager.nowPlayingSecondaryLayout) else {
                    syncSettingsManager.setFeatureState(.error, for: .nowPlayingActions)
                    return false
                }

                EnsembleLogger.info("Sync bootstrap: seeding local Now Playing layout after \(reason)")
                syncSettingsManager.recordFeatureActivity(
                    for: .nowPlayingActions,
                    state: .seededLocal,
                    direction: .pushedFromThisDevice,
                    detail: "Pushed Now Playing actions from this device."
                )
                pushSetting(data, for: EnsembleKVSKey.nowPlayingActions, seed: true)
                return true
            }
        )
    }

    private func bootstrapMergingPreferences(reason: String) async -> Bool {
        await bootstrapSetting(
            .merging,
            key: EnsembleKVSKey.mergingPreferences,
            reason: reason,
            label: "merging preferences",
            seedLocal: {
                guard let data = try? JSONEncoder().encode(settingsManager.mergingPreferences) else {
                    syncSettingsManager.setFeatureState(.waitingForTransport, for: .merging)
                    return false
                }

                lastSyncedMergingPreferences = settingsManager.mergingPreferences
                EnsembleLogger.info("Sync bootstrap: seeding local merging preferences after \(reason)")
                syncSettingsManager.recordFeatureActivity(
                    for: .merging,
                    state: .seededLocal,
                    direction: .pushedFromThisDevice,
                    detail: "Pushed merging preferences from this device."
                )
                pushSetting(data, for: EnsembleKVSKey.mergingPreferences, seed: true)
                return true
            }
        )
    }

    private func bootstrapPins(reason: String) async -> Bool {
        await bootstrapSetting(
            .pins,
            key: EnsembleKVSKey.pins,
            reason: reason,
            label: "pins",
            seedLocal: {
                guard !pinManager.pinnedItems.isEmpty, let data = pinManager.exportPinsData() else {
                    syncSettingsManager.setFeatureState(.idle, for: .pins)
                    return true
                }

                lastSyncedPins = pinManager.pinnedItems
                EnsembleLogger.info("Sync bootstrap: seeding local pins after \(reason)")
                syncSettingsManager.recordFeatureActivity(
                    for: .pins,
                    state: .seededLocal,
                    direction: .pushedFromThisDevice,
                    detail: "Pushed pins from this device."
                )
                pushSetting(data, for: EnsembleKVSKey.pins, seed: true)
                return true
            }
        )
    }

    private func bootstrapHiddenMedia(reason: String) async -> Bool {
        guard syncSettingsManager.isFeatureEnabled(.hiddenItems) else {
            syncSettingsManager.setFeatureState(.idle, for: .hiddenItems)
            return true
        }

        syncSettingsManager.setFeatureState(.bootstrapping, for: .hiddenItems)
        guard let remote = await cloudSyncService.pullHiddenMedia() else {
            EnsembleLogger.info("Sync bootstrap: waiting for CloudKit hidden items after \(reason)")
            syncSettingsManager.setFeatureState(.waitingForTransport, for: .hiddenItems)
            return false
        }
        guard syncSettingsManager.isFeatureEnabled(.hiddenItems) else {
            syncSettingsManager.setFeatureState(.idle, for: .hiddenItems)
            return true
        }

        EnsembleLogger.info("Sync bootstrap: pulled \(remote.count) hidden-item mutations after \(reason)")
        if !remote.isEmpty {
            applySyncedHiddenMedia(remote)
            syncSettingsManager.recordFeatureActivity(
                for: .hiddenItems,
                state: .appliedRemote,
                direction: .pulledFromICloud,
                detail: "Pulled hidden items from iCloud."
            )
            if let merged = await cloudSyncService.pushHiddenMedia(hiddenMediaStore.exportMutations()) {
                applySyncedHiddenMedia(merged)
            }
            return true
        }

        guard !hiddenMediaStore.exportMutations().isEmpty else {
            syncSettingsManager.setFeatureState(.idle, for: .hiddenItems)
            return true
        }
        guard let merged = await cloudSyncService.pushHiddenMedia(hiddenMediaStore.exportMutations()) else {
            syncSettingsManager.setFeatureState(.waitingForTransport, for: .hiddenItems)
            return false
        }
        applySyncedHiddenMedia(merged)
        syncSettingsManager.recordFeatureActivity(
            for: .hiddenItems,
            state: .seededLocal,
            direction: .pushedFromThisDevice,
            detail: "Pushed hidden items from this device after \(reason)."
        )
        return true
    }

    private func bootstrapLibraryFlags(reason: String) async -> Bool {
        await bootstrapSetting(
            .libraries,
            key: EnsembleKVSKey.libraryFlags,
            reason: reason,
            label: "library flags",
            seedLocal: {
                guard accountManager.hasAnySources, let data = accountManager.exportLibraryFlags() else {
                    syncSettingsManager.setFeatureState(.idle, for: .libraries)
                    return true
                }

                EnsembleLogger.info("Sync bootstrap: seeding local library flags after \(reason)")
                syncSettingsManager.recordFeatureActivity(
                    for: .libraries,
                    state: .seededLocal,
                    direction: .pushedFromThisDevice,
                    detail: "Pushed library selection from this device."
                )
                pushSetting(data, for: EnsembleKVSKey.libraryFlags, seed: true)
                return true
            }
        )
    }

    nonisolated static func isBootstrapTransportUnavailable(
        accountStatus: CKAccountStatus,
        profileTransportState: CloudSyncService.ProfileTransportState = .unknown
    ) -> Bool {
        if profileTransportState == .unavailable {
            return true
        }

        switch accountStatus {
        case .noAccount, .restricted:
            return true
        default:
            return false
        }
    }

    nonisolated static func missingProfileStatusForEmptyLocalProfile(
        shouldKeepFirstConnectPending: Bool
    ) -> SyncSettingsManager.ProfileSyncStatus {
        if shouldKeepFirstConnectPending {
            return SyncSettingsManager.ProfileSyncStatus(
                phase: .unknown,
                direction: nil,
                detail: "Waiting for iCloud profile during first-device sync."
            )
        }

        return SyncSettingsManager.ProfileSyncStatus(
            phase: .unknown,
            direction: nil,
            detail: "No iCloud profile has been created yet."
        )
    }

    nonisolated static func shouldRetryFirstConnectForSources(
        sourcesFeatureEnabled: Bool,
        hasAnySources: Bool,
        hasSyncedCloudCredentials: Bool,
        accountStatus: CKAccountStatus,
        profileTransportState: CloudSyncService.ProfileTransportState = .unknown
    ) -> Bool {
        sourcesFeatureEnabled &&
        !hasAnySources &&
        !hasSyncedCloudCredentials &&
        !isBootstrapTransportUnavailable(
            accountStatus: accountStatus,
            profileTransportState: profileTransportState
        )
    }

}
