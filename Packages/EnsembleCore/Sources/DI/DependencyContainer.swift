import EnsembleAPI
import EnsembleCloud
import EnsembleDomain
import EnsemblePersistence
import EnsembleSupport
import Combine
import Foundation

/// Central dependency container that creates and wires all services and view models
public final class DependencyContainer: @unchecked Sendable {
    // MARK: - Core Services

    public let keychain: KeychainServiceProtocol
    public let coreDataStack: CoreDataStack

    // MARK: - Multi-Source

    public let accountManager: AccountManager
    public let accountDiscoveryService: PlexAccountDiscoveryService
    public let syncCoordinator: SyncCoordinator

    // MARK: - Repositories

    public let libraryRepository: LibraryRepositoryProtocol
    public let playlistRepository: PlaylistRepositoryProtocol
    public let syncCursorRepository: SyncCursorRepositoryProtocol
    public let listeningHistoryRepository: ListeningHistoryRepositoryProtocol
    public let statsService: StatsService
    /// Apple's yearly top songs for the Stats shelf; loads once per session.
    public let appleMusicReplay = AppleMusicReplayLoader()
    public let appleMusicCatalogInsights = AppleMusicCatalogInsightsLoader()
    public let hubRepository: HubRepositoryProtocol
    public let moodRepository: MoodRepository
    public let downloadManager: DownloadManagerProtocol
    public let offlineDownloadTargetRepository: OfflineDownloadTargetRepositoryProtocol
    public let artworkDownloadManager: ArtworkDownloadManagerProtocol

    // MARK: - Services

    public let networkMonitor: NetworkMonitor
    public let serverHealthChecker: ServerHealthChecker
    public let playbackService: PlaybackService
    public let artworkLoader: ArtworkLoaderProtocol
    public let settingsManager: SettingsManager
    public let clock: any Clock<Duration> = ContinuousClock()
    public let cacheManager: CacheManager
    public let sourceCacheCleanupService: SourceCacheCleaning
    public let homeHubLoader: HomeHubLoaderProtocol
    public let backgroundRefreshCoordinator: BackgroundRefreshCoordinator
    public let navigationCoordinator: NavigationCoordinator
    public let ensemblePermalinkResolver: EnsemblePermalinkResolver
    public let sharedWithYouStore: SharedWithYouStore
    public let appReadinessCoordinator: AppReadinessCoordinator
    public let foregroundWorkScheduler: ForegroundWorkScheduler
    public let hubOrderManager: HubOrderManager
    public let pinManager: PinManager
    public let hiddenMediaStore: HiddenMediaStore
    public let mediaItemStatsStore = MediaItemStatsStore()
    public let toastCenter: ToastCenter
    public let libraryChanges: LibraryChanges
    public let libraryVisibilityStore: LibraryVisibilityStore
    public let siriMediaIndexStore: SiriMediaIndexStore
    /// Held for its observers; see the type.
    let siriPlaylistPresentationPublisher: SiriPlaylistPresentationPublisher
    public let siriPlaybackCoordinator: SiriPlaybackCoordinator
    public let siriAffinityCoordinator: SiriAffinityCoordinator
    public let siriAddToPlaylistCoordinator: SiriAddToPlaylistCoordinator
    public let siriMediaUserContextManager: SiriMediaUserContextManager
    public let systemMediaIntegrationService: SystemMediaIntegrationService
    public let offlineBackgroundExecutionCoordinator: OfflineDownloadBackgroundCoordinating
    public let offlineDownloadService: OfflineDownloadService
    public let lyricsService: LyricsService
    public let visibleCatalogPool: VisibleCatalogPool
    public let mergedAssetResolver: MergedAssetResolver
    public let mutationCoordinator: MutationCoordinator
    public let metadataMutationService: MetadataMutationService
    public let songLinkService: SongLinkService
    public let shareService: ShareService
    public let powerStateMonitor: PowerStateMonitor
    public let persistentLogService: PersistentLogService
    internal let appBootstrapDiagnostics: AppBootstrapDiagnostics
    /// The main scene's Now Playing model, so the external display and Mac
    /// dock menu act on the same instance.
    @MainActor @Published public var activeNowPlayingViewModel: NowPlayingViewModel?

    // MARK: - Profile & Cloud Sync

    public let userProfileStore: UserProfileStore
    public let cloudSyncService: CloudSyncService
    public let syncSettingsManager: SyncSettingsManager
    public let kvsSyncService: KVSSyncService
    /// Shared Playlists' list and commands; not built on watchOS.
    public let cloudPlaylistService: CloudPlaylistService
    /// What Shared Playlist pages need to choose the copy that plays on this device.
    public let cloudPlaylistResolverContext: CloudPlaylistResolverContext
    private let cloudSyncCoordinator: CloudSyncCoordinator
    private var hasScheduledDeferredSyncStartup = false
    private var hasDeferredCloudBootstrap = false

    // MARK: - Network Infrastructure

    /// Manages WebSocket connections to Plex servers for real-time notifications.
    /// Start on foreground, stop on background.
    public let webSocketCoordinator: PlexWebSocketCoordinator

    /// Reactive track availability combining device connectivity, per-server health,
    /// and local download state. Used by UI surfaces for dimming/blocking unavailable tracks.
    public let trackAvailabilityResolver: TrackAvailabilityResolver

    // MARK: - Legacy (kept for add-account flow)

    public let authService: PlexAuthService

    // MARK: - Initialization

    private struct CoreBootstrap {
        let keychain: KeychainServiceProtocol
        let coreDataStack: CoreDataStack
        let authService: PlexAuthService
        let libraryRepository: LibraryRepositoryProtocol
        let playlistRepository: PlaylistRepositoryProtocol
        let syncCursorRepository: SyncCursorRepositoryProtocol
        let listeningHistoryRepository: ListeningHistoryRepositoryProtocol
        let hubRepository: HubRepositoryProtocol
        let moodRepository: MoodRepository
        let downloadManager: DownloadManagerProtocol
        let offlineDownloadTargetRepository: OfflineDownloadTargetRepositoryProtocol
        let artworkDownloadManager: ArtworkDownloadManagerProtocol
        let pendingMutationRepository: PendingMutationRepository
        let settingsManager: SettingsManager
        let navigationCoordinator: NavigationCoordinator
        let hubOrderManager: HubOrderManager
        let pinManager: PinManager
        let hiddenMediaStore: HiddenMediaStore
        let toastCenter: ToastCenter
        let libraryChanges: LibraryChanges
        let libraryVisibilityStore: LibraryVisibilityStore
        let powerStateMonitor: PowerStateMonitor
        let persistentLogService: PersistentLogService
        let userProfileStore: UserProfileStore
        let cloudSyncService: CloudSyncService
        let syncSettingsManager: SyncSettingsManager
        let kvsSyncService: KVSSyncService
    }

    private struct NetworkBootstrap {
        let accountManager: AccountManager
        let accountDiscoveryService: PlexAccountDiscoveryService
        let networkMonitor: NetworkMonitor
        let serverHealthChecker: ServerHealthChecker
        let webSocketCoordinator: PlexWebSocketCoordinator
        let trackAvailabilityResolver: TrackAvailabilityResolver
    }

    private struct SyncBootstrap {
        let syncCoordinator: SyncCoordinator
    }

    private struct PlaybackBootstrap {
        let lyricsService: LyricsService
        let artworkLoader: ArtworkLoaderProtocol
        let visibleCatalogPool: VisibleCatalogPool
        let mergedAssetResolver: MergedAssetResolver
        let playbackService: PlaybackService
        let cacheManager: CacheManager
        let songLinkService: SongLinkService
        let shareService: ShareService
    }

    private struct MutationBootstrap {
        let offlineBackgroundExecutionCoordinator: OfflineBackgroundExecutionCoordinator
        let offlineDownloadService: OfflineDownloadService
        let mutationCoordinator: MutationCoordinator
        let metadataMutationService: MetadataMutationService
    }

    private struct SiriBootstrap {
        let siriPlaylistPresentationPublisher: SiriPlaylistPresentationPublisher
        let siriMediaIndexStore: SiriMediaIndexStore
        let siriPlaybackCoordinator: SiriPlaybackCoordinator
        let siriAffinityCoordinator: SiriAffinityCoordinator
        let siriAddToPlaylistCoordinator: SiriAddToPlaylistCoordinator
        let siriMediaUserContextManager: SiriMediaUserContextManager
        let systemMediaIntegrationService: SystemMediaIntegrationService
    }

    /// Builds every service. The app creates one, in `AppRoot`.
    public init() {
        let core = Self.buildCoreBootstrap()
        let network = Self.buildNetworkBootstrap(core: core)
        let sync = Self.buildSyncBootstrap(core: core, network: network)
        let builtForegroundWorkScheduler = MainActor.assumeIsolated {
            ForegroundWorkScheduler(thermalState: { core.powerStateMonitor.thermalState })
        }
        let builtAppReadinessCoordinator = MainActor.assumeIsolated {
            AppReadinessCoordinator(
                accountManager: network.accountManager,
                syncCoordinator: sync.syncCoordinator
            )
        }
        let playback = Self.buildPlaybackBootstrap(
            core: core,
            network: network,
            sync: sync,
            foregroundWorkScheduler: builtForegroundWorkScheduler
        )
        let mutation = Self.buildMutationBootstrap(
            core: core,
            network: network,
            sync: sync,
            playback: playback,
            foregroundWorkScheduler: builtForegroundWorkScheduler
        )
        let siri = Self.buildSiriBootstrap(
            core: core,
            network: network,
            playback: playback,
            mutation: mutation,
            foregroundWorkScheduler: builtForegroundWorkScheduler
        )

        keychain = core.keychain
        coreDataStack = core.coreDataStack
        authService = core.authService
        libraryRepository = core.libraryRepository
        playlistRepository = core.playlistRepository
        syncCursorRepository = core.syncCursorRepository
        listeningHistoryRepository = core.listeningHistoryRepository
        statsService = StatsService(reader: ListeningHistoryRepository(coreDataStack: core.coreDataStack))
        hubRepository = core.hubRepository
        moodRepository = core.moodRepository
        downloadManager = core.downloadManager
        offlineDownloadTargetRepository = core.offlineDownloadTargetRepository
        artworkDownloadManager = core.artworkDownloadManager
        settingsManager = core.settingsManager
        navigationCoordinator = core.navigationCoordinator
        let permalinkResolver = MainActor.assumeIsolated {
            EnsemblePermalinkResolver(
                accountManager: network.accountManager,
                settingsManager: core.settingsManager,
                visibilityStore: core.libraryVisibilityStore,
                libraryRepository: core.libraryRepository,
                playlistRepository: core.playlistRepository
            )
        }
        ensemblePermalinkResolver = permalinkResolver
        appReadinessCoordinator = builtAppReadinessCoordinator
        foregroundWorkScheduler = builtForegroundWorkScheduler
        hubOrderManager = core.hubOrderManager
        pinManager = core.pinManager
        hiddenMediaStore = core.hiddenMediaStore
        toastCenter = core.toastCenter
        libraryChanges = core.libraryChanges
        libraryVisibilityStore = core.libraryVisibilityStore
        powerStateMonitor = core.powerStateMonitor
        persistentLogService = core.persistentLogService
        userProfileStore = core.userProfileStore
        cloudSyncService = core.cloudSyncService
        syncSettingsManager = core.syncSettingsManager
        kvsSyncService = core.kvsSyncService
        let cloudPlaylists = MainActor.assumeIsolated {
            CloudPlaylistService(cloudSync: core.cloudSyncService, syncSettings: core.syncSettingsManager)
        }
        cloudPlaylistService = cloudPlaylists
        sharedWithYouStore = MainActor.assumeIsolated {
            SharedWithYouStore(resolver: permalinkResolver, cloudPlaylists: cloudPlaylists)
        }

        accountManager = network.accountManager
        accountDiscoveryService = network.accountDiscoveryService
        networkMonitor = network.networkMonitor
        serverHealthChecker = network.serverHealthChecker
        webSocketCoordinator = network.webSocketCoordinator
        trackAvailabilityResolver = network.trackAvailabilityResolver
        cloudPlaylistResolverContext = MainActor.assumeIsolated {
            CloudPlaylistResolverContext(
                accountManager: network.accountManager,
                visibilityStore: core.libraryVisibilityStore,
                libraryRepository: core.libraryRepository,
                availabilityResolver: network.trackAvailabilityResolver
            )
        }

        syncCoordinator = sync.syncCoordinator

        lyricsService = playback.lyricsService
        artworkLoader = playback.artworkLoader
        visibleCatalogPool = playback.visibleCatalogPool
        mergedAssetResolver = playback.mergedAssetResolver
        playbackService = playback.playbackService
        cacheManager = playback.cacheManager
        songLinkService = playback.songLinkService
        shareService = playback.shareService
        let builtSourceCacheCleanupService = SourceCacheCleanupService(
            libraryRepository: libraryRepository,
            hubRepository: hubRepository,
            downloadManager: downloadManager,
            targetRepository: offlineDownloadTargetRepository,
            pendingMutationRepository: core.pendingMutationRepository,
            artworkDownloadManager: artworkDownloadManager,
            fetchArtworkRatingKeys: { [libraryRepository = core.libraryRepository] sourceKey in
                guard let repository = libraryRepository as? LibraryRepository else { return [] }
                return try await repository.fetchArtworkRatingKeys(forSourceCompositeKey: sourceKey)
            },
            countLibraryItemsForSource: { [libraryRepository = core.libraryRepository] sourceKey in
                guard let repository = libraryRepository as? LibraryRepository else { return 0 }
                return try await repository.countLibraryItems(forSourceCompositeKey: sourceKey)
            },
            countAllLibraryItems: { [libraryRepository = core.libraryRepository] in
                guard let repository = libraryRepository as? LibraryRepository else { return 0 }
                return try await repository.countAllLibraryItems()
            },
            countTargetsForSource: { [targetRepository = core.offlineDownloadTargetRepository] sourceKey in
                guard let repository = targetRepository as? OfflineDownloadTargetRepository else { return 0 }
                return try await repository.countTargets(forSourceCompositeKey: sourceKey)
            },
            countAllTargets: { [targetRepository = core.offlineDownloadTargetRepository] in
                guard let repository = targetRepository as? OfflineDownloadTargetRepository else { return 0 }
                return try await repository.countAllTargets()
            },
            countArtworkItems: { [artworkDownloadManager = core.artworkDownloadManager] in
                guard let manager = artworkDownloadManager as? ArtworkDownloadManager else { return 0 }
                return try await manager.getArtworkCacheFileCount()
            },
            clearLyricsCache: { [lyricsService = playback.lyricsService] sourceKey in
                await lyricsService.clearCache(forSourceCompositeKey: sourceKey)
            },
            clearAllLyricsCaches: { [lyricsService = playback.lyricsService] in
                await lyricsService.clearAllCaches()
            },
            clearSharedArtworkCaches: { [weak artworkLoader = playback.artworkLoader as? ArtworkLoader] in
                try await artworkLoader?.resetTransientCaches()
            },
            hasLibraryData: { [libraryRepository = core.libraryRepository] sourceKey in
                guard let repository = libraryRepository as? LibraryRepository else { return true }
                return try await repository.hasStoredData(forSourceCompositeKey: sourceKey)
            },
            hasLyricsCache: { [lyricsService = playback.lyricsService] sourceKey in
                await lyricsService.hasCache(forSourceCompositeKey: sourceKey)
            },
            onDownloadsRemoved: { [weak service = mutation.offlineDownloadService] in
                await service?.reconcileNativeTransfers()
            },
            onPendingMutationsRemoved: { [weak coordinator = mutation.mutationCoordinator] in
                Task { @MainActor in await coordinator?.refreshCount() }
            }
        )
        sourceCacheCleanupService = builtSourceCacheCleanupService
        MainActor.assumeIsolated {
            playback.cacheManager.sourceCacheCleanupService = builtSourceCacheCleanupService
        }
        let builtHomeHubLoader = HomeHubLoader(
            accountManager: accountManager,
            syncCoordinator: syncCoordinator,
            hubRepository: hubRepository,
            hubOrderManager: hubOrderManager
        )
        homeHubLoader = builtHomeHubLoader

        offlineBackgroundExecutionCoordinator = mutation.offlineBackgroundExecutionCoordinator
        offlineDownloadService = mutation.offlineDownloadService
        MainActor.assumeIsolated {
            playback.cacheManager.onDownloadsRemoved = { [weak service = mutation.offlineDownloadService] in
                await service?.reconcileNativeTransfers()
            }
        }
        mutationCoordinator = mutation.mutationCoordinator
        metadataMutationService = mutation.metadataMutationService

        siriMediaIndexStore = siri.siriMediaIndexStore
        siriPlaylistPresentationPublisher = siri.siriPlaylistPresentationPublisher
        siriPlaybackCoordinator = siri.siriPlaybackCoordinator
        siriAffinityCoordinator = siri.siriAffinityCoordinator
        siriAddToPlaylistCoordinator = siri.siriAddToPlaylistCoordinator
        siriMediaUserContextManager = siri.siriMediaUserContextManager
        systemMediaIntegrationService = siri.systemMediaIntegrationService
        let builtPlaybackService = playbackService
        let builtSystemMediaIntegrationService = siri.systemMediaIntegrationService
        let builtTrackAvailabilityResolver = network.trackAvailabilityResolver
        MainActor.assumeIsolated {
            builtPlaybackService.setSystemMediaIntegrationService(builtSystemMediaIntegrationService)
            // Playback and the UI share one playability answer (G17).
            builtPlaybackService.setTrackPlayability { [weak builtTrackAvailabilityResolver] track in
                MainActor.assumeIsolated {
                    builtTrackAvailabilityResolver?.availability(for: track).canPlay ?? true
                }
            }
        }
        backgroundRefreshCoordinator = BackgroundRefreshCoordinator(
            syncCoordinator: sync.syncCoordinator,
            homeHubLoader: builtHomeHubLoader,
            siriMediaIndexStore: siri.siriMediaIndexStore,
            siriMediaUserContextManager: siri.siriMediaUserContextManager,
            systemMediaIntegrationService: siri.systemMediaIntegrationService
        )
        appBootstrapDiagnostics = Self.buildAppBootstrapDiagnostics(
            network: network,
            sync: sync,
            playback: playback,
            mutation: mutation
        )

        cloudSyncCoordinator = MainActor.assumeIsolated {
            CloudSyncCoordinator(
                userProfileStore: core.userProfileStore,
                cloudSyncService: core.cloudSyncService,
                syncSettingsManager: core.syncSettingsManager,
                kvsSyncService: core.kvsSyncService,
                settingsManager: core.settingsManager,
                pinManager: core.pinManager,
                hiddenMediaStore: core.hiddenMediaStore,
                accountManager: network.accountManager,
                accountDiscoveryService: network.accountDiscoveryService,
                syncCoordinator: sync.syncCoordinator
            )
        }

        wireCrossSubsystemCallbacks()

        MainActor.assumeIsolated {
            scheduleDeferredSyncStartup()
        }
        Task { @MainActor [weak builtForegroundWorkScheduler] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            builtForegroundWorkScheduler?.clearLaunchState()
        }
    }

    // MARK: - Bootstrap Builders

    /// A simulator fixture launch keeps CloudKit and listening sync off for the whole process.
    private static var automationFixtureIsActive: Bool {
        #if DEBUG && targetEnvironment(simulator)
        AutomationFixture.isActive
        #else
        false
        #endif
    }

    private static func buildCoreBootstrap() -> CoreBootstrap {
        let keychain = KeychainService.shared
        let coreDataStack = CoreDataStack.shared
        let listeningHistoryRepository = ListeningHistoryRepository(coreDataStack: coreDataStack)
        let pinManager = MainActor.assumeIsolated { PinManager() }
        let artworkDownloadManager = ArtworkDownloadManager()
        Task.detached(priority: .utility) {
            artworkDownloadManager.preparePersistentCache()
        }

        return CoreBootstrap(
            keychain: keychain,
            coreDataStack: coreDataStack,
            authService: PlexAuthService(keychain: keychain),
            libraryRepository: LibraryRepository(coreDataStack: coreDataStack),
            playlistRepository: PlaylistRepository(coreDataStack: coreDataStack),
            syncCursorRepository: SyncCursorRepository(coreDataStack: coreDataStack),
            listeningHistoryRepository: listeningHistoryRepository,
            hubRepository: HubRepository(),
            moodRepository: MoodRepository(coreDataStack: coreDataStack),
            downloadManager: DownloadManager(coreDataStack: coreDataStack),
            offlineDownloadTargetRepository: OfflineDownloadTargetRepository(coreDataStack: coreDataStack),
            artworkDownloadManager: artworkDownloadManager,
            pendingMutationRepository: PendingMutationRepository(coreDataStack: coreDataStack),
            settingsManager: MainActor.assumeIsolated { SettingsManager() },
            navigationCoordinator: MainActor.assumeIsolated { NavigationCoordinator() },
            hubOrderManager: HubOrderManager(),
            pinManager: pinManager,
            hiddenMediaStore: MainActor.assumeIsolated { .shared },
            toastCenter: MainActor.assumeIsolated { ToastCenter() },
            libraryChanges: MainActor.assumeIsolated { LibraryChanges() },
            libraryVisibilityStore: MainActor.assumeIsolated { LibraryVisibilityStore() },
            powerStateMonitor: MainActor.assumeIsolated { PowerStateMonitor() },
            persistentLogService: MainActor.assumeIsolated { PersistentLogService() },
            userProfileStore: MainActor.assumeIsolated { UserProfileStore() },
            cloudSyncService: CloudSyncService(
                isCloudKitAvailable: Self.automationFixtureIsActive ? false : nil, listeningHistory: listeningHistoryRepository
            ),
            syncSettingsManager: MainActor.assumeIsolated { SyncSettingsManager() },
            kvsSyncService: MainActor.assumeIsolated { KVSSyncService() }
        )
    }

    private static func buildNetworkBootstrap(core: CoreBootstrap) -> NetworkBootstrap {
        let networkMonitor = MainActor.assumeIsolated { NetworkMonitor(defaults: .standard) }
        let accountManager = MainActor.assumeIsolated {
            AccountManager(
                keychain: core.keychain,
                networkMonitor: networkMonitor,
                libraryChanges: core.libraryChanges,
                settingsManager: core.settingsManager
            )
        }
        let accountDiscoveryService = PlexAccountDiscoveryService()
        let serverHealthChecker = MainActor.assumeIsolated {
            ServerHealthChecker(
                accountManager: accountManager,
                networkMonitor: networkMonitor
            )
        }

        let plexClientId = PlexAuthService.storedClientIdentifier()
        let webSocketCoordinator = MainActor.assumeIsolated {
            PlexWebSocketCoordinator(
                accountManager: accountManager,
                networkMonitor: networkMonitor,
                clientIdentifier: plexClientId
            )
        }

        let trackAvailabilityResolver = MainActor.assumeIsolated {
            TrackAvailabilityResolver(
                networkMonitor: networkMonitor,
                serverHealthChecker: serverHealthChecker,
                libraryChanges: core.libraryChanges
            )
        }

        return NetworkBootstrap(
            accountManager: accountManager,
            accountDiscoveryService: accountDiscoveryService,
            networkMonitor: networkMonitor,
            serverHealthChecker: serverHealthChecker,
            webSocketCoordinator: webSocketCoordinator,
            trackAvailabilityResolver: trackAvailabilityResolver
        )
    }

    private static func buildSyncBootstrap(
        core: CoreBootstrap,
        network: NetworkBootstrap
    ) -> SyncBootstrap {
        let syncCoordinator = MainActor.assumeIsolated {
            SyncCoordinator(
                accountManager: network.accountManager,
                libraryRepository: core.libraryRepository,
                playlistRepository: core.playlistRepository,
                syncCursorRepository: core.syncCursorRepository,
                pendingMutationRepository: core.pendingMutationRepository,
                artworkDownloadManager: core.artworkDownloadManager,
                networkMonitor: network.networkMonitor,
                serverHealthChecker: network.serverHealthChecker,
                libraryChanges: core.libraryChanges,
                listeningHistoryImporter: ListeningHistoryImporter(
                    history: core.listeningHistoryRepository,
                    cursors: core.syncCursorRepository,
                    sync: core.cloudSyncService.listeningSync
                ),
                listeningPlayCountImporter: ListeningPlayCountImporter(
                    history: core.listeningHistoryRepository,
                    directory: EnsembleDirectories.applicationSupport.appendingPathComponent("Ensemble/ListeningPlayCounts", isDirectory: true)
                )
            )
        }

        return SyncBootstrap(syncCoordinator: syncCoordinator)
    }

    private static func buildPlaybackBootstrap(
        core: CoreBootstrap,
        network: NetworkBootstrap,
        sync: SyncBootstrap,
        foregroundWorkScheduler: ForegroundWorkScheduler
    ) -> PlaybackBootstrap {
        let lyricsService = MainActor.assumeIsolated {
            LyricsService(syncCoordinator: sync.syncCoordinator)
        }
        let artworkLoader = ArtworkLoader(
            syncCoordinator: sync.syncCoordinator,
            artworkDownloadManager: core.artworkDownloadManager,
            libraryChanges: core.libraryChanges
        )
        let visibleCatalogPool = MainActor.assumeIsolated {
            VisibleCatalogPool(
                libraryRepository: core.libraryRepository,
                accountManager: network.accountManager,
                visibilityStore: core.libraryVisibilityStore,
                hiddenMediaStore: core.hiddenMediaStore
            )
        }
        let mergedAssetResolver = MainActor.assumeIsolated {
            MergedAssetResolver(
                libraryRepository: core.libraryRepository,
                syncCoordinator: sync.syncCoordinator,
                visibleCatalogPool: visibleCatalogPool,
                accountManager: network.accountManager,
                visibilityStore: core.libraryVisibilityStore,
                hiddenMediaStore: core.hiddenMediaStore,
                settingsManager: core.settingsManager
            )
        }
        let trackRatingLocalStore = TrackRatingLocalStore(coreDataStack: core.coreDataStack)
        let playbackService = MainActor.assumeIsolated {
            PlaybackService(
                syncCoordinator: sync.syncCoordinator,
                networkMonitor: network.networkMonitor,
                artworkLoader: artworkLoader,
                downloadManager: core.downloadManager,
                trackRatingLocalStore: trackRatingLocalStore,
                foregroundWorkScheduler: foregroundWorkScheduler,
                libraryChanges: core.libraryChanges,
                toastCenter: core.toastCenter,
                listeningHistoryRepository: core.listeningHistoryRepository,
                listeningSync: core.cloudSyncService.listeningSync,
                settingsManager: core.settingsManager,
                mergedAssetResolver: mergedAssetResolver
            )
        }
        let cacheManager = MainActor.assumeIsolated {
            CacheManager(
                libraryRepository: core.libraryRepository,
                artworkDownloadManager: core.artworkDownloadManager,
                downloadManager: core.downloadManager,
                lyricsService: lyricsService,
                artworkCacheClear: {
                    try await artworkLoader.clearCaches()
                },
                libraryChanges: core.libraryChanges
            )
        }

        #if canImport(MusicKit)
        let songLinkService = SongLinkService(searcher: MusicKitCatalogSearcher())
        #else
        let songLinkService = SongLinkService(searcher: NoOpMusicCatalogSearcher())
        #endif

        let shareService = MainActor.assumeIsolated {
            ShareService(
                songLinkService: songLinkService,
                syncCoordinator: sync.syncCoordinator
            )
        }

        return PlaybackBootstrap(
            lyricsService: lyricsService,
            artworkLoader: artworkLoader,
            visibleCatalogPool: visibleCatalogPool,
            mergedAssetResolver: mergedAssetResolver,
            playbackService: playbackService,
            cacheManager: cacheManager,
            songLinkService: songLinkService,
            shareService: shareService
        )
    }

    private static func buildMutationBootstrap(
        core: CoreBootstrap,
        network: NetworkBootstrap,
        sync: SyncBootstrap,
        playback: PlaybackBootstrap,
        foregroundWorkScheduler: ForegroundWorkScheduler
    ) -> MutationBootstrap {
        let offlineBackgroundExecutionCoordinator = MainActor.assumeIsolated {
            OfflineBackgroundExecutionCoordinator()
        }
        let offlineDownloadService = MainActor.assumeIsolated {
            OfflineDownloadService(
                downloadManager: core.downloadManager,
                targetRepository: core.offlineDownloadTargetRepository,
                libraryRepository: core.libraryRepository,
                playlistRepository: core.playlistRepository,
                syncCoordinator: sync.syncCoordinator,
                networkMonitor: network.networkMonitor,
                backgroundExecutionCoordinator: offlineBackgroundExecutionCoordinator,
                artworkDownloadManager: core.artworkDownloadManager,
                toastCenter: core.toastCenter,
                lyricsService: playback.lyricsService,
                foregroundWorkScheduler: foregroundWorkScheduler,
                powerStateMonitor: core.powerStateMonitor,
                libraryChanges: core.libraryChanges
            )
        }
        let mutationCoordinator = MainActor.assumeIsolated {
            MutationCoordinator(
                repository: core.pendingMutationRepository,
                coreDataStack: core.coreDataStack,
                toastCenter: core.toastCenter,
                networkMonitor: network.networkMonitor,
                syncCoordinator: sync.syncCoordinator,
                playlistRepository: core.playlistRepository,
                libraryChanges: core.libraryChanges
            )
        }
        let metadataMutationService = MainActor.assumeIsolated {
            MetadataMutationService(
                libraryRepository: core.libraryRepository,
                downloadManager: core.downloadManager,
                targetRepository: core.offlineDownloadTargetRepository,
                artworkDownloadManager: core.artworkDownloadManager,
                isOffline: { sync.syncCoordinator.isOffline },
                canManageServer: { accountId, serverId in
                    network.accountManager.plexAccounts
                        .first(where: { $0.id == accountId })?
                        .servers
                        .first(where: { $0.id == serverId })?
                        .owned ?? false
                },
                makeClient: { accountId, serverId in
                    network.accountManager.makeAPIClient(accountId: accountId, serverId: serverId)
                },
                clearLyricsCache: { ratingKey, sourceCompositeKey in
                    await playback.lyricsService.clearCaches(for: [
                        OfflineTrackReference(trackRatingKey: ratingKey, trackSourceCompositeKey: sourceCompositeKey)
                    ])
                },
                removeDeletedTracksFromPlayback: { trackIDs in
                    playback.playbackService.removeDeletedTracks(trackIDs)
                },
                libraryChanges: core.libraryChanges
            )
        }

        return MutationBootstrap(
            offlineBackgroundExecutionCoordinator: offlineBackgroundExecutionCoordinator,
            offlineDownloadService: offlineDownloadService,
            mutationCoordinator: mutationCoordinator,
            metadataMutationService: metadataMutationService
        )
    }

    private static func buildSiriBootstrap(
        core: CoreBootstrap,
        network: NetworkBootstrap,
        playback: PlaybackBootstrap,
        mutation: MutationBootstrap,
        foregroundWorkScheduler: ForegroundWorkScheduler
    ) -> SiriBootstrap {
        let enabledSystemMediaSourceKeys: SystemMediaEnabledSourceKeysProvider = { @MainActor in
            SystemMediaSourceScope.enabledLibraryKeys(for: network.accountManager.enabledSources())
        }
        let siriMediaIndexStore = MainActor.assumeIsolated {
            SiriMediaIndexStore(
                libraryRepository: core.libraryRepository,
                playlistRepository: core.playlistRepository,
                enabledSourceKeysProvider: enabledSystemMediaSourceKeys,
                hiddenMediaStore: core.hiddenMediaStore,
                sourcePresentationProvider: { [accountManager = network.accountManager] in accountManager.sourcePresentation(for: $0) }
            )
        }
        let siriPlaybackCoordinator = MainActor.assumeIsolated {
            SiriPlaybackCoordinator(
                accountManager: network.accountManager,
                libraryRepository: core.libraryRepository,
                playlistRepository: core.playlistRepository,
                playbackService: playback.playbackService,
                hiddenMediaStore: core.hiddenMediaStore,
                visibilityStore: core.libraryVisibilityStore,
                mergingPreferences: { [settingsManager = core.settingsManager] in settingsManager.mergingPreferences }
            )
        }
        let siriAffinityCoordinator = MainActor.assumeIsolated {
            SiriAffinityCoordinator(
                playbackService: playback.playbackService,
                mutationCoordinator: mutation.mutationCoordinator,
                toastCenter: core.toastCenter
            )
        }
        let siriAddToPlaylistCoordinator = MainActor.assumeIsolated {
            SiriAddToPlaylistCoordinator(
                playbackService: playback.playbackService,
                mutationCoordinator: mutation.mutationCoordinator,
                playlistRepository: core.playlistRepository,
                toastCenter: core.toastCenter,
                addTarget: { [siriPlaybackCoordinator] playlist, tracks in
                    try await siriPlaybackCoordinator.addTarget(for: playlist, tracks: tracks)
                },
                resolveName: { [siriPlaybackCoordinator] name in
                    try await siriPlaybackCoordinator.visiblePlaylist(named: name)
                }
            )
        }
        let siriMediaUserContextManager = MainActor.assumeIsolated {
            SiriMediaUserContextManager(
                libraryRepository: core.libraryRepository,
                playlistRepository: core.playlistRepository,
                enabledSourceKeysProvider: enabledSystemMediaSourceKeys
            )
        }
        let siriPlaylistPresentationPublisher = MainActor.assumeIsolated {
            SiriPlaylistPresentationPublisher(
                settingsManager: core.settingsManager,
                visibilityStore: core.libraryVisibilityStore,
                accountManager: network.accountManager,
                indexStore: siriMediaIndexStore,
                hiddenMediaStore: core.hiddenMediaStore
            )
        }

        let systemMediaIntegrationService = MainActor.assumeIsolated {
            SystemMediaIntegrationService(
                siriMediaIndexStore: siriMediaIndexStore,
                mediaUserContextManager: siriMediaUserContextManager,
                artworkLoader: playback.artworkLoader,
                libraryChanges: core.libraryChanges,
                foregroundWorkScheduler: foregroundWorkScheduler
            )
        }

        MainActor.assumeIsolated {
            systemMediaIntegrationService.playlistPresentationPublisher = siriPlaylistPresentationPublisher
            siriPlaylistPresentationPublisher.onChange = { [weak systemMediaIntegrationService] in
                await systemMediaIntegrationService?.refreshSpotlightIndex()
            }
        }

        return SiriBootstrap(
            siriPlaylistPresentationPublisher: siriPlaylistPresentationPublisher,
            siriMediaIndexStore: siriMediaIndexStore,
            siriPlaybackCoordinator: siriPlaybackCoordinator,
            siriAffinityCoordinator: siriAffinityCoordinator,
            siriAddToPlaylistCoordinator: siriAddToPlaylistCoordinator,
            siriMediaUserContextManager: siriMediaUserContextManager,
            systemMediaIntegrationService: systemMediaIntegrationService
        )
    }

    private static func buildAppBootstrapDiagnostics(
        network: NetworkBootstrap,
        sync: SyncBootstrap,
        playback: PlaybackBootstrap,
        mutation: MutationBootstrap
    ) -> AppBootstrapDiagnostics {
        AppBootstrapDiagnostics(
            dependencies: .init(
                launchTimeProvider: {
                    EnsembleStartupTiming.launchTime
                },
                accountSummaryProvider: { @MainActor in
                    let enabledSources = network.accountManager.enabledSources()
                    let selectedSource = enabledSources.first
                    let selectedServer = selectedSource.flatMap { source in
                        network.accountManager.plexAccounts
                            .first(where: { $0.id == source.accountId })?
                            .servers
                            .first(where: { $0.id == source.serverId })
                    }

                    let accountState: String
                    if network.accountManager.plexAccounts.isEmpty {
                        accountState = "no-accounts"
                    } else if enabledSources.isEmpty {
                        accountState = "accounts-loaded-no-enabled-libraries"
                    } else {
                        accountState = "ready"
                    }

                    return AppBootstrapAccountSummary(
                        accountState: accountState,
                        accountCount: network.accountManager.plexAccounts.count,
                        enabledLibraryCount: enabledSources.count,
                        selectedServerName: selectedServer?.name,
                        selectedServerKey: selectedSource.map { "\($0.accountId):\($0.serverId)" }
                    )
                },
                syncSummaryProvider: { @MainActor in
                    let readiness: String
                    if sync.syncCoordinator.isOffline {
                        readiness = "offline"
                    } else if sync.syncCoordinator.isSyncing {
                        readiness = "syncing"
                    } else if sync.syncCoordinator.lastStartupSyncCompletion != nil {
                        readiness = "ready"
                    } else {
                        readiness = "pending-startup-sync"
                    }

                    return AppBootstrapSyncSummary(
                        readiness: readiness,
                        sourceStatusCount: sync.syncCoordinator.sourceStatuses.count,
                        lastStartupSyncCompletion: sync.syncCoordinator.lastStartupSyncCompletion
                    )
                },
                playbackSummaryProvider: { @MainActor playbackRestoreWasSuppressedForSiri in
                    let restoreOutcome: String
                    if playbackRestoreWasSuppressedForSiri {
                        restoreOutcome = "skipped-because-siri-intent-pending"
                    } else {
                        switch playback.playbackService.startupRestoreStatus {
                        case .notAttempted:
                            restoreOutcome = "not-attempted"
                        case .noSnapshot:
                            restoreOutcome = "no-snapshot"
                        case .readFailed:
                            restoreOutcome = "snapshot-read-failed"
                        case .historyOnly(let count):
                            restoreOutcome = "history-only(\(count))"
                        case .skippedBecausePlaybackAlreadyActive:
                            restoreOutcome = "skipped-because-playback-already-active"
                        case .restored(let trackID, let time):
                            let elapsed = String(format: "%.1f", time)
                            restoreOutcome = "restored(track=\(trackID),time=\(elapsed),mode=onDemand)"
                        }
                    }

                    return AppBootstrapPlaybackSummary(
                        restoreOutcome: restoreOutcome,
                        routeKind: playback.playbackService.currentPresentationRouteKindDescription,
                        routeDescription: playback.playbackService.currentAudioRouteDescription(),
                        audioSessionConfigured: playback.playbackService.isAudioSessionConfiguredForDiagnostics
                    )
                },
                offlineCleanupProvider: { @MainActor in
                    mutation.offlineDownloadService.lastHealingSummary
                },
                logInfo: { message in
                    EnsembleLogger.info(message)
                }
            )
        )
    }

    // MARK: - Bootstrap Wiring

    private func wireCrossSubsystemCallbacks() {
        MainActor.assumeIsolated {
            persistentLogService.installHandlers()
            wireWebSocketCallbacks()
            wireOfflineCallbacks()
            wirePlaybackCallbacks()
            wireArtworkCallbacks()
        }
    }

    @MainActor
    private func scheduleDeferredSyncStartup() {
        guard !hasScheduledDeferredSyncStartup else { return }
        hasScheduledDeferredSyncStartup = true
        // The fixture's sources replace the saved ones for the launch: iCloud would add the user's real accounts
        // back (and save them to the Keychain) and push the fixture's settings to their other devices.
        guard !Self.automationFixtureIsActive else { return }
        cloudSyncCoordinator.wireCallbacks()
        cloudPlaylistService.start()
        let playlists = cloudPlaylistService
        let toasts = toastCenter
        playlists.onNoLongerShared = { title in
            toasts.show(ToastPayload(style: .info, iconSystemName: "person.2.slash", title: "“\(title)” is no longer shared with you.", duration: 5, dedupeKey: "cloud-no-longer-shared-\(title)"))
        }
        Task { await cloudSyncService.setDatabaseNotificationHandler { await playlists.scheduleRefresh(.push) } }
        Task { @MainActor [weak self] in
            await self?.bootstrapCloudSyncWhenIdle()
        }
    }

    /// Runs the launch-time iCloud/KVS bootstrap once the app is foreground and idle. A process launched in
    /// the background skips it and `resumeDeferredCloudBootstrap()` runs it at the first foreground.
    @MainActor
    private func bootstrapCloudSyncWhenIdle() async {
        guard await foregroundWorkScheduler.waitUntilAllowed(.startupSync, policy: .idleOnly) else {
            EnsembleLogger.info("Sync startup: deferred iCloud/KVS bootstrap skipped because foreground work is unavailable")
            hasDeferredCloudBootstrap = true
            return
        }
        hasDeferredCloudBootstrap = false
        EnsembleLogger.info("Sync startup: iCloud/KVS bootstrap running")
        async let settings: Void = cloudSyncCoordinator.refreshSyncState(reason: "launch")
        await cloudPlaylistService.refresh(.launch)
        await settings
    }

    /// Runs the iCloud/KVS bootstrap that a background launch skipped. A no-op when it already ran or is still waiting.
    @MainActor
    public func resumeDeferredCloudBootstrap() {
        guard hasDeferredCloudBootstrap else { return }
        hasDeferredCloudBootstrap = false
        Task { @MainActor [weak self] in
            await self?.bootstrapCloudSyncWhenIdle()
        }
    }

    /// The download service, or nil where the platform runs no downloads.
    private var activeOfflineDownloadService: OfflineDownloadService? {
        PlatformCapabilities.supportsOfflineDownloads ? offlineDownloadService : nil
    }

    @MainActor
    private func wireWebSocketCallbacks() {
        let offlineDownloadService = activeOfflineDownloadService
        webSocketCoordinator.onLibraryUpdate = { [weak syncCoordinator] sectionKey, serverKey, changes in
            await syncCoordinator?.syncSectionIncremental(
                sectionKey: sectionKey,
                serverKey: serverKey,
                changes: changes
            )
        }
        webSocketCoordinator.onPlaylistUpdate = { [weak syncCoordinator] serverKey in
            await syncCoordinator?.syncServerPlaylistsIncremental(serverKey: serverKey)
        }
        webSocketCoordinator.onConnectionAvailabilityChanged = { [weak syncCoordinator] hasActiveWebSocket in
            syncCoordinator?.adjustTimersForWebSocket(hasActiveWebSocket: hasActiveWebSocket)
        }
        webSocketCoordinator.onServerOffline = { [weak serverHealthChecker] serverKey in
            let parts = serverKey.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let serverHealthChecker else { return }
            let accountId = String(parts[0])
            let serverId = String(parts[1])
            _ = await serverHealthChecker.checkServer(accountId: accountId, serverId: serverId, forceRefresh: true)
        }
        webSocketCoordinator.onServerHealthy = { [weak serverHealthChecker] serverKey in
            let parts = serverKey.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let serverHealthChecker else { return }
            let accountId = String(parts[0])
            let serverId = String(parts[1])
            await serverHealthChecker.markServerHealthy(accountId: accountId, serverId: serverId)
        }
        webSocketCoordinator.onDownloadQueueCompleted = { [weak offlineDownloadService] in
            await offlineDownloadService?.handleDownloadQueueCompleted()
        }
        webSocketCoordinator.onArtworkInvalidation = { [weak self] ratingKey, typeString in
            let type: ArtworkType
            switch typeString {
            case "album": type = .album
            case "artist": type = .artist
            default: type = .album
            }
            guard let artworkLoader = self?.artworkLoader as? ArtworkLoader else { return }
            await artworkLoader.invalidateArtwork(ratingKey: ratingKey, type: type)
        }
    }

    @MainActor
    private func wireOfflineCallbacks() {
        let offlineDownloadService = activeOfflineDownloadService
        offlineDownloadService?.sharedPlaylistContents = {
            [weak cloudPlaylistService, cloudPlaylistResolverContext, settingsManager, libraryChanges] rowID in
            guard let cloudPlaylistService, let id = CloudPlaylistID(playlistRowID: rowID) else { return .unavailable }
            return await cloudPlaylistResolverContext.downloadContents(
                of: id, service: cloudPlaylistService, preferences: settingsManager.mergingPreferences,
                libraryChanges: libraryChanges
            )
        }
        offlineDownloadService?.committedSharedPlaylist = {
            [weak cloudPlaylistService, cloudPlaylistResolverContext] rowID in
            guard let cloudPlaylistService, let id = CloudPlaylistID(playlistRowID: rowID) else { return .unavailable }
            return await cloudPlaylistResolverContext.committedContents(of: id, service: cloudPlaylistService)
        }
        offlineDownloadService?.sharedPlaylistAccount = { [weak cloudPlaylistService] in
            guard let cloudPlaylistService, let generation = cloudPlaylistService.generation else { return nil }
            return cloudPlaylistService.account(generation: generation)
        }
        offlineDownloadService?.filterVisibleFavoriteTracks = { [accountManager, hiddenMediaStore] tracks in
            let source = accountManager.sourceConfigurationSnapshot
            let activeSourceFilter = source.hasAnySources || !source.isAuthoritative ? source : nil
            return LibraryVisibilityFiltering.visibleTracks(
                tracks,
                hiddenSourceCompositeKeys: [],
                sourceConfiguration: activeSourceFilter,
                hiddenMedia: hiddenMediaStore.snapshot
            )
        }
        offlineDownloadService?.observeFavoritesVisibility(
            hiddenMediaStore: hiddenMediaStore,
            accountManager: accountManager
        )
        cloudPlaylistService.onSavedCopyChanged = { [weak offlineDownloadService] in
            offlineDownloadService?.scheduleSharedPlaylistReconcile()
        }
        syncCoordinator.onRefreshRecoveryStarted = { [weak systemMediaIntegrationService] in
            await systemMediaIntegrationService?.refreshSiriCatalog() ?? false
        }
        syncCoordinator.onRefreshLibraryCommitted = { [weak offlineDownloadService, weak systemMediaIntegrationService] sourceKey, hasMaterialChanges in
            let offline = await offlineDownloadService?.reconcileAfterRefresh(
                librarySourceKeys: [sourceKey], playlistServerSourceKeys: []
            ) ?? false
            if hasMaterialChanges {
                let siri = await systemMediaIntegrationService?.refreshSiriCatalog() ?? false
                return offline && siri
            }
            return offline
        }
        syncCoordinator.onRefreshPlaylistsCommitted = { [weak offlineDownloadService, weak systemMediaIntegrationService] serverKey, hasMaterialChanges in
            let offline = await offlineDownloadService?.reconcileAfterRefresh(
                librarySourceKeys: [], playlistServerSourceKeys: [serverKey]
            ) ?? false
            if hasMaterialChanges {
                let siri = await systemMediaIntegrationService?.refreshSiriCatalog() ?? false
                return offline && siri
            }
            return offline
        }
        syncCoordinator.downloadedPlaylistServerSourceKeys = { [weak offlineDownloadService] in
            offlineDownloadService?.downloadedPlexPlaylistServerSourceKeys ?? []
        }
        syncCoordinator.onFavoritesRatingChanged = { [weak offlineDownloadService] in
            await offlineDownloadService?.reconcileFavoritesTargetIfEnabled()
        }
        offlineDownloadService?.observePlayback(playbackService.snapshots())
        syncCoordinator.shouldDeferForegroundHealthRefresh = { [weak offlineDownloadService] in
            offlineDownloadService?.shouldDeferForegroundHealthRefresh ?? false
        }
    }

    @MainActor
    private func wirePlaybackCallbacks() {
        let offlineDownloadService = activeOfflineDownloadService
        playbackService.setMutationCoordinator(mutationCoordinator)
        mutationCoordinator.cloudPlaylistService = cloudPlaylistService
        playbackService.onNetworkWorkPressureChanged = { [weak syncCoordinator, weak offlineDownloadService] low in
            syncCoordinator?.isPlaybackBufferLow = low
            Task { @MainActor in await offlineDownloadService?.setPlaybackBufferLow(low) }
        }
        playbackService.smartShuffleTwins = {
            [accountManager, libraryRepository, libraryVisibilityStore, settingsManager] tracks in
            let (preferences, sourceKeys) = await MainActor.run {
                let enabledKeys = accountManager.enabledSources().map(\.compositeKey)
                let hiddenKeys = libraryVisibilityStore.effectiveHiddenSourceCompositeKeys(
                    enabledSourceCompositeKeys: Set(enabledKeys)
                )
                return (
                    settingsManager.mergingPreferences,
                    enabledKeys.filter { !hiddenKeys.contains($0) }
                )
            }
            guard preferences.isEnabled, preferences.mergeTracks else { return [:] }
            var copies: [MergingProjection.TrackCopy] = []
            for sourceKey in sourceKeys {
                let metadata = (try? await libraryRepository.fetchTrackSyncMetadata(forSource: sourceKey)) ?? [:]
                for (trackId, track) in metadata {
                    guard let identity = EnsembleMergeIdentity.track(
                        title: track.title,
                        artist: track.artistName,
                        album: track.albumName,
                        trackNumber: track.trackNumber,
                        discNumber: track.discNumber,
                        duration: TimeInterval(track.duration) / 1000
                    ) else { continue }
                    copies.append(.init(sourceKey: sourceKey, trackId: trackId, identity: identity))
                }
            }
            return MergingProjection.trackTwins(of: tracks, among: copies, preferences: preferences)
        }
    }

    @MainActor
    private func wireArtworkCallbacks() {
        syncCoordinator.onConnectionsRefreshed = { [weak self] in
            await self?.artworkLoader.invalidateURLCache()
        }
        syncCoordinator.onTrackAlbumChanged = { [weak self] reparentedTracks in
            guard let artworkLoader = self?.artworkLoader as? ArtworkLoader else { return }
            await artworkLoader.invalidateArtwork(reparentedTracks.flatMap { info in
                [
                    ArtworkInvalidationInfo(
                        ratingKey: info.oldAlbumRatingKey,
                        type: .album,
                        reason: .metadataModified,
                        sourceCompositeKey: info.sourceCompositeKey
                    ),
                    ArtworkInvalidationInfo(
                        ratingKey: info.trackRatingKey,
                        type: .track,
                        reason: .metadataModified,
                        sourceCompositeKey: info.sourceCompositeKey
                    )
                ]
            })
        }
        syncCoordinator.onArtworkMetadataChanged = { [weak self] invalidations in
            guard let self, let artworkLoader = self.artworkLoader as? ArtworkLoader else { return }
            await artworkLoader.invalidateArtwork(invalidations)
            for info in invalidations {
                if info.reason == .removed, let sourceCompositeKey = info.sourceCompositeKey {
                    self.artworkDownloadManager.deleteArtwork(
                        ratingKey: info.ratingKey,
                        type: info.type,
                        sourceCompositeKey: sourceCompositeKey
                    )
                }
            }
        }
        syncCoordinator.sourceCacheCleanupService = sourceCacheCleanupService
    }

    @MainActor
    public func reconcileSyncOnForeground() async {
        guard !Self.automationFixtureIsActive else { return }
        await cloudSyncCoordinator.reconcileSyncOnForeground()
    }

    @MainActor
    public func runManualSync() async {
        guard !Self.automationFixtureIsActive else { return }
        await cloudSyncCoordinator.runManualSync()
    }

    @MainActor
    public func emitColdLaunchDiagnostics(
        playbackRestoreWasSuppressedForSiri: Bool = false
    ) async {
        await appBootstrapDiagnostics.emitColdLaunchSummary(
            playbackRestoreWasSuppressedForSiri: playbackRestoreWasSuppressedForSiri
        )
    }


}

extension DependencyContainer {
    /// The sources Stats counts: enabled, and not hidden by the active visibility profile or Focus filter.
    /// Stats follows library visibility, so a hidden library's listens return when it is shown again.
    @MainActor
    public func statsSources() -> [MusicSourceIdentifier] {
        let configuration = accountManager.sourceConfigurationSnapshot
        let hidden = libraryVisibilityStore.effectiveHiddenSourceCompositeKeys(enabledSourceCompositeKeys: configuration.enabledSourceKeys)
        return accountManager.enabledSources().filter {
            !LibraryVisibilityFiltering.isHiddenSourceKey($0.compositeKey, hiddenSourceCompositeKeys: hidden, sourceConfiguration: configuration)
        }
    }

    @MainActor
    public func statsSourceKeys() -> Set<String> { Set(statsSources().map(\.compositeKey)) }

    @MainActor
    public func statsSourcesAreCurrent(_ sources: Set<String>) -> Bool {
        let configuration = accountManager.sourceConfigurationSnapshot
        let current = statsSourceKeys()
        return sources.allSatisfy { current.contains($0) || !configuration.isAuthoritative(for: $0) }
    }

    @MainActor
    public func statsSourcesAreSettled(_ sources: Set<String>) -> Bool {
        let configuration = accountManager.sourceConfigurationSnapshot
        return sources.union(statsSourceKeys()).allSatisfy { configuration.isAuthoritative(for: $0) }
    }
}
