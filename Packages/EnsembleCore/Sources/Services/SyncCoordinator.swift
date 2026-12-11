import AsyncAlgorithms
import Combine
import EnsembleCloud
import EnsembleAPI
import EnsemblePersistence
import EnsembleSupport
import Foundation
#if os(iOS) || os(tvOS)
import MusicKit
#endif

public enum AppleMusicConnectError: LocalizedError {
    case accessDenied
    case subscriptionRequired

    public var errorDescription: String? {
        switch self {
        case .accessDenied: "Allow Apple Music access in Settings to add this source."
        case .subscriptionRequired: "An active Apple Music subscription is required."
        }
    }
}

/// The user-visible result of syncing one configured music source.
public enum MusicSourceSyncOutcome: Sendable, Equatable {
    case success
    /// Everything read was committed, but some of it could not be read or proven complete. The next
    /// pass retries it, so a caller that tracks completion must not treat the source as done.
    case partial(message: String)
    case failure(message: String)
}

public struct PlaylistMutationResult: Sendable {
    public let addedCount: Int
    public let skippedCount: Int

    public init(addedCount: Int, skippedCount: Int) {
        self.addedCount = addedCount
        self.skippedCount = skippedCount
    }
}

public struct SyncContentChange: Sendable, Equatable {
    public let source: MusicSourceIdentifier
    public let libraryResult: LibrarySyncResult?
    public let playlistResult: PlaylistSyncResult?
    public let syncedAt: Date

    public init(
        source: MusicSourceIdentifier,
        libraryResult: LibrarySyncResult? = nil,
        playlistResult: PlaylistSyncResult? = nil,
        syncedAt: Date
    ) {
        self.source = source
        self.libraryResult = libraryResult
        self.playlistResult = playlistResult
        self.syncedAt = syncedAt
    }

    public var affectsLibraryBrowse: Bool {
        libraryResult?.hasMaterialChanges == true
    }

    public var affectsPlaylists: Bool {
        playlistResult?.hasMaterialChanges == true
    }

    public var hasMaterialChanges: Bool {
        affectsLibraryBrowse || affectsPlaylists
    }
}

public enum PlaylistMutationError: LocalizedError, Equatable {
    case invalidSource
    case playlistNotFound
    case smartPlaylistReadOnly
    case emptySelection
    case emptyTitle
    case duplicateName
    case incompletePlaylistContents
    case trackNotInPlaylist
    case trackNeedsPlaylistPage
    case detailsUnsupported
    case coverNotSaved

    public var errorDescription: String? {
        switch self {
        case .invalidSource:
            return "Could not determine a valid music source for this action."
        case .playlistNotFound:
            return "Playlist not found."
        case .smartPlaylistReadOnly:
            return "Smart playlists are read-only."
        case .emptySelection:
            return "None of these songs can be added there."
        case .emptyTitle:
            return "Playlist name cannot be empty."
        case .duplicateName:
            return "A playlist with that name already exists in this source."
        case .incompletePlaylistContents:
            return "This playlist contains tracks from disabled libraries. Re-enable them before editing the playlist."
        case .trackNotInPlaylist:
            return "Track is no longer in this playlist."
        case .trackNeedsPlaylistPage:
            return "Ensemble can’t be sure which playlist entry to remove. Remove the song on the playlist page."
        case .detailsUnsupported:
            return "This source can’t change a playlist’s description or cover."
        case .coverNotSaved:
            return "The other changes were saved, but the cover couldn’t be changed."
        }
    }
}

/// Coordinates syncing across all configured music sources
@MainActor
@Observable
public final class SyncCoordinator {
    private struct ActiveSourceSync {
        let id: UUID
        let task: Task<MusicSourceSyncOutcome, Never>
    }

    private struct ActiveSourceLibraryAdd {
        let id: UUID
        let task: Task<MusicSourceLibraryAddOutcome, Error>
    }

    private struct ActiveSourcePersistenceWork {
        let registration: ConfiguredSourceProvider
        let lease: SourcePersistenceLease
    }

    private struct SourcePersistenceOperation {
        let work: [ActiveSourcePersistenceWork]

        var providers: [String: MusicSourceConnector] {
            Dictionary(uniqueKeysWithValues: work.map {
                ($0.registration.provider.sourceIdentifier.compositeKey, $0.registration.provider)
            })
        }
    }


    public private(set) var sourceStatuses: [MusicSourceIdentifier: MusicSourceStatus] = [:] {
        didSet { publishSnapshot() }
    }
    public private(set) var isSyncing = false {
        didSet { publishSnapshot() }
    }
    public var isPlaybackBufferLow = false
    public private(set) var isOffline = false {
        didSet { publishSnapshot() }
    }
    public private(set) var lastPlaylistTarget: LastPlaylistTarget? {
        didSet { publishSnapshot() }
    }
    /// Set when health checks complete so dependent services can react.
    public private(set) var lastHealthCheckCompletion: Date? {
        didSet { publishSnapshot() }
    }
    /// Narrow sync output for consumers that care about actual data changes, not transport churn.
    public private(set) var lastContentChange: SyncContentChange? {
        didSet {
            if let lastContentChange { emit(.contentChanged(lastContentChange)) }
        }
    }
    /// Set after the launch-triggered sync finishes so browse surfaces can do a one-shot refresh.
    public private(set) var lastStartupSyncCompletion: Date? {
        didSet { publishSnapshot() }
    }

    /// Sync state other services and views watch.
    public struct Snapshot: Equatable, Sendable {
        public var sourceStatuses: [MusicSourceIdentifier: MusicSourceStatus]
        public var isSyncing: Bool
        public var isOffline: Bool
        public var lastPlaylistTarget: LastPlaylistTarget?
        public var lastHealthCheckCompletion: Date?
        public var lastStartupSyncCompletion: Date?
    }

    /// Things that happen during sync, as opposed to state that holds.
    public enum Event: Sendable {
        case contentChanged(SyncContentChange)
        /// A server's playlists were refreshed from the server.
        case playlistsRefreshed(serverSourceKey: String)
        /// A playlist was renamed in the local cache after a mutation.
        case playlistRenamedLocally(sourceKey: String)
        /// A removed source's cached data was cleaned up.
        case sourceCleanedUp(sourceKey: String)
    }

    public var snapshot: Snapshot {
        Snapshot(
            sourceStatuses: sourceStatuses,
            isSyncing: isSyncing,
            isOffline: isOffline,
            lastPlaylistTarget: lastPlaylistTarget,
            lastHealthCheckCompletion: lastHealthCheckCompletion,
            lastStartupSyncCompletion: lastStartupSyncCompletion
        )
    }
    @ObservationIgnored private let snapshotBroadcast = Broadcast<Snapshot>()
    @ObservationIgnored private let eventBroadcast = Broadcast<Event>()
    @ObservationIgnored private var publishedSnapshot: Snapshot?

    /// The current snapshot, then each change.
    public func snapshots() -> AsyncStream<Snapshot> {
        snapshotBroadcast.stream(startingWith: snapshot)
    }

    /// Events from now on.
    public func events() -> AsyncStream<Event> {
        eventBroadcast.stream()
    }

    /// Content changes from now on.
    public func contentChanges() -> AsyncCompactMapSequence<AsyncStream<Event>, SyncContentChange> {
        events().compactMap { event in
            guard case let .contentChanged(change) = event else { return nil }
            return change
        }
    }

    private func publishSnapshot() {
        let current = snapshot
        guard current != publishedSnapshot else { return }
        publishedSnapshot = current
        snapshotBroadcast.send(current)
    }

    public let accountManager: AccountManager
    public let networkMonitor: NetworkMonitor
    public let serverHealthChecker: ServerHealthChecker
    private let libraryRepository: LibraryRepositoryProtocol
    private let playlistRepository: PlaylistRepositoryProtocol
    private let syncCursorRepository: SyncCursorRepositoryProtocol?
    private let libraryWriter: LibraryWriter
    private let artworkDownloadManager: ArtworkDownloadManagerProtocol
    private let refreshOrchestrator: RefreshOrchestrator
    private let playlistRefreshController: PlaylistRefreshController
    private let webSocketSyncController: WebSocketSyncController
    internal private(set) var periodicSyncTimer: Timer?
    private var periodicSyncTask: Task<Void, Never>?
    private var periodicLibrarySyncInterval: TimeInterval = 60 * 60
    private var lastPeriodicLibrarySyncAt: Date?
    private static let downloadedPlaylistRefreshInterval: TimeInterval = 5 * 60
    private var lastObservedNetworkState: NetworkState
    private var hasCompletedInitialNetworkTransition = false
    private var syncProviders: [String: MusicSourceConnector] = [:]  // keyed by compositeKey
    private var syncProviderRevisions: [String: SourceProviderRevision] = [:]
    private var providerRegistrationRevision: UInt64 = 0
    private var enforcesSourceConfigurationForProviders = true
    /// Internal so tests can observe a cleanup waiting on the fence.
    let sourcePersistenceFence = SourcePersistenceFence()
    private var activeSourceSyncs: [String: ActiveSourceSync] = [:]
    /// Awaited follow-up work for a committed refresh phase, wired by DI.
    public var onRefreshRecoveryStarted: (() async -> Bool)?
    public var onRefreshLibraryCommitted: ((String, Bool) async -> Bool)?
    public var onRefreshPlaylistsCommitted: ((String, Bool) async -> Bool)?

    private struct PendingBackgroundRefresh: Codable {
        var sourceKeys: Set<String>
    }

    private var backgroundRefreshHandoffURL: URL {
        EnsembleDirectories.applicationSupport
            .appendingPathComponent("Ensemble/background-refresh-pending.json")
    }

    public var hasPendingBackgroundRefresh: Bool {
        FileManager.default.fileExists(atPath: backgroundRefreshHandoffURL.path)
    }

    public var pendingBackgroundRefreshSourceCount: Int {
        (try? loadPendingBackgroundRefresh().sourceKeys.count) ?? 0
    }

    private func loadPendingBackgroundRefresh() throws -> PendingBackgroundRefresh {
        guard hasPendingBackgroundRefresh else { return .init(sourceKeys: []) }
        return try JSONDecoder().decode(PendingBackgroundRefresh.self, from: Data(contentsOf: backgroundRefreshHandoffURL))
    }

    private func savePendingBackgroundRefresh(_ pending: PendingBackgroundRefresh) throws {
        try FileManager.default.createDirectory(at: backgroundRefreshHandoffURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(pending).write(to: backgroundRefreshHandoffURL, options: .atomic)
    }

    /// Persist intent before a background attempt so expiration or termination is recoverable.
    public func requestBackgroundRefresh() throws {
        var pending = (try? loadPendingBackgroundRefresh()) ?? .init(sourceKeys: [])
        pending.sourceKeys.formUnion(accountManager.sourceConfigurationSnapshot.enabledSourceKeys)
        try savePendingBackgroundRefresh(pending)
        EnsembleLogger.info("Background refresh handoff saved sources=\(pending.sourceKeys.count)")
    }

    /// A warm foreground activation may arrive while the background attempt is
    /// still unwinding. Wait for its owned sync, then retry the durable handoff.
    public func resumePendingBackgroundRefresh() async {
        while hasPendingBackgroundRefresh, isSyncing {
            do { try await Task.sleep(nanoseconds: 200_000_000) }
            catch { return }
        }
        guard hasPendingBackgroundRefresh, !Task.isCancelled else { return }
        EnsembleLogger.info("Resuming background refresh handoff in foreground")
        // Sources completed in background may have changed again before opening.
        // Preserve startup freshness while reusing their incremental cursors.
        do { try requestBackgroundRefresh() }
        catch {
            EnsembleLogger.error("Could not prepare foreground refresh recovery: \(error.localizedDescription)")
            return
        }
        // Previously committed data may still owe Siri publication even when
        // the next provider delta is empty. Prepare it once before recovery.
        guard await onRefreshRecoveryStarted?() ?? true, !Task.isCancelled else {
            EnsembleLogger.info("Background refresh recovery deferred until Siri catalog preparation succeeds")
            return
        }
        do { try await refreshPendingBackgroundSources() }
        catch { EnsembleLogger.info("Background refresh recovery remains pending: \(error.localizedDescription)") }
    }

    /// Refresh current endpoint availability without the one-shot launch guard.
    public func refreshBackgroundEndpoints() async {
        let states = serverHealthChecker.serverStates
        let started = Date()
        let summary = await runHealthChecks(forceServerRefresh: false, eligibleServerKeys: enabledServerKeysForHealthChecks())
        await completeHealthRefresh(preCheckStates: states, reasonDescription: "background refresh",
                                    summary: summary, startedAt: started,
                                    completionMessage: "Background endpoint refresh finished")
    }

    /// Refresh each outstanding source; successful phases publish follow-up work immediately.
    public func refreshPendingBackgroundSources() async throws {
        var pending = (try? loadPendingBackgroundRefresh()) ?? .init(sourceKeys: [])
        let registrations = configuredSourceProviderRegistrations
        // A cold background launch can precede provider hydration. The empty handoff
        // still requests a pass over the configured sources on the next launch.
        if pending.sourceKeys.isEmpty {
            pending.sourceKeys.formUnion(registrations.map { $0.provider.sourceIdentifier.compositeKey })
            try savePendingBackgroundRefresh(pending)
        }
        guard !registrations.isEmpty else {
            let configuration = accountManager.sourceConfigurationSnapshot
            if configuration.isAuthoritative, configuration.enabledSourceKeys.isEmpty {
                try FileManager.default.removeItem(at: backgroundRefreshHandoffURL)
                return
            }
            throw BackgroundRefreshIncompleteError(message: "Refresh deferred until source configuration is available.")
        }
        guard !isOffline, !isSyncing else {
            throw BackgroundRefreshIncompleteError(message: "Refresh deferred while offline or another sync is active.")
        }
        let dates = (try? await libraryRepository.fetchMusicSources()) ?? []
        let lastSyncDates = Dictionary(uniqueKeysWithValues: dates.map { ($0.compositeKey, $0.lastSyncedAt ?? .distantPast) })
        let ordered = registrations.sorted {
            let lhs = $0.provider.sourceIdentifier, rhs = $1.provider.sourceIdentifier
            // Serve Plex's quick deltas before potentially slow MusicKit inventory work.
            if lhs.type != rhs.type { return lhs.type == .plex }
            let lhsDate = lastSyncDates[lhs.compositeKey] ?? .distantPast
            let rhsDate = lastSyncDates[rhs.compositeKey] ?? .distantPast
            if lhsDate != rhsDate { return lhsDate < rhsDate }
            return lhs.compositeKey < rhs.compositeKey
        }
        isSyncing = true
        defer { isSyncing = false }
        var failures: [String] = []
        var completedPlaylistServers = Set<String>()
        for registration in ordered {
            let source = registration.provider.sourceIdentifier
            guard pending.sourceKeys.contains(source.compositeKey) else { continue }
            try RefreshExecution.checkCancellation()
            guard activeSourceSyncs[source.compositeKey] == nil else {
                failures.append("An existing source sync owns this work.")
                continue
            }
            var lastSyncDate = await loadLastSyncDate(for: source)
            if await sourceNeedsGenreMetadataRepair(source)
                || lastSyncDate.map({ Date().timeIntervalSince($0) > 24 * 60 * 60 }) == true {
                lastSyncDate = nil
            }
            var followUpSucceeded = true
            let libraryCommitted: (LibrarySyncResult) async -> Void = { [self] result in
                publishCommittedLibraryChangesIfNeeded(result, source: source)
                let succeeded = await onRefreshLibraryCommitted?(source.compositeKey, result.hasMaterialChanges) ?? true
                followUpSucceeded = followUpSucceeded && succeeded
                EnsembleLogger.info("Background refresh phase=library completed=true followUp=\(succeeded)")
            }
            let playlistsCommitted: (PlaylistSyncResult) async -> Void = { [self] result in
                let serverKey = MediaSourceIdentity.serverSourceKey(for: source)
                let succeeded = await onRefreshPlaylistsCommitted?(serverKey, result.hasMaterialChanges) ?? true
                followUpSucceeded = followUpSucceeded && succeeded
                if succeeded && !result.isPartial && !result.rejectedAsStale { completedPlaylistServers.insert(serverKey) }
                EnsembleLogger.info("Background refresh phase=playlists completed=true followUp=\(succeeded)")
            }
            let shouldSyncPlaylists = !completedPlaylistServers.contains(MediaSourceIdentity.serverSourceKey(for: source))
            let attempt: @MainActor @Sendable () async -> MusicSourceSyncOutcome = { [self] in
                await runSourceSyncSingleFlight(source: source, joinExisting: false) {
                    if let lastSyncDate {
                        return await self.syncIncrementalSource(
                            registration, source: source, lastSyncDate: lastSyncDate,
                            shouldSyncPlaylists: shouldSyncPlaylists, logTimings: false, cacheArtworkAfterSync: false,
                            libraryCommitted: libraryCommitted, playlistsCommitted: playlistsCommitted
                        )
                    }
                    return await self.syncFullSource(
                        registration, source: source, shouldSyncPlaylists: shouldSyncPlaylists,
                        publishGlobalSyncState: false, libraryProgressWeight: 0.9,
                        playlistProgressBase: 0.9, playlistProgressWeight: 0.1,
                        cacheArtworkAfterLibrarySync: false,
                        libraryCommitted: libraryCommitted, playlistsCommitted: playlistsCommitted
                    )
                }
            }
            let outcome: MusicSourceSyncOutcome
            if RefreshExecution.deadline != nil {
                outcome = await RefreshExecution.withBudget(6, operation: attempt)
            } else {
                outcome = await attempt()
            }
            switch outcome {
            case .success where followUpSucceeded && !Task.isCancelled:
                // Preserve requests added while this source was being refreshed.
                pending = try loadPendingBackgroundRefresh()
                pending.sourceKeys.remove(source.compositeKey)
                try savePendingBackgroundRefresh(pending)
            case .success:
                failures.append("Committed source data still needs Siri or offline reconciliation.")
            case .partial(let message), .failure(let message):
                failures.append(message)
            }
        }
        pending = try loadPendingBackgroundRefresh()
        pending.sourceKeys = pending.sourceKeys.filter {
            accountManager.sourceConfigurationSnapshot.shouldPreserveSourceKey($0)
        }
        if pending.sourceKeys.isEmpty, !Task.isCancelled {
            try FileManager.default.removeItem(at: backgroundRefreshHandoffURL)
            EnsembleLogger.info("Background refresh handoff cleared")
        } else {
            try savePendingBackgroundRefresh(pending)
            throw BackgroundRefreshIncompleteError(message: "Refresh pending sources=\(pending.sourceKeys.count), failures=\(failures.count).")
        }
    }
    private var activeSourceLibraryAdds: [String: ActiveSourceLibraryAdd] = [:]
    private var providerResolver: SyncProviderResolver {
        SyncProviderResolver(providers: syncProviders)
    }
    private var cancellables = Set<AnyCancellable>()
    private var subscriptions: [StreamSubscription] = []
    private var isCheckingHealth = false
    private var enabledServerKeysSnapshot = Set<String>()
    /// Timestamp of last sourceStatuses progress update per source — used to throttle
    /// snapshot updates during sync so SwiftUI doesn't re-render on every item.
    private var lastProgressUpdateTime: [MusicSourceIdentifier: CFAbsoluteTime] = [:]
    private let progressThrottleInterval: CFAbsoluteTime = 0.2  // 200ms
    private static let lastPlaylistIdKey = "NowPlaying.LastPlaylist.ID"
    private static let lastPlaylistTitleKey = "NowPlaying.LastPlaylist.Title"
    private static let lastPlaylistSourceKey = "NowPlaying.LastPlaylist.SourceKey"
    private static let lastPlaylistTargetsByServerKey = "NowPlaying.LastPlaylist.ByServer"
    private var lastPlaylistTargetsByServer: [String: LastPlaylistTarget]
    internal var refreshServerPlaylistsHandlerForTesting: ((String) async -> Void)?
    internal var nowProviderForTesting: () -> Date = { Date() }
    internal static let fullSizeArtworkCacheDimension = ArtworkSize.detail.requestPixelDimension

    /// Closure called when API client connections are refreshed (e.g., after network change).
    /// Used by ArtworkLoader to invalidate stale URL cache entries.
    public var onConnectionsRefreshed: (() async -> Void)? {
        didSet { serverHealthChecker.onConnectionsChanged = onConnectionsRefreshed }
    }
    /// Supplies Plex servers that currently own at least one downloaded playlist.
    public var downloadedPlaylistServerSourceKeys: (() -> Set<String>)?
    /// Signal fired after a rating change so the favorites download target can reconcile.
    public var onFavoritesRatingChanged: (() async -> Void)?
    /// Optional load-aware gate for foreground health refreshes. DependencyContainer
    /// wires this to the download/playback stack so nonessential probes can defer
    /// while the app is actively protecting playback.
    public var shouldDeferForegroundHealthRefresh: (() -> Bool)?

    /// Called after sync when tracks have been reparented (album changed).
    /// Used by ArtworkLoader to invalidate stale artwork for affected albums.
    public var onTrackAlbumChanged: (([TrackReparentInfo]) async -> Void)?
    /// Called after sync when album or artist artwork metadata changed.
    public var onArtworkMetadataChanged: (([ArtworkInvalidationInfo]) async -> Void)?

    /// Worker that owns source-specific cache and file cleanup outside the coordinator's UI-facing actor.
    public var sourceCacheCleanupService: SourceCacheCleaning?
    internal var healthCheckRunnerForTesting: ((Bool, Set<String>) async -> ServerHealthChecker.CheckSummary)?
    internal var sourceLibraryAddHandlerForTesting: ((String) async throws -> MusicSourceLibraryAddOutcome)?
    internal var sourceLibraryAddDidCoalesceForTesting: (() -> Void)?

    internal func setSyncProvidersForTesting(
        _ providers: [String: MusicSourceConnector],
        enforceSourceConfiguration: Bool = false
    ) {
        syncProviders = providers
        registerCurrentProviders(
            enforceSourceConfiguration: enforceSourceConfiguration,
            preserveUnchangedRevisions: false
        )
    }

    internal var configuredSourceProviders: [MusicSourceConnector] {
        syncProviders.values.sorted {
            $0.sourceIdentifier.compositeKey < $1.sourceIdentifier.compositeKey
        }
    }

    internal var configuredSourceProviderRegistrations: [ConfiguredSourceProvider] {
        configuredSourceProviders.compactMap { provider in
            guard let revision = syncProviderRevisions[provider.sourceIdentifier.compositeKey] else {
                return nil
            }
            return ConfiguredSourceProvider(provider: provider, revision: revision)
        }
    }

    @ObservationIgnored private let libraryChanges: LibraryChanges?
    /// Imports each source's play history after its sync.
    @ObservationIgnored private let listeningHistoryImporter: ListeningHistoryImporter?
    /// Turns a source's play-count rises into listens as its library syncs.
    @ObservationIgnored private let listeningPlayCountImporter: ListeningPlayCountImporter?

    public init(
        accountManager: AccountManager,
        libraryRepository: LibraryRepositoryProtocol,
        playlistRepository: PlaylistRepositoryProtocol,
        syncCursorRepository: SyncCursorRepositoryProtocol? = nil,
        pendingMutationRepository: PendingMutationRepositoryProtocol? = nil,
        artworkDownloadManager: ArtworkDownloadManagerProtocol,
        networkMonitor: NetworkMonitor,
        serverHealthChecker: ServerHealthChecker,
        libraryChanges: LibraryChanges? = nil,
        listeningHistoryImporter: ListeningHistoryImporter? = nil,
        listeningPlayCountImporter: ListeningPlayCountImporter? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.listeningHistoryImporter = listeningHistoryImporter
        self.listeningPlayCountImporter = listeningPlayCountImporter
        self.accountManager = accountManager
        self.libraryRepository = libraryRepository
        self.playlistRepository = playlistRepository
        self.syncCursorRepository = syncCursorRepository
        self.libraryWriter = LibraryWriter(
            libraryRepository: libraryRepository,
            playlistRepository: playlistRepository,
            syncCursorRepository: syncCursorRepository,
            pendingMutationRepository: pendingMutationRepository
        )
        self.artworkDownloadManager = artworkDownloadManager
        self.networkMonitor = networkMonitor
        self.serverHealthChecker = serverHealthChecker
        self.refreshOrchestrator = RefreshOrchestrator()
        self.playlistRefreshController = PlaylistRefreshController()
        self.webSocketSyncController = WebSocketSyncController()
        self.lastObservedNetworkState = networkMonitor.networkState
        self.lastPlaylistTargetsByServer = Self.loadLastPlaylistTargetsByServer()
        self.lastPlaylistTarget = Self.loadLastPlaylistTarget()

        applyNetworkState(networkMonitor.networkState)
        // Observe network state changes
        setupNetworkMonitoring()
        enabledServerKeysSnapshot = enabledServerKeysForHealthChecks()
        setupSourceConfigurationMonitoring()

    }

    /// Rebuild sync providers from current account configuration
    public func refreshProviders() {
        syncProviders.removeAll()

        #if os(iOS) || os(tvOS)
        if accountManager.isAppleMusicEnabled {
            if #available(iOS 18, *) {
                let provider = AppleMusicConnector()
                syncProviders[MusicSourceIdentifier.appleMusic.compositeKey] = provider
                if sourceStatuses[.appleMusic] == nil {
                    sourceStatuses[.appleMusic] = MusicSourceStatus(connectionState: .connected(url: "music://local"))
                }
            }
        } else {
            sourceStatuses.removeValue(forKey: .appleMusic)
        }
        #endif

        for account in accountManager.plexAccounts {
            for server in account.servers {
                guard let apiClient = accountManager.makeAPIClient(accountId: account.id, serverId: server.id) else {
                    continue
                }

                for library in server.libraries where library.isEnabled {
                    let sourceId = MusicSourceIdentifier(
                        type: .plex,
                        accountId: account.id,
                        serverId: server.id,
                        libraryId: library.key
                    )

                    let provider = PlexConnector(
                        sourceIdentifier: sourceId,
                        apiClient: apiClient,
                        sectionKey: library.key,
                        enabledSectionKeys: server.libraries.filter(\.isEnabled).map(\.key),
                        isServerOwner: server.owned
                    )

                    syncProviders[sourceId.compositeKey] = provider

                    // Initialize status with last sync timestamp if available
                    if sourceStatuses[sourceId] == nil {
                        Task {
                            let syncStatus: MusicSourceStatus.SyncStatus
                            if let lastSyncDate = await loadLastSyncDate(for: sourceId) {
                                syncStatus = .lastSynced(lastSyncDate)
                            } else {
                                syncStatus = .idle
                            }
                            sourceStatuses[sourceId] = MusicSourceStatus(
                                syncStatus: syncStatus,
                                connectionState: .unknown
                            )
                        }
                    }
                }
            }
        }
        registerCurrentProviders(
            enforceSourceConfiguration: true,
            preserveUnchangedRevisions: true
        )
    }

    private func registerCurrentProviders(
        enforceSourceConfiguration: Bool,
        preserveUnchangedRevisions: Bool
    ) {
        let previousRevisions = syncProviderRevisions
        enforcesSourceConfigurationForProviders = enforceSourceConfiguration
        syncProviderRevisions = Dictionary(uniqueKeysWithValues: syncProviders.keys.sorted().map { sourceKey in
            let sourceConfigurationRevision = accountManager.sourceConfigurationRevision(forSourceKey: sourceKey)
            if preserveUnchangedRevisions,
               let previousRevision = previousRevisions[sourceKey],
               previousRevision.sourceConfiguration == sourceConfigurationRevision {
                return (sourceKey, previousRevision)
            }
            providerRegistrationRevision &+= 1
            return (
                sourceKey,
                SourceProviderRevision(
                    sourceConfiguration: sourceConfigurationRevision,
                    providerRegistration: providerRegistrationRevision
                )
            )
        })
    }

    private func isCurrentProviderRevision(
        _ revision: SourceProviderRevision,
        sourceKey: String
    ) -> Bool {
        guard syncProviderRevisions[sourceKey] == revision else { return false }
        guard enforcesSourceConfigurationForProviders else { return true }
        let sourceConfiguration = accountManager.sourceConfigurationSnapshot
        return sourceConfiguration.shouldPreserveSourceKey(sourceKey)
            && accountManager.sourceConfigurationRevision(forSourceKey: sourceKey) == revision.sourceConfiguration
    }

    internal func beginSourcePersistenceWork(
        sourceKey: String,
        revision: SourceProviderRevision
    ) -> SourcePersistenceLease? {
        guard isCurrentProviderRevision(revision, sourceKey: sourceKey) else { return nil }
        return sourcePersistenceFence.begin(sourceKey: sourceKey)
    }

    internal func isSourcePersistenceWorkCurrent(
        sourceKey: String,
        revision: SourceProviderRevision,
        lease: SourcePersistenceLease
    ) -> Bool {
        isCurrentProviderRevision(revision, sourceKey: sourceKey)
            && sourcePersistenceFence.isCurrent(lease)
    }

    internal func finishSourcePersistenceWork(_ lease: SourcePersistenceLease) {
        sourcePersistenceFence.finish(lease)
    }

    /// Joins non-sync persistence work to the current provider registration so
    /// explicit source cleanup waits for it before performing the final purge.
    internal func beginCurrentSourcePersistenceWork(
        sourceKey: String
    ) -> SourcePersistenceWorkHandle? {
        beginCurrentSourcePersistenceWork(sourceKeys: [sourceKey])
    }

    /// Joins one write to every source it references. Library keys require an
    /// exact current provider; only genuinely server-scoped providers may span
    /// their enabled libraries.
    internal func beginCurrentSourcePersistenceWork(
        sourceKeys: Set<String>
    ) -> SourcePersistenceWorkHandle? {
        guard !sourceKeys.isEmpty else { return nil }
        let registrations = configuredSourceProviderRegistrations
        var requiredRegistrations: [String: ConfiguredSourceProvider] = [:]
        var serverSourceKeys = Set<String>()

        for sourceKey in sourceKeys {
            guard let identity = MediaSourceIdentity.parse(sourceKey) else { return nil }
            if !identity.isServerScoped {
                guard let exactRegistration = registrations.first(where: {
                    $0.provider.sourceIdentifier.compositeKey == sourceKey
                }) else {
                    return nil
                }
                requiredRegistrations[sourceKey] = exactRegistration
                continue
            }

            guard identity.sourceType.capabilities.playlistsAreServerScoped else { return nil }
            let matchingRegistrations = registrations.filter {
                MediaSourceIdentity.isSameServer(
                    $0.provider.sourceIdentifier.compositeKey,
                    sourceKey
                )
            }
            guard !matchingRegistrations.isEmpty else { return nil }
            for registration in matchingRegistrations {
                requiredRegistrations[registration.provider.sourceIdentifier.compositeKey] = registration
            }
            serverSourceKeys.insert(sourceKey)
        }

        guard let operation = beginSourcePersistenceOperation(
            registrations: Array(requiredRegistrations.values)
        ) else {
            return nil
        }
        var leases = operation.work.map(\.lease)

        for sourceKey in serverSourceKeys.sorted() {
            guard let serverLease = sourcePersistenceFence.begin(sourceKey: sourceKey) else {
                leases.forEach(finishSourcePersistenceWork)
                return nil
            }
            leases.append(serverLease)
        }
        return SourcePersistenceWorkHandle(leases: leases)
    }

    internal func finishSourcePersistenceWork(_ handle: SourcePersistenceWorkHandle) {
        handle.leases.forEach(finishSourcePersistenceWork)
    }

    internal func isSourcePersistenceWorkCurrent(_ handle: SourcePersistenceWorkHandle) -> Bool {
        handle.leases.allSatisfy(sourcePersistenceFence.isCurrent)
    }

    private func beginSourcePersistenceOperation(
        sourceKey: String
    ) -> SourcePersistenceOperation? {
        let registrations = configuredSourceProviderRegistrations
        let exactMatches = registrations.filter {
            $0.provider.sourceIdentifier.compositeKey == sourceKey
        }
        let candidates: [ConfiguredSourceProvider]
        if !exactMatches.isEmpty {
            candidates = exactMatches
        } else {
            candidates = registrations.filter {
                MediaSourceIdentity.isSameServer(
                    $0.provider.sourceIdentifier.compositeKey,
                    sourceKey
                )
            }
        }
        return beginSourcePersistenceOperation(registrations: candidates)
    }

    private func beginSourcePersistenceOperation(
        registrations: [ConfiguredSourceProvider]
    ) -> SourcePersistenceOperation? {
        guard !registrations.isEmpty else { return nil }
        var activeWork: [ActiveSourcePersistenceWork] = []
        for registration in registrations {
            let sourceKey = registration.provider.sourceIdentifier.compositeKey
            guard let lease = beginSourcePersistenceWork(
                sourceKey: sourceKey,
                revision: registration.revision
            ) else {
                activeWork.forEach { finishSourcePersistenceWork($0.lease) }
                return nil
            }
            activeWork.append(ActiveSourcePersistenceWork(registration: registration, lease: lease))
        }
        return SourcePersistenceOperation(work: activeWork)
    }

    private func isSourcePersistenceOperationCurrent(_ operation: SourcePersistenceOperation) -> Bool {
        operation.work.allSatisfy { work in
            let sourceKey = work.registration.provider.sourceIdentifier.compositeKey
            return isSourcePersistenceWorkCurrent(
                sourceKey: sourceKey,
                revision: work.registration.revision,
                lease: work.lease
            )
        }
    }

    private func finishSourcePersistenceOperation(_ operation: SourcePersistenceOperation) {
        operation.work.forEach { finishSourcePersistenceWork($0.lease) }
    }

    /// Where the next incremental window starts. lastSyncedAt is stamped when a
    /// sync finishes, so changes made while it ran would fall outside a window
    /// starting there; the library cursor records when that sync's query began.
    private func loadLastSyncDate(for sourceId: MusicSourceIdentifier) async -> Date? {
        guard let sources = try? await libraryRepository.fetchMusicSources(),
              let finishedAt = sources.first(where: { $0.compositeKey == sourceId.compositeKey })?.lastSyncedAt
        else { return nil }
        guard let cursor = try? await syncCursorRepository?.fetchCursor(
            scopeKey: sourceId.compositeKey,
            scopeType: .library
        ), let startedAt = [cursor.lastIncrementalSyncAt, cursor.lastFullSyncAt].compactMap({ $0 }).max()
        else { return finishedAt }
        return min(finishedAt, startedAt)
    }

    /// Sync all enabled sources
    public func syncAll() async {
        let registrations = configuredSourceProviderRegistrations
        await syncAll(registrations: registrations)
    }

    /// Sync a single source and report whether every required phase completed.
    @discardableResult
    public func sync(source: MusicSourceIdentifier) async -> MusicSourceSyncOutcome {
        let registrations = configuredSourceProviderRegistrations
        return await syncSingleSource(source, registrations: registrations, publishGlobalSyncState: true)
    }

    private func runSourceSyncSingleFlight(
        source: MusicSourceIdentifier,
        joinExisting: Bool = true,
        operation: @escaping @MainActor () async -> MusicSourceSyncOutcome
    ) async -> MusicSourceSyncOutcome {
        let sourceKey = source.compositeKey
        if let activeSync = activeSourceSyncs[sourceKey] {
            guard joinExisting else {
                return .failure(message: "Refresh deferred while an existing source sync owns this work.")
            }
            return await activeSync.task.value
        }

        let id = UUID()
        let task = Task { @MainActor in
            while self.isPlaybackBufferLow {
                do { try await Task.sleep(nanoseconds: 250_000_000) }
                catch { return MusicSourceSyncOutcome.failure(message: "Sync was cancelled.") }
            }
            guard !Task.isCancelled else {
                return MusicSourceSyncOutcome.failure(message: "Sync was cancelled.")
            }
            return await operation()
        }
        activeSourceSyncs[sourceKey] = ActiveSourceSync(id: id, task: task)

        let outcome = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            // Only the creator owns cancellation; callers joining above do not.
            task.cancel()
        }
        if activeSourceSyncs[sourceKey]?.id == id {
            if case .failure(let message) = outcome,
               let status = sourceStatuses[source],
               case .syncing = status.syncStatus,
               accountManager.sourceConfigurationSnapshot.shouldPreserveSourceKey(sourceKey) {
                sourceStatuses[source] = MusicSourceStatus(
                    syncStatus: .error(message),
                    connectionState: effectiveConnectionState(for: status.connectionState)
                )
            }
            activeSourceSyncs.removeValue(forKey: sourceKey)
        }
        return outcome
    }

    private func cancelSourceSync(_ source: MusicSourceIdentifier) async {
        let sourceKey = source.compositeKey
        guard let activeSync = activeSourceSyncs[sourceKey] else { return }
        activeSync.task.cancel()
        _ = await activeSync.task.value
        if activeSourceSyncs[sourceKey]?.id == activeSync.id {
            activeSourceSyncs.removeValue(forKey: sourceKey)
        }
    }

    private func publishSourceSyncPreflightFailure(
        source: MusicSourceIdentifier,
        message: String
    ) {
        guard accountManager.sourceConfigurationSnapshot.shouldPreserveSourceKey(source.compositeKey) else {
            return
        }
        let connectionState = sourceStatuses[source]?.connectionState ?? .unknown
        sourceStatuses[source] = MusicSourceStatus(
            syncStatus: .error(message),
            connectionState: effectiveConnectionState(for: connectionState)
        )
    }

    /// Sync a scoped set of sources while publishing one global sync lifecycle.
    public func sync(sources: [MusicSourceIdentifier]) async {
        let registrations = configuredSourceProviderRegistrations
        await sync(sources: sources, registrations: registrations)
    }

    private func syncErrorMessage(for error: Error) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, message.caseInsensitiveCompare("unknown") != .orderedSame else {
            return "Sync failed. Please try again."
        }
        return message
    }

    private func effectiveConnectionState(for fallback: ServerConnectionState) -> ServerConnectionState {
        isOffline ? .offline : fallback
    }

    private func restoreStatusAfterCancellation(
        for source: MusicSourceIdentifier,
        previousStatus: MusicSourceStatus?,
        fallbackConnectionState: ServerConnectionState
    ) {
        let restoredStatus = previousStatus?.syncStatus ?? .idle
        sourceStatuses[source] = MusicSourceStatus(
            syncStatus: restoredStatus,
            connectionState: effectiveConnectionState(for: fallbackConnectionState)
        )
        EnsembleLogger.debug("⏹️ SyncCoordinator: Cancelled sync for \(source.compositeKey) without surfacing an error")
    }

    private func publishContentChangeIfNeeded(
        for source: MusicSourceIdentifier,
        libraryResult: LibrarySyncResult? = nil,
        playlistResult: PlaylistSyncResult? = nil,
        syncedAt: Date
    ) {
        let contentChange = SyncContentChange(
            source: source,
            libraryResult: libraryResult,
            playlistResult: playlistResult,
            syncedAt: syncedAt
        )
        guard contentChange.hasMaterialChanges else { return }
        lastContentChange = contentChange
    }

    /// Throttles sourceStatuses progress updates to avoid flooding SwiftUI with per-item
    /// changes during sync. Always publishes near-completion updates (≥99%).
    private func throttledProgressUpdate(for sourceId: MusicSourceIdentifier, mappedProgress: Double) {
        let now = CFAbsoluteTimeGetCurrent()
        let lastUpdate = lastProgressUpdateTime[sourceId] ?? 0

        // Always publish near-completion; otherwise respect throttle interval
        guard mappedProgress >= 0.99 || (now - lastUpdate) >= progressThrottleInterval else { return }
        lastProgressUpdateTime[sourceId] = now

        let connState = sourceStatuses[sourceId]?.connectionState ?? .unknown
        sourceStatuses[sourceId] = MusicSourceStatus(
            syncStatus: .syncing(progress: mappedProgress),
            connectionState: connState
        )
    }
    
    /// Sync all enabled sources incrementally (only fetch changes since last sync)
    public func syncAllIncremental(reconcileMissedPlexEvents: Bool = false) async {
        if reconcileMissedPlexEvents {
            await invalidatePlexReconciliationCursors()
        }
        let registrations = configuredSourceProviderRegistrations
        await syncAllIncremental(registrations: registrations)
    }
    
    /// Sync a single source incrementally (only fetch changes since last sync)
    public func syncIncremental(source: MusicSourceIdentifier) async {
        let registrations = configuredSourceProviderRegistrations
        await syncIncremental(source: source, registrations: registrations)
    }

    /// Sync only playlists incrementally (fast, no library sync)
    public func syncPlaylistsOnly() async {
        guard !isSyncing else { return }
        guard let persistenceOperation = beginSourcePersistenceOperation(
            registrations: configuredSourceProviderRegistrations
        ) else { return }
        defer { finishSourcePersistenceOperation(persistenceOperation) }

        isSyncing = true
        defer { isSyncing = false }

        let results = await playlistRefreshController.refreshAllServers(
            providers: persistenceOperation.providers,
            writer: libraryWriter,
            trigger: .playlistOnly
        )

        for result in results {
            guard isSourcePersistenceOperationCurrent(persistenceOperation) else { return }
            await cachePlaylistArtwork(sourceId: result.sourceId, provider: result.provider)
            guard isSourcePersistenceOperationCurrent(persistenceOperation) else { return }
            publishContentChangeIfNeeded(
                for: result.sourceId,
                playlistResult: result.playlistResult,
                syncedAt: Date()
            )
            notifyPlaylistRefreshCompleted(serverSourceKey: result.serverSourceKey)
        }
    }

    // MARK: - Playlist Mutations

    /// Fetch playlists from local cache, optionally scoped to a specific server-level source key.
    public func fetchPlaylists(forServerSourceKey sourceKey: String? = nil) async throws -> [Playlist] {
        let playlists = try await playlistRepository.fetchPlaylists(sourceCompositeKey: sourceKey)
        return playlists.map { Playlist(from: $0) }
    }

    private func playlistMutationProvider(
        for sourceKey: String
    ) throws -> (provider: MusicSourceConnector, capability: MusicSourcePlaylistMutating) {
        try providerResolver.requireCapabilityMatchingSourceScope(
            sourceKey: sourceKey,
            name: "playlist mutations",
            as: MusicSourcePlaylistMutating.self
        )
    }

    private func beginPlaylistMutationPersistenceWork(
        sourceKey: String,
        tracks: [Track]
    ) -> SourcePersistenceWorkHandle? {
        guard let sourceKeys = playlistMutationSourceKeys(sourceKey: sourceKey, tracks: tracks) else {
            return nil
        }
        return beginCurrentSourcePersistenceWork(sourceKeys: sourceKeys)
    }

    private func playlistMutationSourceKeys(
        sourceKey: String,
        tracks: [Track]
    ) -> Set<String>? {
        let compatibleTracks = PlaylistActionService().tracks(
            tracks,
            compatibleWithServerSourceKey: sourceKey
        )
        var sourceKeys: Set<String> = [sourceKey]
        for track in compatibleTracks {
            guard let trackSourceKey = track.sourceCompositeKey,
                  MusicSourceIdentifier(compositeKey: trackSourceKey) != nil else {
                return nil
            }
            sourceKeys.insert(trackSourceKey)
        }
        return sourceKeys
    }

    /// Create a new playlist and schedule provider-owned cache reconciliation.
    public func createPlaylist(
        title: String,
        tracks: [Track],
        serverSourceKey: String
    ) async throws -> PlaylistMutationResult {
        guard let inputPersistenceWork = beginPlaylistMutationPersistenceWork(
            sourceKey: serverSourceKey,
            tracks: tracks
        ) else {
            throw PlaylistMutationError.invalidSource
        }
        defer { finishSourcePersistenceWork(inputPersistenceWork) }
        guard let persistenceOperation = beginSourcePersistenceOperation(sourceKey: serverSourceKey) else {
            throw PlaylistMutationError.invalidSource
        }
        defer { finishSourcePersistenceOperation(persistenceOperation) }

        let provider = try playlistMutationProvider(for: serverSourceKey)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingPlaylists = try await fetchPlaylists(forServerSourceKey: serverSourceKey)
        if existingPlaylists.contains(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            throw PlaylistMutationError.duplicateName
        }
        let compatible = PlaylistActionService().tracks(tracks, compatibleWithServerSourceKey: serverSourceKey)
        guard tracks.isEmpty || !compatible.isEmpty else { throw PlaylistMutationError.emptySelection }

        if let createdPlaylist = try await provider.capability.createPlaylist(title: trimmed, tracks: compatible) {
            try await persistCreatedPlaylist(createdPlaylist, tracks: compatible)
            persistLastPlaylistTarget(from: createdPlaylist)
        }
        Task { [weak self] in
            await self?.refreshPlaylistsAfterMutation(sourceKey: serverSourceKey, requiredTracks: compatible)
        }
        guard isSourcePersistenceOperationCurrent(persistenceOperation) else {
            throw PlaylistMutationError.invalidSource
        }
        return PlaylistMutationResult(addedCount: compatible.count, skippedCount: tracks.count - compatible.count)
    }

    /// The playlist's members as its server reports them now, from the same reads a playlist sync uses (the list, then
    /// this playlist's body). Nil when offline, when the read fails, is not proven complete or runs past `timeout`:
    /// the caller must then treat membership as unknown, never fall back to the cache.
    public func liveMembers(of playlist: Playlist, timeout: Duration = .seconds(4)) async -> [PlaylistTrackSnapshot]? {
        guard !isOffline,
              let provider = providerResolver.resolve(sourceKey: playlist.sourceCompositeKey, allowServerScope: true)?.provider
        else { return nil }
        let id = playlist.id
        // Raced through a stream rather than a task group: a group waits for the losing read, so a request that
        // ignores cancellation would hold the add past the timeout.
        let (results, continuation) = AsyncStream<[PlaylistTrackSnapshot]?>.makeStream()
        let read = Task {
            guard let header = try? await provider.fetchPlaylistHeaders().headers.first(where: { $0.ratingKey == id }),
                  let entry = try? await provider.fetchPlaylistBodies(for: [header]).first
            else {
                continuation.yield(nil)
                return
            }
            continuation.yield(entry.body)
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            continuation.yield(nil)
        }
        defer {
            read.cancel()
            timer.cancel()
        }
        return await results.first { _ in true } ?? nil
    }

    /// Add tracks to an existing playlist and reconcile its provider-owned cache.
    public func addTracksToPlaylist(_ tracks: [Track], playlist: Playlist) async throws -> PlaylistMutationResult {
        guard playlist.supportsPlaylistTrackAdds else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        guard let sourceKey = playlist.sourceCompositeKey,
              let inputPersistenceWork = beginPlaylistMutationPersistenceWork(
                  sourceKey: sourceKey,
                  tracks: tracks
              ) else {
            throw PlaylistMutationError.invalidSource
        }
        defer { finishSourcePersistenceWork(inputPersistenceWork) }
        guard let persistenceOperation = beginSourcePersistenceOperation(sourceKey: sourceKey) else {
            throw PlaylistMutationError.invalidSource
        }
        defer { finishSourcePersistenceOperation(persistenceOperation) }

        let provider = try playlistMutationProvider(for: sourceKey)
        guard !playlist.isSmart else { throw PlaylistMutationError.smartPlaylistReadOnly }
        let compatible = PlaylistActionService().tracks(tracks, compatibleWithServerSourceKey: sourceKey)
        guard !compatible.isEmpty else { throw PlaylistMutationError.emptySelection }

        let added = try await provider.capability.addTracks(compatible, to: playlist.id)
        persistLastPlaylistTarget(from: playlist)
        let minimumTrackCount = (try? await persistOptimisticPlaylistAdd(compatible, playlist: playlist))
            ?? playlist.trackCount + added
        if let registration = persistenceOperation.work.first(where: {
            $0.registration.provider.sourceIdentifier == provider.provider.sourceIdentifier
        })?.registration {
            if let reconciler = provider.capability as? MusicSourcePlaylistReconciling {
                Task { [weak self] in
                    await self?.reconcileProviderPlaylist(
                        reconciler,
                        providerSourceKey: provider.provider.sourceIdentifier.compositeKey,
                        sourceKey: sourceKey,
                        playlistID: playlist.id,
                        minimumTrackCount: minimumTrackCount,
                        requiredTracks: compatible,
                        expectedRevision: registration.revision
                    )
                }
            } else {
                Task { [weak self] in
                    await self?.refreshPlaylistsAfterMutation(sourceKey: sourceKey, requiredTracks: compatible)
                }
            }
        }
        guard isSourcePersistenceOperationCurrent(persistenceOperation) else {
            throw PlaylistMutationError.invalidSource
        }
        return PlaylistMutationResult(addedCount: added, skippedCount: tracks.count - compatible.count)
    }

    /// Rename a playlist and refresh server playlists.
    public func renamePlaylist(_ playlist: Playlist, to newTitle: String) async throws {
        guard playlist.supportsPlaylistEditing else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        guard let sourceKey = playlist.sourceCompositeKey,
              let persistenceOperation = beginSourcePersistenceOperation(sourceKey: sourceKey) else {
            throw PlaylistMutationError.invalidSource
        }
        defer { finishSourcePersistenceOperation(persistenceOperation) }

        let provider = try playlistMutationProvider(for: sourceKey)
        guard !playlist.isSmart else { throw PlaylistMutationError.smartPlaylistReadOnly }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        try await requireUniqueTitle(trimmed, for: playlist, sourceKey: sourceKey)
        try await provider.capability.renamePlaylist(playlist.id, title: trimmed)
        await refreshProviderPlaylists(provider.provider, sourceKey: sourceKey, persistenceOperation: persistenceOperation)
        guard isSourcePersistenceOperationCurrent(persistenceOperation) else {
            throw PlaylistMutationError.invalidSource
        }
    }

    public func editPlaylistDetails(_ playlist: Playlist, _ edit: PlaylistDetailsEdit) async throws {
        guard playlist.supportsPlaylistEditing, !playlist.isSmart else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        guard let sourceKey = playlist.sourceCompositeKey,
            let persistenceOperation = beginSourcePersistenceOperation(sourceKey: sourceKey)
        else {
            throw PlaylistMutationError.invalidSource
        }
        defer { finishSourcePersistenceOperation(persistenceOperation) }

        let provider = try playlistMutationProvider(for: sourceKey)
        if let title = edit.title {
            guard playlist.supportsPlaylistRenaming else { throw PlaylistMutationError.smartPlaylistReadOnly }
            try await requireUniqueTitle(title, for: playlist, sourceKey: sourceKey)
        }
        var coverFailure: PlaylistMutationError?
        do {
            try await provider.capability.editPlaylistDetails(playlist.id, edit)
        } catch PlaylistMutationError.coverNotSaved {
            coverFailure = .coverNotSaved
        }
        await refreshProviderPlaylists(
            provider.provider, sourceKey: sourceKey, persistenceOperation: persistenceOperation)
        guard isSourcePersistenceOperationCurrent(persistenceOperation) else {
            throw PlaylistMutationError.invalidSource
        }
        if let coverFailure { throw coverFailure }
    }

    private func requireUniqueTitle(_ title: String, for playlist: Playlist, sourceKey: String) async throws {
        let existingPlaylists = try await fetchPlaylists(forServerSourceKey: sourceKey)
        if existingPlaylists.contains(where: {
            $0.id != playlist.id && $0.title.caseInsensitiveCompare(title) == .orderedSame
        }) {
            throw PlaylistMutationError.duplicateName
        }
    }

    /// Delete a playlist and refresh server playlists.
    public func deletePlaylist(_ playlist: Playlist) async throws {
        guard playlist.supportsPlaylistDeletion else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        guard let sourceKey = playlist.sourceCompositeKey,
              let persistenceOperation = beginSourcePersistenceOperation(sourceKey: sourceKey) else {
            throw PlaylistMutationError.invalidSource
        }
        defer { finishSourcePersistenceOperation(persistenceOperation) }

        let provider = try playlistMutationProvider(for: sourceKey)
        guard !playlist.isSmart else { throw PlaylistMutationError.smartPlaylistReadOnly }
        try await provider.capability.deletePlaylist(playlist.id)
        // The server confirmed it. The refresh below cannot remove the scope's last playlist, since an empty list deletes nothing.
        // Whatever happens next, the delete is acknowledged: a cancelled or failed local cleanup leaves the row
        // for a later pass (a known limit) and never turns the delete into a failure, which would send it again.
        do {
            try await libraryWriter.removePlaylist(playlist.id, for: sourceKey)
        } catch {
            EnsembleLogger.error("Local cleanup of deleted playlist \(playlist.id) unfinished (\(error is CancellationError ? "cancelled" : error.localizedDescription))")
        }
        clearLastPlaylistTargetIfNeeded(deletedPlaylist: playlist)
        artworkDownloadManager.deleteArtwork(ratingKey: playlist.id, type: .playlist, sourceCompositeKey: sourceKey)
        await refreshProviderPlaylists(provider.provider, sourceKey: sourceKey, persistenceOperation: persistenceOperation)
        guard isSourcePersistenceOperationCurrent(persistenceOperation) else {
            throw PlaylistMutationError.invalidSource
        }
    }

    /// Runs a local playlist edit in the library writer's serial chain (see `LibraryWriter.performPlaylistEdit`).
    internal func performPlaylistEdit<Value: Sendable>(
        editing target: (id: String, scope: String)? = nil,
        _ edit: @escaping () async throws -> Value
    ) async throws -> Value {
        try await libraryWriter.performPlaylistEdit(editing: target, edit)
    }

    internal func persistCreatedPlaylist(
        _ playlist: Playlist,
        tracks: [Track]
    ) async throws {
        guard let sourceKey = playlist.sourceCompositeKey,
              MediaSourceIdentity.parse(sourceKey) != nil else {
            throw PlaylistMutationError.invalidSource
        }
        let snapshots = tracks.compactMap {
            PlaylistTrackSnapshot($0, playlistItemID: nil)
        }
        try await libraryWriter.applyLocalEdit(
            PlaylistEntry(
                header: PlaylistUpsertInput(
                    ratingKey: playlist.id,
                    key: playlist.key,
                    title: playlist.title,
                    summary: playlist.summary,
                    compositePath: playlist.compositePath,
                    isSmart: playlist.isSmart,
                    duration: Int(playlist.duration * 1_000),
                    trackCount: snapshots.count,
                    dateAdded: playlist.dateAdded,
                    dateModified: playlist.dateModified,
                    lastPlayed: playlist.lastPlayed,
                    actionCapabilities: playlist.actionCapabilities
                ),
                body: snapshots
            ),
            for: sourceKey
        )
        notifyPlaylistRefreshCompleted(serverSourceKey: sourceKey)
    }

    @discardableResult
    internal func persistOptimisticPlaylistAdd(
        _ tracks: [Track],
        playlist: Playlist
    ) async throws -> Int {
        guard let sourceKey = playlist.sourceCompositeKey else {
            throw PlaylistMutationError.invalidSource
        }
        guard let count = try await libraryWriter.appendLocally(tracks, toPlaylist: playlist.id, for: sourceKey) else {
            return playlist.trackCount + tracks.count
        }
        EnsembleLogger.info(
            "Playlist optimistic cache updated source=\(sourceKey) playlist=\(playlist.id) tracks=\(count)"
        )
        notifyPlaylistRefreshCompleted(serverSourceKey: sourceKey)
        return count
    }

    private func refreshProviderPlaylists(
        _ provider: MusicSourceConnector,
        sourceKey: String,
        persistenceOperation: SourcePersistenceOperation
    ) async {
        if let refreshServerPlaylistsHandlerForTesting {
            await refreshServerPlaylistsHandlerForTesting(sourceKey)
            return
        }
        guard isSourcePersistenceOperationCurrent(persistenceOperation) else { return }
        let result: PlaylistSyncResult
        do {
            result = try await playlistRefreshController.sync(provider: provider, writer: libraryWriter)
        } catch is CancellationError {
            return
        } catch {
            EnsembleLogger.error(
                "Playlist refresh failed source=\(sourceKey): \(error.localizedDescription)"
            )
            return
        }
        guard !result.rejectedAsStale else {
            EnsembleLogger.info("Playlist refresh superseded source=\(sourceKey): a newer list read had committed")
            return
        }
        guard isSourcePersistenceOperationCurrent(persistenceOperation) else { return }
        await processArtworkInvalidations()
        guard isSourcePersistenceOperationCurrent(persistenceOperation) else { return }
        await cachePlaylistArtwork(sourceId: provider.sourceIdentifier, provider: provider)
        guard isSourcePersistenceOperationCurrent(persistenceOperation) else { return }
        publishContentChangeIfNeeded(
            for: provider.sourceIdentifier,
            playlistResult: result,
            syncedAt: Date()
        )
        notifyPlaylistRefreshCompleted(serverSourceKey: sourceKey)
    }

    private func refreshPlaylistsAfterMutation(
        sourceKey: String,
        requiredTracks: [Track]
    ) async {
        if let refreshServerPlaylistsHandlerForTesting {
            await refreshServerPlaylistsHandlerForTesting(sourceKey)
            return
        }
        guard let inputPersistenceWork = beginPlaylistMutationPersistenceWork(
            sourceKey: sourceKey,
            tracks: requiredTracks
        ) else {
            return
        }
        defer { finishSourcePersistenceWork(inputPersistenceWork) }
        guard let persistenceOperation = beginSourcePersistenceOperation(sourceKey: sourceKey) else {
            return
        }
        defer { finishSourcePersistenceOperation(persistenceOperation) }
        guard let provider = try? playlistMutationProvider(for: sourceKey) else { return }
        await refreshProviderPlaylists(
            provider.provider,
            sourceKey: sourceKey,
            persistenceOperation: persistenceOperation
        )
    }

    private func reconcileProviderPlaylist(
        _ provider: MusicSourcePlaylistReconciling,
        providerSourceKey: String,
        sourceKey: String,
        playlistID: String,
        minimumTrackCount: Int,
        requiredTracks: [Track],
        expectedRevision: SourceProviderRevision
    ) async {
        guard isCurrentProviderRevision(expectedRevision, sourceKey: providerSourceKey),
              let sourceKeys = playlistMutationSourceKeys(
            sourceKey: sourceKey,
            tracks: requiredTracks
        ),
              let persistenceWork = beginCurrentSourcePersistenceWork(sourceKeys: sourceKeys) else {
            return
        }
        defer { finishSourcePersistenceWork(persistenceWork) }

        let startedAt = ProcessInfo.processInfo.systemUptime
        let retryDelays: [UInt64] = [0, 1, 2, 4, 8, 16]
        for (index, delay) in retryDelays.enumerated() {
            let attempt = index + 1
            do {
                if delay > 0 {
                    try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                }
                guard isCurrentProviderRevision(expectedRevision, sourceKey: providerSourceKey),
                      isSourcePersistenceWorkCurrent(persistenceWork) else { return }
                guard let batch = try await provider.reconcilePlaylist(
                    id: playlistID,
                    minimumTrackCount: minimumTrackCount,
                    requiredTracks: requiredTracks
                ) else { continue }
                guard isCurrentProviderRevision(expectedRevision, sourceKey: providerSourceKey),
                      isSourcePersistenceWorkCurrent(persistenceWork) else { return }
                let applied = try await libraryWriter.apply(batch, for: sourceKey)
                guard !applied.rejectedAsStale else {
                    // A newer list read committed first; read the playlist again rather than call this done.
                    EnsembleLogger.info("Playlist reconciliation read was superseded source=\(sourceKey) playlist=\(playlistID) attempt=\(attempt)")
                    continue
                }
                let trackCount = batch.entries.first?.body?.count ?? 0
                notifyPlaylistRefreshCompleted(serverSourceKey: sourceKey)
                EnsembleLogger.info(
                    "Playlist reconciliation completed source=\(sourceKey) playlist=\(playlistID) tracks=\(trackCount) attempts=\(attempt) elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000))"
                )
                return
            } catch is CancellationError {
                return
            } catch {
                EnsembleLogger.error(
                    "Playlist reconciliation failed source=\(sourceKey) playlist=\(playlistID) attempt=\(attempt): \(error.localizedDescription)"
                )
            }
        }
        EnsembleLogger.error(
            "Playlist reconciliation did not converge source=\(sourceKey) playlist=\(playlistID) expectedTracks=\(minimumTrackCount) requiredTracks=\(requiredTracks.count) elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000))"
        )
    }

    #if os(iOS) || os(tvOS)
    @available(iOS 18, *)
    public func getAppleMusicCatalogPlaylistTracks(playlistID: String) async throws -> [Track] {
        guard let provider = syncProviders[MusicSourceIdentifier.appleMusic.compositeKey] as? AppleMusicConnector
        else { throw PlaylistMutationError.invalidSource }
        return try await provider.getCatalogPlaylistTracks(playlistID: playlistID)
    }

    /// Asks for MusicKit access, requires a subscription, then enables Apple Music and starts its first
    /// sync. Throws `CancellationError` if the caller's task is cancelled.
    @available(iOS 18, *)
    public func connectAppleMusic() async throws {
        let authorization = await MusicAuthorization.request()
        try Task.checkCancellation()
        guard authorization == .authorized else { throw AppleMusicConnectError.accessDenied }
        let subscription = try await MusicSubscription.current
        try Task.checkCancellation()
        guard subscription.canPlayCatalogContent else { throw AppleMusicConnectError.subscriptionRequired }
        accountManager.setAppleMusicEnabled(true)
        refreshProviders()
        Task { await sync(source: .appleMusic) }
    }
    #endif

    @discardableResult
    public func addTrackToLibrary(_ track: Track) async throws -> MusicSourceLibraryAddOutcome {
        guard track.canAddToSourceLibrary,
              let sourceKey = track.sourceCompositeKey,
              sourceKey == MusicSourceIdentifier.appleMusic.compositeKey,
              let catalogID = track.appleMusicCatalogID else {
            throw PlaylistMutationError.invalidSource
        }

        let operationKey = "\(sourceKey)|\(catalogID)"
        if let activeAdd = activeSourceLibraryAdds[operationKey] {
            sourceLibraryAddDidCoalesceForTesting?()
            EnsembleLogger.info(
                "Source library mutation coalesced operation=add source=\(sourceKey) catalogID=\(catalogID)"
            )
            return try await activeAdd.task.value
        }

        let addToLibrary: () async throws -> MusicSourceLibraryAddOutcome
        // Whether the last library read listed the song; nil when nothing can tell.
        var libraryListsSong: (() async -> Bool)?
        if let sourceLibraryAddHandlerForTesting {
            addToLibrary = { try await sourceLibraryAddHandlerForTesting(catalogID) }
        } else {
            #if os(iOS) || os(tvOS)
            guard #available(iOS 18, *),
                  let provider = syncProviders[sourceKey] as? AppleMusicConnector else {
                throw PlaylistMutationError.invalidSource
            }
            addToLibrary = { try await provider.addToLibrary(catalogID: catalogID) }
            libraryListsSong = { await provider.lastLibraryReadLists(catalogID: catalogID) }
            #else
            throw PlaylistMutationError.invalidSource
            #endif
        }

        let id = UUID()
        let task = Task { try await addToLibrary() }
        activeSourceLibraryAdds[operationKey] = ActiveSourceLibraryAdd(id: id, task: task)

        do {
            let outcome = try await task.value
            if activeSourceLibraryAdds[operationKey]?.id == id {
                activeSourceLibraryAdds.removeValue(forKey: operationKey)
                reconcileLibraryAddition(
                    source: .appleMusic,
                    catalogID: catalogID,
                    libraryListsSong: libraryListsSong
                )
            }
            return outcome
        } catch {
            if activeSourceLibraryAdds[operationKey]?.id == id {
                activeSourceLibraryAdds.removeValue(forKey: operationKey)
            }
            throw error
        }
    }

    /// Apple's library list can trail an accepted add by seconds to minutes, so sync again, with growing
    /// waits, until a read lists the song.
    private func reconcileLibraryAddition(
        source: MusicSourceIdentifier,
        catalogID: String,
        libraryListsSong: (() async -> Bool)?
    ) {
        Task { @MainActor [weak self] in
            let retryDelays: [UInt64] = libraryListsSong == nil ? [0] : [0, 2, 4, 8, 16, 30, 60]
            for (index, delay) in retryDelays.enumerated() {
                if delay > 0 {
                    guard (try? await Task.sleep(nanoseconds: delay * 1_000_000_000)) != nil else { return }
                }
                guard let self else { return }
                switch await sync(source: source) {
                case .success:
                    guard await libraryListsSong?() ?? true else { continue }
                    EnsembleLogger.info(
                        "Source library reconciliation completed source=\(source.compositeKey) catalogID=\(catalogID) attempts=\(index + 1)"
                    )
                    return
                case .partial(let message), .failure(let message):
                    EnsembleLogger.error(
                        "Source library reconciliation failed source=\(source.compositeKey) catalogID=\(catalogID) attempt=\(index + 1) message=\(message)"
                    )
                }
            }
            EnsembleLogger.error(
                "Source library reconciliation did not converge source=\(source.compositeKey) catalogID=\(catalogID)"
            )
        }
    }

    /// Replace playlist contents in the provided order and refresh local cache.
    public func replacePlaylistContents(_ playlist: Playlist, with orderedTracks: [Track]) async throws {
        guard playlist.supportsPlaylistEditing else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        guard let sourceKey = playlist.sourceCompositeKey,
              let inputPersistenceWork = beginPlaylistMutationPersistenceWork(
                  sourceKey: sourceKey,
                  tracks: orderedTracks
              ) else {
            throw PlaylistMutationError.invalidSource
        }
        defer { finishSourcePersistenceWork(inputPersistenceWork) }
        guard let persistenceOperation = beginSourcePersistenceOperation(sourceKey: sourceKey) else {
            throw PlaylistMutationError.invalidSource
        }
        defer { finishSourcePersistenceOperation(persistenceOperation) }

        let provider = try playlistMutationProvider(for: sourceKey)
        guard !playlist.isSmart else { throw PlaylistMutationError.smartPlaylistReadOnly }
        let playlistScopeKey = MediaSourceIdentity.playlistScopeKey(from: sourceKey)
        let compatible = orderedTracks.filter {
            MediaSourceIdentity.playlistScopeKey(from: $0.sourceCompositeKey) == playlistScopeKey
        }
        guard orderedTracks.isEmpty || !compatible.isEmpty else { throw PlaylistMutationError.emptySelection }
        try await provider.capability.replacePlaylistContents(playlist.id, tracks: compatible)
        Task { [weak self] in
            await self?.refreshPlaylistsAfterMutation(sourceKey: sourceKey, requiredTracks: compatible)
        }
        guard isSourcePersistenceOperationCurrent(persistenceOperation) else {
            throw PlaylistMutationError.invalidSource
        }
    }

    /// Edit playlist memberships through the exact provider without clearing the playlist.
    public func editPlaylistItems(
        _ playlist: Playlist,
        originalItems: [PlaylistItem],
        editedItems: [PlaylistItem]
    ) async throws {
        guard playlist.supportsPlaylistEditing else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        guard let sourceKey = playlist.sourceCompositeKey else {
            throw PlaylistMutationError.invalidSource
        }
        guard let persistenceOperation = beginSourcePersistenceOperation(sourceKey: sourceKey) else {
            throw PlaylistMutationError.invalidSource
        }
        defer { finishSourcePersistenceOperation(persistenceOperation) }

        let provider = try playlistMutationProvider(for: sourceKey)
        guard !playlist.isSmart else { throw PlaylistMutationError.smartPlaylistReadOnly }
        try await provider.capability.editPlaylistItems(playlist.id, originalItems: originalItems, editedItems: editedItems)
        Task { [weak self] in
            await self?.refreshPlaylistsAfterMutation(sourceKey: sourceKey, requiredTracks: [])
        }
        guard isSourcePersistenceOperationCurrent(persistenceOperation) else {
            throw PlaylistMutationError.invalidSource
        }
    }

    /// Perform appropriate sync on app startup based on staleness
    /// - If last full sync > 24 hours: full sync
    /// - If last sync > 1 hour: incremental sync
    /// - Otherwise: skip (data is fresh enough)
    public func performStartupSync() async {
        if hasPendingBackgroundRefresh {
            EnsembleLogger.info("Resuming background refresh handoff on launch")
            await resumePendingBackgroundRefresh()
            lastStartupSyncCompletion = Date()
            return
        }
        await invalidatePlexReconciliationCursors()
        let registrations = configuredSourceProviderRegistrations
        await performStartupSync(registrations: registrations)
    }

    private func invalidatePlexReconciliationCursors() async {
        guard let syncCursorRepository else { return }

        for provider in syncProviders.values where provider.sourceIdentifier.type == .plex {
            do {
                try await libraryWriter.removeCursor(for: provider.sourceIdentifier)
            } catch {
                EnsembleLogger.error(
                    "Failed to prepare authoritative Plex reconciliation for \(provider.sourceIdentifier.compositeKey): \(error.localizedDescription)"
                )
            }
        }
    }

    /// Detect restored stores that have the genre catalog but not the per-item genre fields.
    /// Incremental sync cannot backfill those unchanged albums/tracks, so we force one full repair sync.
    private func sourceNeedsGenreMetadataRepair(_ sourceId: MusicSourceIdentifier) async -> Bool {
        do {
            guard let stats = try await libraryRepository.fetchGenreCoverageStats(forSource: sourceId.compositeKey) else {
                return false
            }

            guard Self.shouldRepairSparseGenreMetadata(stats) else {
                return false
            }

            EnsembleLogger.debug(
                "🧩 Genre coverage repair check for \(sourceId.compositeKey): " +
                "albums=\(stats.albumsWithGenreNames)/\(stats.albumCount), " +
                "tracks=\(stats.tracksWithGenreNames)/\(stats.trackCount), " +
                "genreCatalog=\(stats.genreCatalogCount)"
            )
            return true
        } catch {
            EnsembleLogger.error("Failed to inspect genre coverage for \(sourceId.compositeKey): \(error.localizedDescription)")
            return false
        }
    }

    internal static func shouldRepairSparseGenreMetadata(_ stats: GenreCoverageStats) -> Bool {
        guard stats.genreCatalogCount >= 3 else { return false }
        guard stats.albumCount >= 10 || stats.trackCount >= 50 else { return false }

        let albumCoverage = stats.albumCount > 0
            ? Double(stats.albumsWithGenreNames) / Double(stats.albumCount)
            : 1.0
        let trackCoverage = stats.trackCount > 0
            ? Double(stats.tracksWithGenreNames) / Double(stats.trackCount)
            : 1.0

        return albumCoverage < 0.10 || trackCoverage < 0.10
    }

    private func processReparentedTracks() async {
        let reparentedTracks = libraryRepository.drainTrackReparentInfo()
        if !reparentedTracks.isEmpty {
            EnsembleLogger.debug("[Sync] \(reparentedTracks.count) track(s) reparented — invalidating artwork")
            await onTrackAlbumChanged?(reparentedTracks)
        }
    }

    private func processArtworkInvalidations() async {
        let invalidations = libraryRepository.drainArtworkInvalidationInfo()
            + playlistRepository.drainArtworkInvalidationInfo()
        guard !invalidations.isEmpty else { return }

        EnsembleLogger.debug("[Sync] \(invalidations.count) artwork item(s) changed — invalidating cache")
        await onArtworkMetadataChanged?(invalidations)
    }

    /// Ensure the server connection is ready for a given track
    /// This ensures we have a working connection URL before attempting playback
    public func ensureServerConnection(for track: Track) async throws {
        guard let sourceKey = resolvedTrackSourceCompositeKey(for: track) else {
            throw PlexAPIError.noServerSelected
        }
        guard let identity = MediaSourceIdentity.parse(sourceKey), identity.libraryId != nil else {
            throw PlexAPIError.noServerSelected
        }
        guard identity.sourceType == .plex else { return }
        let client = try accountManager.requireAPIClient(sourceKey: sourceKey)
        _ = try await client.getCurrentServerURL()
        if await client.currentConnectionSnapshot().availability == .available { return }
        do {
            _ = try await client.refreshConnection()
        } catch {
            if PlexErrorClassification.classify(error) == .cancelled || networkMonitor.networkState == .offline { throw error }
            // Stream retrieval can still succeed on a path that missed the bounded probe budget.
        }
    }

    public func serverFailureMessage(for track: Track) async -> String? {
        guard let sourceKey = resolvedTrackSourceCompositeKey(for: track) else {
            return nil
        }
        guard let identity = MediaSourceIdentity.parse(sourceKey), identity.sourceType == .plex else { return nil }
        return serverHealthChecker.getServerFailureReason(accountId: identity.accountId, serverId: identity.serverId)?.userMessage
    }

    /// Proactively refreshes Plex server connections across configured accounts.
    /// Playback retry paths use this to recover from transient connection failures.
    public func refreshConnection() async throws {
        var refreshed = false
        var lastError: Error?
        for account in accountManager.plexAccounts {
            for server in account.servers {
                guard let client = accountManager.makeAPIClient(accountId: account.id, serverId: server.id) else { continue }
                do {
                    _ = try await client.refreshConnection()
                    refreshed = true
                } catch {
                    if PlexErrorClassification.classify(error) == .cancelled { throw error }
                    lastError = error
                }
            }
        }
        if !refreshed { throw lastError ?? PlexAPIError.noServerSelected }
    }

    /// Get the stream URL for a track, routing to the correct provider
    /// - Parameters:
    ///   - track: The track to stream
    ///   - quality: Streaming quality preference (default: original)
    public func getStreamURL(for track: Track, quality: StreamingQuality = .original) async throws -> StreamResolution {
        EnsembleLogger.debug("🔍 Getting stream URL for track: \(track.title) [quality: \(quality.rawValue)]")
        EnsembleLogger.debug("🔍 Track sourceKey: \(track.sourceCompositeKey ?? "nil")")
        EnsembleLogger.debug("🔍 Track streamKey: \(track.streamKey ?? "nil")")
        EnsembleLogger.debug("🔍 Available providers: \(syncProviders.keys.joined(separator: ", "))")

        let (provider, resolution) = try await resolveTrackCapability(
            for: track,
            capability: "streaming",
            as: MusicSourcePlaybackResolving.self
        )
        logStreamProviderResolution(resolution)
        return try await provider.getStreamURL(
            for: track.id,
            trackStreamKey: track.streamKey,
            quality: quality,
            metadataDurationSeconds: track.duration
        )
    }

    // MARK: - Two-Phase Stream Resolution

    /// Phase 1: Make a streaming decision for a track without embedding the server endpoint URL.
    /// The returned `StreamDecision` can be cached across network transitions — it captures
    /// codec, quality, and session parameters that don't change when the endpoint changes.
    public func makeStreamDecision(
        for track: Track,
        quality: StreamingQuality = .original,
        startTime: TimeInterval = 0,
        forceTranscode: Bool = false
    ) async throws -> StreamDecision {
        let (provider, _) = try await resolveTrackCapability(
            for: track,
            capability: "streaming",
            as: MusicSourceTwoPhasePlaybackResolving.self
        )
        return try await provider.makeStreamDecision(
            for: track.id,
            trackStreamKey: track.streamKey,
            quality: quality,
            metadataDurationSeconds: track.duration,
            startTime: startTime,
            forceTranscode: forceTranscode
        )
    }

    /// Phase 2: Assemble a `StreamResolution` from a cached `StreamDecision` using the
    /// current server endpoint. Call this at download start time for a fresh URL.
    /// This is a lightweight operation (no network calls) using the canonical client's
    /// current endpoint and credentials.
    public func assembleStreamResolution(for track: Track, from decision: StreamDecision) async throws -> StreamResolution {
        let (provider, _) = try await resolveTrackCapability(
            for: track,
            capability: "streaming",
            as: MusicSourceTwoPhasePlaybackResolving.self
        )
        return try await provider.assembleStreamResolution(from: decision)
    }

    /// Get a download URL for offline use, skipping the transcode decision endpoint.
    /// Routes through the provider's dedicated download path which avoids the unnecessary
    /// HTTP roundtrip that the streaming path requires for AVPlayer session warmup.
    public func getDownloadURL(for track: Track, quality: StreamingQuality = .original) async throws -> URL {
        let (provider, _) = try await resolveTrackCapability(
            for: track,
            capability: "downloads",
            as: MusicSourceTwoPhasePlaybackResolving.self
        )
        return try await provider.getDownloadURL(
            for: track.id,
            trackStreamKey: track.streamKey,
            quality: quality
        )
    }

    /// Download a complete quality-specific Plex file for export.
    public func downloadUniversalStreamToFile(
        for track: Track,
        quality: StreamingQuality
    ) async throws -> URL {
        let apiClient = try await apiClientForTrack(track)
        return try await apiClient.downloadUniversalStreamToFile(
            ratingKey: track.id,
            quality: quality
        )
    }

    /// Attempt a server-primed offline transcode through the download queue API.
    /// Returns an owned temporary file and optional suggested filename. The caller must move or remove the file.
    public func getOfflineDownloadQueueMedia(
        for track: Track,
        quality: StreamingQuality,
        networkPolicy: DownloadNetworkPolicy,
        transferIdentity: String? = nil,
        backgroundDownloads: BackgroundDownload = .shared,
        progress: @escaping @Sendable (Int64, Int64) async -> Void = { _, _ in }
    ) async throws -> (fileURL: URL, suggestedFilename: String?, mimeType: String?) {
        let apiClient = try await apiClientForTrack(track)

        return try await apiClient.downloadTranscodedMediaViaQueue(
            trackRatingKey: track.id,
            quality: quality,
            networkPolicy: networkPolicy,
            transferIdentity: transferIdentity, backgroundDownloads: backgroundDownloads, progress: progress
        )
    }

    private func apiClientForTrack(_ track: Track) async throws -> PlexAPIClient {
        let sourceKey = resolvedTrackSourceCompositeKey(for: track)
        return try accountManager.requireAPIClient(sourceKey: sourceKey)
    }

    /// Get artwork URL, routing to the correct provider
    public func getArtworkURL(path: String?, sourceKey: String?, size: Int = 300) async throws -> URL? {
        guard let path = path else { return nil }

        if let resolution = providerResolver.resolve(sourceKey: sourceKey, allowServerScope: true) {
            return try await resolution.provider.getArtworkURL(path: path, size: size)
        }

        return nil
    }
    
    /// Rate a track, routing to the correct provider.
    /// After a successful rating change, triggers a debounced playlist sync so smart playlists
    /// reflect the updated rating state.
    public func rateTrack(track: Track, rating: Int?) async throws {
        guard let sourceKey = track.sourceCompositeKey else {
            throw MusicSourceRoutingError.invalidSourceKey(nil)
        }
        let ratingProvider = try providerResolver.requireCapability(
            sourceKey: sourceKey,
            name: "ratings",
            as: MusicSourceRatingMutating.self
        )
        let effects = try await ratingProvider.rateTrack(track, rating: rating)

        // Trigger debounced playlist sync so smart playlists reflect the new rating
        if effects.shouldRefreshPlaylists {
            refreshOrchestrator.schedulePostRatingPlaylistSync(
                serverSourceKey: sourceKey,
                action: { [weak self] serverSourceKey in
                    await self?.refreshServerPlaylists(serverSourceKey: serverSourceKey)
                }
            )
        }

        // Trigger debounced favorites download reconciliation
        if effects.shouldReconcileFavoriteDownloads {
            refreshOrchestrator.schedulePostRatingFavoritesReconciliation(
                action: { [weak self] in
                    await self?.onFavoritesRatingChanged?()
                }
            )
        }
    }

    public func rateCollection(
        ratingKey: String,
        sourceCompositeKey: String,
        rating: Int?
    ) async throws {
        let match = try providerResolver.requireCapabilityMatchingSourceScope(
            sourceKey: sourceCompositeKey,
            name: "collection ratings",
            as: MusicSourceCollectionRatingMutating.self
        )
        try await match.capability.rateCollection(ratingKey: ratingKey, rating: rating)
    }

    /// Report playback timeline to Plex server
    /// This updates the server with current playback state and position
    /// - Parameters:
    ///   - track: The currently playing track
    ///   - state: Playback state ("playing", "paused", or "stopped")
    ///   - time: Current playback time in seconds
    public func reportTimeline(track: Track, state: String, time: TimeInterval) async {
        try? await reportTimelineThrowing(track: track, state: state, time: time)
    }

    /// Throwing variant of reportTimeline that propagates errors to the caller.
    /// Used by PlaybackService for failure-aware backoff during offline periods.
    public func reportTimelineThrowing(track: Track, state: String, time: TimeInterval) async throws {
        guard let provider = providerResolver.resolve(sourceKey: track.sourceCompositeKey, allowServerScope: false)?.provider
            as? MusicSourcePlaybackReporting else { return }
        try await provider.reportTimeline(
            ratingKey: track.id,
            key: "/library/metadata/\(track.id)",
            state: state,
            time: Int(time * 1_000),
            duration: Int(track.duration * 1_000)
        )
    }

    /// Scrobble a track (mark as played)
    /// This should be called when a track reaches ~90% completion
    /// - Parameter track: The track to scrobble
    public func scrobbleTrack(_ track: Track) async {
        do {
            try await scrobbleTrackThrowing(track)
        } catch {
            // Scrobbling is non-critical, just log the error
            EnsembleLogger.debug("⚠️ Failed to scrobble track: \(error.localizedDescription)")
        }
    }

    /// Scrobble a track, throwing on failure so MutationCoordinator can queue retries.
    public func scrobbleTrackThrowing(_ track: Track) async throws {
        guard let provider = providerResolver.resolve(sourceKey: track.sourceCompositeKey, allowServerScope: false)?.provider
            as? MusicSourcePlaybackReporting else { return }
        try await provider.scrobble(ratingKey: track.id)
    }

    /// Get tracks for an album from the music source
    public func getAlbumTracks(albumId: String, sourceKey: String) async throws -> [Track] {
        let detailProvider = try providerResolver.requireCapability(
            sourceKey: sourceKey,
            name: "album details",
            as: MusicSourceDetailProviding.self
        )
        return try await detailProvider.getAlbumTracks(albumKey: albumId)
    }

    /// Resolve an uncached artist within its exact source.
    public func getArtist(artistId: String?, name: String?, sourceKey: String) async throws -> Artist? {
        let detailProvider = try providerResolver.requireCapability(
            sourceKey: sourceKey,
            name: "artist details",
            as: MusicSourceArtistResolving.self
        )
        return try await detailProvider.getArtist(artistKey: artistId, name: name)
    }

    func getArtistBackdrop(artistId: String, sourceKey: String) async throws -> (name: String, path: String)? {
        let connector =
            providerResolver.resolve(sourceKey: sourceKey, allowServerScope: false)?.provider as? PlexConnector
        return try await connector?.getArtistBackdrop(artistKey: artistId)
    }

    func artistArtworkCandidates(
        artistId: String,
        sourceKey: String,
        tier: ArtworkRequest.Tier,
        limit: Int = 6
    ) async -> (name: String?, requests: [ArtworkRequest]) {
        guard !artistId.isEmpty else { return (nil, []) }
        var requests: [ArtworkRequest] = []
        var seenPaths = Set<String>()
        var artistName: String?

        func append(path: String?) {
            guard requests.count < limit,
                let path, !path.isEmpty,
                seenPaths.insert(path).inserted
            else { return }
            requests.append(
                ArtworkRequest(
                    path: path,
                    sourceKey: sourceKey,
                    ratingKey: artistId,
                    fallbackPath: nil,
                    fallbackRatingKey: nil,
                    identity: nil,
                    fallbackIdentity: nil,
                    tier: tier,
                    priority: .normal
                )
            )
        }

        if let artist = try? await libraryRepository.fetchArtist(ratingKey: artistId, sourceCompositeKey: sourceKey) {
            artistName = artist.name
            append(path: artist.artPath)
            append(path: artist.thumbPath)
        }

        if let connector = providerResolver.resolve(sourceKey: sourceKey, allowServerScope: false)?.provider
            as? PlexConnector
        {
            for path in await connector.getArtistArtworkPaths(artistKey: artistId, limit: limit) {
                append(path: path)
            }
        }

        return (artistName, requests)
    }

    func lockScreenArtworkCandidates(
        artistId: String?,
        sourceKey: String,
        excludingAlbumId: String?,
        limit: Int = 8
    ) async -> [ArtworkRequest] {
        guard let artistId, !artistId.isEmpty else { return [] }
        var requests = await artistArtworkCandidates(
            artistId: artistId,
            sourceKey: sourceKey,
            tier: .standard,
            limit: limit
        ).requests
        var seenPaths = Set(requests.compactMap(\.path))

        if requests.count < limit,
            let albums = try? await libraryRepository.fetchAlbums(forArtist: artistId, sourceCompositeKey: sourceKey)
        {
            for album in albums where album.ratingKey != excludingAlbumId {
                guard requests.count < limit,
                    let path = album.thumbPath, !path.isEmpty,
                    seenPaths.insert(path).inserted
                else { continue }
                requests.append(
                    ArtworkRequest(
                        path: path,
                        sourceKey: sourceKey,
                        ratingKey: album.ratingKey,
                        fallbackPath: nil,
                        fallbackRatingKey: nil,
                        identity: nil,
                        fallbackIdentity: nil,
                        tier: .standard,
                        priority: .normal
                    )
                )
            }
        }

        return requests
    }

    /// Get albums for an artist from the music source
    public func getArtistAlbums(artistId: String, sourceKey: String) async throws -> [Album] {
        let detailProvider = try providerResolver.requireCapability(
            sourceKey: sourceKey,
            name: "artist details",
            as: MusicSourceDetailProviding.self
        )
        return try await detailProvider.getArtistAlbums(artistKey: artistId)
    }

    /// Get all tracks for an artist from the music source
    public func getArtistTracks(artistId: String, sourceKey: String) async throws -> [Track] {
        let detailProvider = try providerResolver.requireCapability(
            sourceKey: sourceKey,
            name: "artist details",
            as: MusicSourceDetailProviding.self
        )
        return try await detailProvider.getArtistTracks(artistKey: artistId)
    }

    /// Get detailed artist metadata (genres, country, similar artists, styles) from the source
    public func getArtistDetail(artistId: String, sourceKey: String) async throws -> ArtistDetail? {
        let detailProvider = try providerResolver.requireCapability(
            sourceKey: sourceKey,
            name: "artist details",
            as: MusicSourceDetailProviding.self
        )
        return try await detailProvider.getArtistDetail(artistKey: artistId)
    }

    /// Get detailed album metadata (genres, styles, studio/label) from the source
    public func getAlbumDetail(albumId: String, sourceKey: String) async throws -> AlbumDetail? {
        let detailProvider = try providerResolver.requireCapability(
            sourceKey: sourceKey,
            name: "album details",
            as: MusicSourceDetailProviding.self
        )
        return try await detailProvider.getAlbumDetail(albumKey: albumId)
    }

    /// Get similar/related albums from Plex's recommendation engine
    public func getSimilarAlbums(albumId: String, sourceKey: String) async throws -> [Album] {
        let detailProvider = try providerResolver.requireCapability(
            sourceKey: sourceKey,
            name: "recommendations",
            as: MusicSourceDetailProviding.self
        )
        return try await detailProvider.getSimilarAlbums(albumKey: albumId)
    }

    /// Get source-owned audio metadata without exposing provider API models to callers.
    public func getAudioFileInfo(trackId: String, sourceKey: String?) async throws -> AudioFileInfo? {
        guard let provider = fileInfoProvider(for: sourceKey) else { return nil }
        return try await provider.getAudioFileInfo(trackID: trackId)
    }

    /// Get the source-owned common album folder when that concept is supported.
    public func getAlbumFolderPath(albumId: String, sourceKey: String?) async throws -> String? {
        guard let provider = fileInfoProvider(for: sourceKey) else { return nil }
        return try await provider.getAlbumFolderPath(albumID: albumId)
    }

    /// Delete all CoreData for a removed music source
    @discardableResult
    public func cleanupRemovedSource(_ sourceId: MusicSourceIdentifier) async -> Bool {
        if !accountManager.sourceConfigurationSnapshot.shouldPreserveSourceKey(sourceId.compositeKey),
           syncProviders[sourceId.compositeKey] != nil {
            // Invalidate the provider registration before waiting so no new source work
            // can begin while cleanup drains an older operation.
            refreshProviders()
        }
        await cancelSourceSync(sourceId)
        await sourcePersistenceFence.beginCleanup(sourceKey: sourceId.compositeKey)
        var cleanupFenceFinished = false
        defer {
            if !cleanupFenceFinished {
                sourcePersistenceFence.finishCleanup(sourceKey: sourceId.compositeKey)
            }
        }

        if accountManager.sourceConfigurationSnapshot.shouldPreserveSourceKey(sourceId.compositeKey) {
            sourcePersistenceFence.finishCleanup(sourceKey: sourceId.compositeKey)
            cleanupFenceFinished = true
            refreshProviders()
            EnsembleLogger.debug("Skipped cleanup for restored source: \(sourceId.compositeKey)")
            _ = await sync(source: sourceId)
            return true
        }

        libraryRepository.discardArtworkInvalidations(forSourceCompositeKey: sourceId.compositeKey)
        playlistRepository.discardArtworkInvalidations(forSourceCompositeKey: sourceId.compositeKey)

        if sourceId.type == .appleMusic {
            Playlist.clearAppleMusicPlaylistCapabilityCache()
            HomeHubLoader.removeFailedHubKey(forSourceCompositeKey: sourceId.compositeKey)
            clearLastPlaylistTargets(forServerSourceKey: sourceId.compositeKey)
        }

        do {
            EnsembleLogger.debug("🗑️ Cleaning up data for removed source: \(sourceId.compositeKey)")

            if let sourceCacheCleanupService {
                _ = try await sourceCacheCleanupService.cleanupSource(sourceId.compositeKey)
            } else {
                try await libraryRepository.deleteAllData(forSourceCompositeKey: sourceId.compositeKey)
            }
            try await libraryWriter.removeCursor(for: sourceId)

            if accountManager.sourceConfigurationSnapshot.shouldPreserveSourceKey(sourceId.compositeKey) {
                sourcePersistenceFence.finishCleanup(sourceKey: sourceId.compositeKey)
                cleanupFenceFinished = true
                refreshProviders()
                EnsembleLogger.debug("Source restored during cleanup; rebuilding cache: \(sourceId.compositeKey)")
                _ = await sync(source: sourceId)
                return true
            }

            // Remove from status tracking
            sourceStatuses.removeValue(forKey: sourceId)

            emit(.sourceCleanedUp(sourceKey: sourceId.compositeKey))

            EnsembleLogger.debug("✅ Successfully cleaned up source: \(sourceId.compositeKey)")
            return true
        } catch {
            if accountManager.sourceConfigurationSnapshot.shouldPreserveSourceKey(sourceId.compositeKey) {
                sourcePersistenceFence.finishCleanup(sourceKey: sourceId.compositeKey)
                cleanupFenceFinished = true
                refreshProviders()
                EnsembleLogger.debug("Source restored after cleanup error; rebuilding cache: \(sourceId.compositeKey)")
                _ = await sync(source: sourceId)
                return true
            }
            EnsembleLogger.debug("❌ Failed to cleanup source \(sourceId.compositeKey): \(error)")
            return false
        }
    }

    /// Best-effort cleanup for removed/disabled sources that are still cached locally.
    /// Used by iCloud library-flag reconciliation to evict stale library data even when
    /// the remote flags match current account state (no transition event).
    public func cleanupRemovedSourcesIfPresent(_ sources: [MusicSourceIdentifier]) async {
        let uniqueSources = Array(Set(sources))
        guard !uniqueSources.isEmpty else { return }

        for source in uniqueSources {
            if await skipsCleanupOfEmptySource(source) { continue }
            await cleanupRemovedSource(source)
        }
    }

    /// Skips a removed source only after proving, under the source's cleanup fence, that nothing is
    /// stored and nothing can still write. The fence drains leases held by artwork, lyrics and sync
    /// writes and rejects new ones while the probe runs. The decision is revalidated with no suspension
    /// before it is acted on; any doubt, failure or change falls through to the unchanged cleanup.
    private func skipsCleanupOfEmptySource(_ source: MusicSourceIdentifier) async -> Bool {
        let sourceKey = source.compositeKey
        // Work that cleanup must cancel goes straight to it: waiting on the probe fence here would
        // queue behind the very sync that `cleanupRemovedSource` is about to cancel.
        guard source.type != .appleMusic,
              let sourceCacheCleanupService,
              !accountManager.sourceConfigurationSnapshot.shouldPreserveSourceKey(sourceKey),
              syncProviders[sourceKey] == nil,
              activeSourceSyncs[sourceKey] == nil else { return false }
        let revision = accountManager.sourceConfigurationRevision(forSourceKey: sourceKey)

        await sourcePersistenceFence.beginCleanup(sourceKey: sourceKey)
        defer { sourcePersistenceFence.finishCleanup(sourceKey: sourceKey) }

        let isEmpty: Bool
        do {
            if let syncCursorRepository,
               try await syncCursorRepository.fetchCursor(scopeKey: sourceKey, scopeType: .library) != nil {
                return false
            }
            isEmpty = try await !sourceCacheCleanupService.hasStoredData(forSource: sourceKey)
        } catch {
            return false
        }

        guard isEmpty,
              accountManager.sourceConfigurationRevision(forSourceKey: sourceKey) == revision,
              !accountManager.sourceConfigurationSnapshot.shouldPreserveSourceKey(sourceKey),
              syncProviders[sourceKey] == nil,
              activeSourceSyncs[sourceKey] == nil else { return false }

        libraryRepository.discardArtworkInvalidations(forSourceCompositeKey: sourceKey)
        playlistRepository.discardArtworkInvalidations(forSourceCompositeKey: sourceKey)
        EnsembleLogger.debug("Skipped cleanup for empty removed source: \(sourceKey)")
        return true
    }

    /// Delete server-scoped playlists when no enabled libraries remain on that server.
    public func cleanupServerPlaylists(accountId: String, serverId: String) async {
        let serverSourceKey = "plex:\(accountId):\(serverId)"
        guard !hasEnabledLibrary(accountId: accountId, serverId: serverId) else {
            EnsembleLogger.debug("⏹️ Skipping stale playlist cleanup for re-enabled server: \(serverSourceKey)")
            return
        }
        await sourcePersistenceFence.beginCleanup(sourceKey: serverSourceKey)
        var cleanupFenceFinished = false
        defer {
            if !cleanupFenceFinished {
                sourcePersistenceFence.finishCleanup(sourceKey: serverSourceKey)
            }
        }
        do {
            // Collect playlist ratingKeys before deletion for artwork cleanup
            var playlistKeys = Set<String>()
            if let playlists = try? await playlistRepository.fetchPlaylists(sourceCompositeKey: serverSourceKey) {
                for playlist in playlists {
                    playlistKeys.insert(playlist.ratingKey)
                }
            }

            let restoredBeforeDeletion = enabledLibrarySources(accountId: accountId, serverId: serverId)
            if !restoredBeforeDeletion.isEmpty {
                sourcePersistenceFence.finishCleanup(sourceKey: serverSourceKey)
                cleanupFenceFinished = true
                refreshProviders()
                EnsembleLogger.debug("⏹️ Skipping stale playlist cleanup for re-enabled server: \(serverSourceKey)")
                await sync(sources: restoredBeforeDeletion)
                return
            }
            playlistRepository.discardArtworkInvalidations(forSourceCompositeKey: serverSourceKey)
            try await playlistRepository.deletePlaylists(sourceCompositeKey: serverSourceKey)
            clearLastPlaylistTargets(forServerSourceKey: serverSourceKey)
            try await libraryWriter.removePlaylistCursor(serverSourceKey)
            if let sourceCacheCleanupService {
                _ = try await sourceCacheCleanupService.cleanupSource(serverSourceKey)
            }

            let restoredSources = enabledLibrarySources(accountId: accountId, serverId: serverId)
            if !restoredSources.isEmpty {
                sourcePersistenceFence.finishCleanup(sourceKey: serverSourceKey)
                cleanupFenceFinished = true
                refreshProviders()
                EnsembleLogger.debug("Server restored during playlist cleanup; rebuilding cache: \(serverSourceKey)")
                await sync(sources: restoredSources)
                return
            }

            // Delete cached playlist artwork files
            if !playlistKeys.isEmpty {
                artworkDownloadManager.deleteArtwork(
                    forRatingKeys: playlistKeys,
                    sourceCompositeKey: serverSourceKey
                )
                EnsembleLogger.debug("🗑️ Deleted \(playlistKeys.count) playlist artwork files for server: \(serverSourceKey)")
            }
        } catch {
            let restoredSources = enabledLibrarySources(accountId: accountId, serverId: serverId)
            if !restoredSources.isEmpty {
                sourcePersistenceFence.finishCleanup(sourceKey: serverSourceKey)
                cleanupFenceFinished = true
                refreshProviders()
                EnsembleLogger.debug("Server restored after cleanup error; rebuilding cache: \(serverSourceKey)")
                await sync(sources: restoredSources)
                return
            }
            EnsembleLogger.debug("❌ Failed to cleanup server playlists \(serverSourceKey): \(error)")
        }
    }

    private func hasEnabledLibrary(accountId: String, serverId: String) -> Bool {
        !enabledLibrarySources(accountId: accountId, serverId: serverId).isEmpty
    }

    private func enabledLibrarySources(accountId: String, serverId: String) -> [MusicSourceIdentifier] {
        let libraries = accountManager.plexAccounts
            .first(where: { $0.id == accountId })?
            .servers
            .first(where: { $0.id == serverId })?
            .libraries
            .filter(\.isEnabled) ?? []
        return libraries.map {
                MusicSourceIdentifier(
                    type: .plex,
                    accountId: accountId,
                    serverId: serverId,
                    libraryId: $0.key
                )
        }
    }
    
    // MARK: - Artwork Pre-Caching

    /// Cache library artwork before the separate playlist phase.
    /// Each helper skips items already cached at detail size, so repeat calls are lightweight.
    private func cacheArtworkForSource(sourceId: MusicSourceIdentifier, provider: MusicSourceConnector) async {
        async let albums: Void = cacheAlbumArtwork(sourceId: sourceId, provider: provider)
        async let artists: Void = cacheArtistArtwork(sourceId: sourceId, provider: provider)
        _ = await (albums, artists)
    }

    /// Cache artwork for all albums belonging to a source.
    /// Lightweight — skips albums that already have detail-grade cached artwork on disk.
    private func cacheAlbumArtwork(sourceId: MusicSourceIdentifier, provider: MusicSourceConnector) async {
        do {
            let sourceAlbums = try await libraryRepository.fetchAlbums(forSource: sourceId.compositeKey)
            var cached = 0

            for album in sourceAlbums {
                if await artworkDownloadManager.localArtworkExists(
                    for: album,
                    minimumPixelDimension: Self.fullSizeArtworkCacheDimension
                ) {
                    continue
                }

                guard let thumbPath = album.thumbPath,
                      let artworkURL = try? await provider.getArtworkURL(
                        path: thumbPath,
                        size: Self.fullSizeArtworkCacheDimension
                      ) else {
                    continue
                }

                do {
                    try await artworkDownloadManager.downloadAndCacheArtwork(
                        from: artworkURL,
                        identity: ArtworkIdentity(
                            ratingKey: album.ratingKey,
                            type: .album,
                            sourcePath: thumbPath,
                            dateModified: album.dateModified,
                            requestedPixelDimension: Self.fullSizeArtworkCacheDimension,
                            sourceCompositeKey: sourceId.compositeKey
                        )
                    )
                    cached += 1
                } catch let error as ArtworkDownloadError where error.isRequestDeferred {
                    continue
                } catch {
                    EnsembleLogger.debug("⚠️ Failed to cache artwork for album \(album.title): \(error.localizedDescription)")
                }
            }

            if cached > 0 {
                EnsembleLogger.debug("🖼️ Cached artwork for \(cached) albums (\(sourceId.compositeKey))")
            }
        } catch {
            EnsembleLogger.debug("⚠️ Failed to fetch albums for artwork caching: \(error.localizedDescription)")
        }
    }

    /// Cache artwork for all artists belonging to a source.
    /// Lightweight — skips artists that already have detail-grade cached artwork on disk.
    private func cacheArtistArtwork(sourceId: MusicSourceIdentifier, provider: MusicSourceConnector) async {
        do {
            let sourceArtists = try await libraryRepository.fetchArtists(forSource: sourceId.compositeKey)
            var cached = 0

            for artist in sourceArtists {
                if await artworkDownloadManager.localArtworkExists(
                    for: artist,
                    minimumPixelDimension: Self.fullSizeArtworkCacheDimension
                ) {
                    continue
                }

                guard let thumbPath = artist.thumbPath,
                      let artworkURL = try? await provider.getArtworkURL(
                        path: thumbPath,
                        size: Self.fullSizeArtworkCacheDimension
                      ) else {
                    continue
                }

                do {
                    try await artworkDownloadManager.downloadAndCacheArtwork(
                        from: artworkURL,
                        identity: ArtworkIdentity(
                            ratingKey: artist.ratingKey,
                            type: .artist,
                            sourcePath: thumbPath,
                            dateModified: artist.dateModified,
                            requestedPixelDimension: Self.fullSizeArtworkCacheDimension,
                            sourceCompositeKey: sourceId.compositeKey
                        )
                    )
                    cached += 1
                } catch let error as ArtworkDownloadError where error.isRequestDeferred {
                    continue
                } catch {
                    EnsembleLogger.debug("⚠️ Failed to cache artwork for artist \(artist.name): \(error.localizedDescription)")
                }
            }

            if cached > 0 {
                EnsembleLogger.debug("🖼️ Cached artwork for \(cached) artists (\(sourceId.compositeKey))")
            }
        } catch {
            EnsembleLogger.debug("⚠️ Failed to fetch artists for artwork caching: \(error.localizedDescription)")
        }
    }

    /// Cache composite artwork for all playlists belonging to a source.
    /// Lightweight — skips playlists that already have detail-grade cached artwork on disk.
    private func cachePlaylistArtwork(sourceId: MusicSourceIdentifier, provider: MusicSourceConnector) async {
        do {
            let serverKey = MediaSourceIdentity.serverSourceKey(from: sourceId.compositeKey) ?? sourceId.compositeKey
            let playlists = try await playlistRepository.fetchPlaylists(
                sourceCompositeKeys: [serverKey, sourceId.compositeKey]
            )
            var cached = 0

            for playlist in playlists {
                let artworkSourceKey = playlist.sourceCompositeKey ?? sourceId.compositeKey
                if await artworkDownloadManager.localArtworkExists(
                    for: playlist,
                    minimumPixelDimension: Self.fullSizeArtworkCacheDimension
                ) {
                    continue
                }

                guard let thumbPath = playlist.compositePath,
                      let artworkURL = try? await provider.getArtworkURL(
                        path: thumbPath,
                        size: Self.fullSizeArtworkCacheDimension
                      ) else {
                    continue
                }

                do {
                    try await artworkDownloadManager.downloadAndCacheArtwork(
                        from: artworkURL,
                        identity: ArtworkIdentity(
                            ratingKey: playlist.ratingKey,
                            type: .playlist,
                            sourcePath: thumbPath,
                            dateModified: playlist.dateModified,
                            requestedPixelDimension: Self.fullSizeArtworkCacheDimension,
                            sourceCompositeKey: artworkSourceKey
                        )
                    )
                    cached += 1
                } catch let error as ArtworkDownloadError where error.isRequestDeferred {
                    continue
                } catch {
                    EnsembleLogger.debug("⚠️ Failed to cache artwork for playlist \(playlist.title): \(error.localizedDescription)")
                }
            }

            if cached > 0 {
                EnsembleLogger.debug("🖼️ Cached artwork for \(cached) playlists (\(sourceId.compositeKey))")
            }
        } catch {
            EnsembleLogger.debug("⚠️ Failed to fetch playlists for artwork caching: \(error.localizedDescription)")
        }
    }

    private func resolvedTrackSourceCompositeKey(for track: Track) -> String? {
        guard let sourceKey = track.sourceCompositeKey,
              MediaSourceIdentity.parse(sourceKey)?.libraryId != nil else {
            EnsembleLogger.debug("⚠️ Track has no valid library source key: \(track.id)")
            return nil
        }
        return sourceKey
    }

    private func resolveTrackCapability<Capability>(
        for track: Track,
        capability: String,
        as _: Capability.Type
    ) async throws -> (Capability, SyncProviderResolver.ProviderResolution) {
        guard let sourceKey = resolvedTrackSourceCompositeKey(for: track) else {
            throw MusicSourceRoutingError.invalidSourceKey(track.sourceCompositeKey)
        }
        let match = try providerResolver.requireCapabilityMatchingSourceScope(
            sourceKey: sourceKey,
            name: capability,
            as: Capability.self
        )
        let resolvedSourceKey = match.provider.sourceIdentifier.compositeKey
        return (
            match.capability,
            SyncProviderResolver.ProviderResolution(
                sourceKey: resolvedSourceKey,
                provider: match.provider,
                usedServerScope: resolvedSourceKey != sourceKey
            )
        )
    }

    private func logStreamProviderResolution(_ resolution: SyncProviderResolver.ProviderResolution) {
        guard !resolution.usedServerScope else {
            EnsembleLogger.debug("🔍 Using provider for server-scoped source")
            return
        }

        guard let sourceKey = resolution.sourceKey else {
            EnsembleLogger.debug("🔍 Using provider without source key")
            return
        }

        guard let identity = MediaSourceIdentity.parse(sourceKey),
              let libraryId = identity.libraryId else {
            EnsembleLogger.debug("🔍 Using provider for sourceKey: \(sourceKey)")
            return
        }

        if let account = accountManager.plexAccounts.first(where: { $0.id == identity.accountId }),
           let server = account.servers.first(where: { $0.id == identity.serverId }) {
            EnsembleLogger.debug("🔍 Using provider for server: \(server.name) (ID: \(identity.serverId), Library: \(libraryId))")
        } else {
            EnsembleLogger.debug("🔍 Using provider for sourceKey: \(sourceKey)")
        }
    }

    /// Refresh playlists for a specific server after a mutation so CoreData stays in sync.
    private func refreshServerPlaylists(
        serverSourceKey: String,
        trigger: PlaylistRefreshController.Trigger = .mutationRefresh
    ) async {
        guard let persistenceOperation = beginSourcePersistenceOperation(sourceKey: serverSourceKey) else {
            return
        }
        defer { finishSourcePersistenceOperation(persistenceOperation) }

        do {
            guard let result = try await playlistRefreshController.refreshServer(
                serverSourceKey: serverSourceKey,
                providers: persistenceOperation.providers,
                writer: libraryWriter,
                trigger: trigger
            ) else {
                return
            }

            guard !Task.isCancelled, isSourcePersistenceOperationCurrent(persistenceOperation) else { return }
            if case .downloadedPlaylist = trigger,
               !result.playlistResult.hasMaterialChanges {
                return
            }
            await cachePlaylistArtwork(sourceId: result.sourceId, provider: result.provider)
            guard !Task.isCancelled, isSourcePersistenceOperationCurrent(persistenceOperation) else { return }
            publishContentChangeIfNeeded(
                for: result.sourceId,
                playlistResult: result.playlistResult,
                syncedAt: Date()
            )
            notifyPlaylistRefreshCompleted(serverSourceKey: result.serverSourceKey)
        } catch is CancellationError {
            EnsembleLogger.debug("⏹️ SyncCoordinator: Playlist refresh cancelled for \(serverSourceKey)")
        } catch {
            EnsembleLogger.debug("⚠️ SyncCoordinator: Playlist refresh failed for \(serverSourceKey): \(error.localizedDescription)")
        }
    }

    private func persistLastPlaylistTarget(from playlist: Playlist) {
        let previousTarget = lastServerPlaylistTarget(forServerSourceKey: playlist.sourceCompositeKey)
        let title = playlist.title.isEmpty && previousTarget?.id == playlist.id
            ? previousTarget?.title ?? ""
            : playlist.title
        let target = LastPlaylistTarget(
            id: playlist.id,
            title: title,
            sourceCompositeKey: playlist.sourceCompositeKey
        )
        if let serverSourceKey = playlist.sourceCompositeKey {
            lastPlaylistTargetsByServer[serverSourceKey] = target
            Self.saveLastPlaylistTargetsByServer(lastPlaylistTargetsByServer)
        }
        Self.saveLastPlaylistTarget(target)
        lastPlaylistTarget = target
    }

    public func rememberLastPlaylistTarget(_ playlist: Playlist) {
        persistLastPlaylistTarget(from: playlist)
    }

    /// Keeps the "Add to <playlist>" quick action's name in step with a rename of its playlist.
    public func renameLastPlaylistTarget(id: String, sourceCompositeKey: String?, title: String) {
        let renamed = LastPlaylistTarget(id: id, title: title, sourceCompositeKey: sourceCompositeKey)
        if let sourceCompositeKey, lastPlaylistTargetsByServer[sourceCompositeKey]?.id == id {
            lastPlaylistTargetsByServer[sourceCompositeKey] = renamed
            Self.saveLastPlaylistTargetsByServer(lastPlaylistTargetsByServer)
        }
        if lastPlaylistTarget?.id == id, lastPlaylistTarget?.sourceCompositeKey == sourceCompositeKey {
            Self.saveLastPlaylistTarget(renamed)
            lastPlaylistTarget = renamed
        }
    }

    private func clearLastPlaylistTargetIfNeeded(deletedPlaylist: Playlist) {
        guard let deletedSourceKey = deletedPlaylist.sourceCompositeKey else { return }

        lastPlaylistTargetsByServer = lastPlaylistTargetsByServer.filter { sourceKey, target in
            !(sourceKey == deletedSourceKey && target.id == deletedPlaylist.id)
        }
        Self.saveLastPlaylistTargetsByServer(lastPlaylistTargetsByServer)

        if let lastPlaylistTarget,
           lastPlaylistTarget.id == deletedPlaylist.id,
           lastPlaylistTarget.sourceCompositeKey == deletedSourceKey {
            self.lastPlaylistTarget = nil
            let defaults = UserDefaults.standard
            defaults.removeObject(forKey: Self.lastPlaylistIdKey)
            defaults.removeObject(forKey: Self.lastPlaylistTitleKey)
            defaults.removeObject(forKey: Self.lastPlaylistSourceKey)
        }
    }

    private func clearLastPlaylistTargets(forServerSourceKey serverSourceKey: String) {
        lastPlaylistTargetsByServer.removeValue(forKey: serverSourceKey)
        Self.saveLastPlaylistTargetsByServer(lastPlaylistTargetsByServer)

        if let lastPlaylistTarget,
           lastPlaylistTarget.sourceCompositeKey == serverSourceKey {
            self.lastPlaylistTarget = nil
            let defaults = UserDefaults.standard
            defaults.removeObject(forKey: Self.lastPlaylistIdKey)
            defaults.removeObject(forKey: Self.lastPlaylistTitleKey)
            defaults.removeObject(forKey: Self.lastPlaylistSourceKey)
        }
    }

    public func lastPlaylistTarget(forServerSourceKey serverSourceKey: String?) -> LastPlaylistTarget? {
        // A Shared Playlist takes songs from any source, so the most recent one wins over a server's own.
        if let lastPlaylistTarget, lastPlaylistTarget.cloudPlaylistID != nil { return lastPlaylistTarget }
        return lastServerPlaylistTarget(forServerSourceKey: serverSourceKey)
    }

    /// The server playlist last added to for this server, passing over a Shared Playlist target.
    public func lastServerPlaylistTarget(forServerSourceKey serverSourceKey: String?) -> LastPlaylistTarget? {
        guard let serverSourceKey else { return lastPlaylistTarget?.cloudPlaylistID == nil ? lastPlaylistTarget : nil }
        if let target = lastPlaylistTargetsByServer[serverSourceKey] {
            return target
        }
        if let lastPlaylistTarget, lastPlaylistTarget.sourceCompositeKey == serverSourceKey {
            return lastPlaylistTarget
        }
        return nil
    }

    internal func setLastPlaylistTargetForTesting(_ target: LastPlaylistTarget?, serverSourceKey: String?) {
        if let serverSourceKey {
            if let target {
                lastPlaylistTargetsByServer[serverSourceKey] = target
            } else {
                lastPlaylistTargetsByServer.removeValue(forKey: serverSourceKey)
            }
            Self.saveLastPlaylistTargetsByServer(lastPlaylistTargetsByServer)
        }

        lastPlaylistTarget = target
        let defaults = UserDefaults.standard
        if let target {
            defaults.set(target.id, forKey: Self.lastPlaylistIdKey)
            defaults.set(target.title, forKey: Self.lastPlaylistTitleKey)
            defaults.set(target.sourceCompositeKey, forKey: Self.lastPlaylistSourceKey)
        } else {
            defaults.removeObject(forKey: Self.lastPlaylistIdKey)
            defaults.removeObject(forKey: Self.lastPlaylistTitleKey)
            defaults.removeObject(forKey: Self.lastPlaylistSourceKey)
        }
    }

    private static func saveLastPlaylistTarget(_ target: LastPlaylistTarget) {
        let defaults = UserDefaults.standard
        defaults.set(target.id, forKey: lastPlaylistIdKey)
        defaults.set(target.title, forKey: lastPlaylistTitleKey)
        defaults.set(target.sourceCompositeKey, forKey: lastPlaylistSourceKey)
    }

    private static func loadLastPlaylistTarget() -> LastPlaylistTarget? {
        let defaults = UserDefaults.standard
        guard
            let id = defaults.string(forKey: lastPlaylistIdKey),
            let title = defaults.string(forKey: lastPlaylistTitleKey)
        else {
            return nil
        }
        return LastPlaylistTarget(
            id: id,
            title: title,
            sourceCompositeKey: defaults.string(forKey: lastPlaylistSourceKey)
        )
    }

    private static func saveLastPlaylistTargetsByServer(_ targets: [String: LastPlaylistTarget]) {
        let defaults = UserDefaults.standard
        guard let data = try? JSONEncoder().encode(targets) else { return }
        defaults.set(data, forKey: lastPlaylistTargetsByServerKey)
    }

    private static func loadLastPlaylistTargetsByServer() -> [String: LastPlaylistTarget] {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: lastPlaylistTargetsByServerKey),
              let decoded = try? JSONDecoder().decode([String: LastPlaylistTarget].self, from: data) else {
            return [:]
        }
        return decoded
    }
    
    // MARK: - Network Monitoring
    
    /// Set up observation of network state changes
    private func setupNetworkMonitoring() {
        subscriptions.append(networkMonitor.snapshots().dropFirst().observe(self) { coordinator, snapshot in
            Task { await coordinator.handleObservedNetworkState(snapshot.state) }
        })
    }

    private func setupSourceConfigurationMonitoring() {
        subscriptions.append(accountManager.sourceConfigurations().dropFirst().observe(self) { coordinator, _ in
            coordinator.refreshHealthForNewlyEnabledServers()
        })
    }

    private func refreshHealthForNewlyEnabledServers() {
        let enabledServerKeys = enabledServerKeysForHealthChecks()
        let newlyEnabledServerKeys = enabledServerKeys.subtracting(enabledServerKeysSnapshot)
        enabledServerKeysSnapshot = enabledServerKeys

        guard !newlyEnabledServerKeys.isEmpty else { return }
        serverHealthChecker.prepopulateUnknownStates()
        scheduleHealthRefresh(reason: .accountInventoryRefresh, forceServerRefresh: true)
    }

    /// Runs or joins an authoritative server health refresh and publishes its dependent state.
    public func refreshServerHealthStates() async {
        scheduleHealthRefresh(reason: .accountInventoryRefresh, forceServerRefresh: true)
        await refreshOrchestrator.waitForActiveHealthRefresh()
    }

    public func handleAppWillEnterForeground() async {
        if accountManager.enforceAuthTokenPolicy() {
            refreshProviders()
        }

        let currentState = networkMonitor.networkState

        EnsembleLogger.debug("🌐 SyncCoordinator: App entering foreground with state \(currentState.description)")
        UserJourneyLogger.log(
            context: "network",
            event: "appForeground",
            details: ["state": currentState.description]
        )

        applyNetworkState(currentState)
        switch currentState {
        case .online:
            scheduleHealthRefresh(reason: .appForeground, forceServerRefresh: false)
        case .offline, .limited:
            EnsembleLogger.debug("🌐 SyncCoordinator: Foreground health refresh skipped because app is offline")
            updateSourceConnectionStates()
        case .unknown:
            break
        }
    }

    private func handleObservedNetworkState(_ state: NetworkState) async {
        let previous = lastObservedNetworkState
        lastObservedNetworkState = state
        let reason: RefreshOrchestrator.HealthRefreshReason?
        let transition: String
        if !previous.isConnected, state.isConnected {
            reason = .networkReconnect
            transition = "reconnect"
        } else if previous.isConnected, !state.isConnected {
            reason = nil
            transition = "disconnect"
        } else if case .online(let from) = previous, case .online(let to) = state, from != to {
            reason = .interfaceSwitch(from: from, to: to)
            transition = "interfaceSwitch(\(from.description)->\(to.description))"
            EnsembleLogger.debug("🌐 SyncCoordinator: Detected interface switch \(from.description) -> \(to.description)")
        } else {
            reason = nil
            transition = "none"
        }
        UserJourneyLogger.log(
            context: "network",
            event: "stateChanged",
            details: [
                "from": previous.description,
                "to": state.description,
                "transition": transition
            ]
        )
        applyNetworkState(state)
        if state == .offline || state == .limited {
            updateSourceConnectionStates()
        }
        if !hasCompletedInitialNetworkTransition, previous == .unknown, state.isConnected {
            hasCompletedInitialNetworkTransition = true
        } else if let reason {
            await serverHealthChecker.invalidateConnectionHealth()
            EnsembleLogger.debug("🖼️ SyncCoordinator: Early artwork cache invalidation for network transition")
            await onConnectionsRefreshed?()
            scheduleHealthRefresh(reason: reason, forceServerRefresh: true)
        }
        if state.isConnected, hasPendingBackgroundRefresh,
           periodicSyncTimer != nil, periodicSyncTask == nil {
            // A foreground attempt may have preceded NWPathMonitor's fresh path.
            // Reuse the foreground work owner so backgrounding cancels recovery.
            periodicSyncTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.periodicSyncTask = nil }
                await self.refreshOrchestrator.waitForActiveHealthRefresh()
                guard !Task.isCancelled, self.periodicSyncTimer != nil else { return }
                await self.resumePendingBackgroundRefresh()
            }
        }
    }

    private func applyNetworkState(_ state: NetworkState) {
        switch state {
        case .offline, .limited:
            if !isOffline { isOffline = true }
        case .online:
            if isOffline { isOffline = false }
        case .unknown:
            break
        }
    }

    private func scheduleHealthRefresh(reason: RefreshOrchestrator.HealthRefreshReason, forceServerRefresh: Bool) {
        let request = RefreshOrchestrator.HealthRefreshRequest(
            reason: reason,
            forceServerRefresh: forceServerRefresh
        )

        let didSchedule = refreshOrchestrator.scheduleHealthRefresh(
            request: request,
            now: nowProviderForTesting,
            shouldDeferForegroundHealthRefresh: shouldDeferForegroundHealthRefresh,
            eligibleServerKeysProvider: { self.enabledServerKeysForHealthChecks() },
            runRefresh: { [weak self] request, eligibleServerKeys, startedAt in
                guard let self else { return }

                // Capture pre-check states to detect unknown→connected transitions.
                let preCheckStates = self.serverHealthChecker.serverStates

                let summary = await self.runHealthChecks(
                    forceServerRefresh: request.forceServerRefresh,
                    eligibleServerKeys: eligibleServerKeys
                )
                await self.completeHealthRefresh(
                    preCheckStates: preCheckStates,
                    reasonDescription: request.reason.description,
                    summary: summary,
                    startedAt: startedAt,
                    completionMessage: "🌐 SyncCoordinator: Health refresh complete"
                )
            },
            didComplete: { [weak self] completionTime in
                guard let self else { return }
                self.isCheckingHealth = self.refreshOrchestrator.hasScheduledHealthRefresh
                self.lastHealthCheckCompletion = completionTime
            }
        )

        if didSchedule {
            isCheckingHealth = true
        }
        EnsembleLogger.debug(
            "🌐 SyncCoordinator: Health refresh request reason=\(reason.description) force=\(forceServerRefresh) scheduled=\(didSchedule)"
        )
    }

    private func enabledServerKeysForHealthChecks() -> Set<String> {
        var keys = Set<String>()

        for account in accountManager.plexAccounts {
            for server in account.servers where server.libraries.contains(where: \.isEnabled) {
                keys.insert("\(account.id):\(server.id)")
            }
        }

        return keys
    }

    private func runHealthChecks(
        forceServerRefresh: Bool,
        eligibleServerKeys: Set<String>
    ) async -> ServerHealthChecker.CheckSummary {
        if let healthCheckRunnerForTesting {
            return await healthCheckRunnerForTesting(forceServerRefresh, eligibleServerKeys)
        }

        return await serverHealthChecker.checkAllServers(
            forceRefresh: forceServerRefresh,
            eligibleServerKeys: eligibleServerKeys
        )
    }

    // MARK: - Targeted Server Health Checks

    /// Trigger a health check for a specific server identified by sourceCompositeKey.
    /// Called by PlaybackService when a playback failure indicates the server may be unreachable.
    /// Updates serverStates and source connection states so TrackAvailabilityResolver reacts.
    public func triggerServerHealthCheck(sourceKey: String) async {
        guard let server = MediaSourceIdentity.parse(sourceKey) else { return }

        EnsembleLogger.debug("🏥 SyncCoordinator: Targeted health check for server \(server.accountId):\(server.serverId)")

        let state = await serverHealthChecker.checkServer(
            accountId: server.accountId,
            serverId: server.serverId
        )
        updateSourceConnectionStates()

        EnsembleLogger.debug("🏥 SyncCoordinator: Targeted health check result: \(state)")
    }

    /// Check whether a server is known to be available based on cached health state.
    /// Returns false if the server is offline, degraded-offline, or has no cached state.
    public func isServerAvailable(sourceKey: String?) -> Bool {
        guard let server = MediaSourceIdentity.parse(sourceKey) else {
            return true // Assume available if we can't determine the server
        }
        let serverKey = "\(server.accountId):\(server.serverId)"
        guard let state = serverHealthChecker.serverStates[serverKey] else {
            return true // No cached state means we haven't checked — assume available
        }
        return state.isAvailable
    }

    /// Optimistic availability check for preflight operations like queue filtering and artwork loading.
    /// Returns true if the server is available OR if health checks haven't completed yet
    /// (.unknown/.connecting). This avoids premature local-file fallback during startup
    /// when health checks are still in flight. The actual request remains authoritative.
    public func isServerPossiblyAvailable(sourceKey: String?) -> Bool {
        guard let server = MediaSourceIdentity.parse(sourceKey) else {
            return true
        }
        let serverKey = "\(server.accountId):\(server.serverId)"
        guard let state = serverHealthChecker.serverStates[serverKey] else {
            return true
        }
        switch state {
        case .connected, .degraded, .unknown, .connecting:
            return true
        case .offline:
            return false
        }
    }

    internal func handleObservedNetworkStateForTesting(_ state: NetworkState) async {
        await handleObservedNetworkState(state)
    }

    internal func awaitHealthRefreshForTesting() async {
        await refreshOrchestrator.awaitHealthRefreshForTesting()
    }

    internal func awaitSourceConfigurationHealthRefreshForTesting() async {
        await Task.yield()
        await refreshOrchestrator.awaitHealthRefreshForTesting()
    }

    internal func setLastHealthRefreshForTesting(_ date: Date?) {
        refreshOrchestrator.setLastHealthRefreshForTesting(date)
    }

    internal func installSyncProviderForTesting(
        _ provider: MusicSourceConnector,
        status: MusicSourceStatus? = nil
    ) {
        let source = provider.sourceIdentifier
        syncProviders[source.compositeKey] = provider
        registerCurrentProviders(
            enforceSourceConfiguration: false,
            preserveUnchangedRevisions: false
        )
        if let status {
            sourceStatuses[source] = status
        } else if sourceStatuses[source] == nil {
            sourceStatuses[source] = MusicSourceStatus()
        }
    }

    /// Run early health checks at startup and update source connection states.
    /// Routes through the same cooldown tracking as `scheduleHealthRefresh` so
    /// the initial Unknown→Online network transition won't trigger a duplicate pass.
    public func performStartupHealthChecks() async {
        let didRun = await runStartupHealthChecksIfNeeded(
            reason: "early health checks",
            completionMessage: "🏥 SyncCoordinator: Startup health checks complete"
        )
        if !didRun {
            EnsembleLogger.debug("🏥 SyncCoordinator: Skipping early health checks — startup sync already handling them")
        }
    }

    /// Update source statuses with current connection states from health checker
    private func updateSourceConnectionStates() {
        for account in accountManager.plexAccounts {
            for server in account.servers {
                for library in server.libraries where library.isEnabled {
                    let sourceId = MusicSourceIdentifier(
                        type: .plex,
                        accountId: account.id,
                        serverId: server.id,
                        libraryId: library.key
                    )
                    
                    // Get connection state from health checker
                    let connectionState = serverHealthChecker.getServerState(
                        accountId: account.id,
                        serverId: server.id
                    )
                    
                    // Update status preserving sync state
                    if let currentStatus = sourceStatuses[sourceId] {
                        sourceStatuses[sourceId] = MusicSourceStatus(
                            syncStatus: currentStatus.syncStatus,
                            connectionState: connectionState
                        )
                    } else {
                        sourceStatuses[sourceId] = MusicSourceStatus(
                            syncStatus: .idle,
                            connectionState: connectionState
                        )
                    }
                }
            }
        }
    }

    // MARK: - Provider Access

    /// Returns normalized lyrics access for the exact configured source.
    public func lyricsProvider(for sourceCompositeKey: String?) -> MusicSourceLyricsProviding? {
        providerResolver.resolve(
            sourceKey: sourceCompositeKey,
            allowServerScope: false
        )?.provider as? MusicSourceLyricsProviding
    }

    private func fileInfoProvider(for sourceCompositeKey: String?) -> MusicSourceFileInfoProviding? {
        providerResolver.resolve(
            sourceKey: sourceCompositeKey,
            allowServerScope: false
        )?.provider as? MusicSourceFileInfoProviding
    }

    // MARK: - Radio Provider Factory

    /// Create a radio provider for a specific music source
    /// Returns nil if the source doesn't support radio or isn't configured
    /// - Parameter sourceKey: The music source composite key
    public func makeRadioProvider(for sourceKey: String) -> MusicSourceRadioProviding? {
        providerResolver.resolve(sourceKey: sourceKey, allowServerScope: true)?.provider
            as? MusicSourceRadioProviding
    }
    
    /// The provider of a source's own track similarity, or nil when the source has none.
    public func makeSimilarityProvider(for sourceKey: String) -> MusicSourceSimilarityProviding? {
        providerResolver.resolve(sourceKey: sourceKey, allowServerScope: true)?.provider
            as? MusicSourceSimilarityProviding
    }

    // MARK: - Periodic Sync During Active Use
    
    /// One foreground timer drives library sync and downloaded-playlist fallback checks.
    public func startPeriodicSync() {
        guard periodicSyncTimer == nil else { return }
        if lastPeriodicLibrarySyncAt == nil {
            lastPeriodicLibrarySyncAt = nowProviderForTesting()
        }
        let timer = Timer.scheduledTimer(
            withTimeInterval: Self.downloadedPlaylistRefreshInterval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.periodicSyncTimer != nil, self.periodicSyncTask == nil else { return }
                self.periodicSyncTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.periodicSyncTask = nil }
                    await self.performPeriodicSync()
                }
            }
        }
        timer.tolerance = 60
        periodicSyncTimer = timer
        EnsembleLogger.debug("Started foreground sync timer with a five-minute fallback check")
    }

    public func stopPeriodicSync() {
        periodicSyncTimer?.invalidate()
        periodicSyncTimer = nil
        periodicSyncTask?.cancel()
        EnsembleLogger.debug("Stopped foreground sync timer")
    }

    private func performPeriodicSync() async {
        guard !Task.isCancelled, !isOffline, !isSyncing, networkMonitor.isConnected else { return }

        if hasPendingBackgroundRefresh {
            await resumePendingBackgroundRefresh()
            guard !Task.isCancelled else { return }
        }
        let now = nowProviderForTesting()
        let libraryAge = now.timeIntervalSince(lastPeriodicLibrarySyncAt ?? .distantPast)
        if libraryAge < 0 || libraryAge >= periodicLibrarySyncInterval {
            lastPeriodicLibrarySyncAt = now
            EnsembleLogger.debug("Performing periodic incremental library sync")
            await syncAllIncremental()
        }
        guard !Task.isCancelled else { return }
        await performDownloadedPlaylistSync()
    }

    private func performDownloadedPlaylistSync() async {
        guard !Task.isCancelled, !isOffline, !isSyncing, networkMonitor.isConnected,
              let serverSourceKeys = downloadedPlaylistServerSourceKeys?(),
              !serverSourceKeys.isEmpty else { return }

        for serverSourceKey in serverSourceKeys.sorted() {
            guard !Task.isCancelled else { return }
            do {
                // Only a successful complete inventory satisfies this fallback, including
                // manual/WebSocket refreshes.
                if let lastInventory = try await libraryWriter.lastPlaylistInventoryAt(serverSourceKey) {
                    let age = nowProviderForTesting().timeIntervalSince(lastInventory)
                    if age >= 0, age < Self.downloadedPlaylistRefreshInterval { continue }
                }
                guard !Task.isCancelled,
                      downloadedPlaylistServerSourceKeys?().contains(serverSourceKey) == true else { continue }
                await refreshServerPlaylists(
                    serverSourceKey: serverSourceKey,
                    trigger: .downloadedPlaylist
                )
            } catch {
                EnsembleLogger.debug("Downloaded-playlist freshness read failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - WebSocket-Triggered Sync

    /// Trigger an incremental sync for a specific library section.
    /// Called by `PlexWebSocketCoordinator` when a library update notification arrives.
    public func syncSectionIncremental(sectionKey: String, serverKey: String) async {
        await syncSectionIncremental(sectionKey: sectionKey, serverKey: serverKey, changes: [])
    }

    func syncSectionIncremental(
        sectionKey: String,
        serverKey: String,
        changes: Set<PlexLibraryChange>
    ) async {
        guard !isOffline else {
            EnsembleLogger.debug("🔌 SyncCoordinator: Skipping WebSocket-triggered sync for section \(sectionKey) while offline")
            return
        }

        let resolutions = webSocketSyncController.resolveSections(
            sectionKey: sectionKey,
            serverKey: serverKey,
            providers: syncProviders,
            knownSources: Set(sourceStatuses.keys)
        )
        guard !resolutions.isEmpty else {
            EnsembleLogger.error("🔌 SyncCoordinator: No provider found for server \(serverKey) section \(sectionKey) — providers: \(syncProviders.keys.joined(separator: ", "))")
            return
        }

        EnsembleLogger.debug("🔌 SyncCoordinator: WebSocket-triggered incremental sync for section \(sectionKey) (sources=\(resolutions.count), items=\(changes.count))")

        for resolution in resolutions {
            _ = await reconcilePlexLibraryChanges(changes, resolution: resolution)
            await syncIncremental(source: resolution.sourceId)
            EnsembleLogger.debug("🔌 SyncCoordinator: Incremental sync completed for section \(sectionKey) (source=\(resolution.compositeKey))")
        }
    }

    private func reconcilePlexLibraryChanges(
        _ changes: Set<PlexLibraryChange>,
        resolution: WebSocketSyncController.SectionResolution
    ) async -> Bool {
        while let activeSync = activeSourceSyncs[resolution.sourceId.compositeKey] {
            _ = await activeSync.task.value
            guard !Task.isCancelled else { return false }
            await Task.yield()
        }
        let outcome = await runSourceSyncSingleFlight(source: resolution.sourceId, joinExisting: false) { [self] in
            guard let operation = beginSourcePersistenceOperation(sourceKey: resolution.sourceId.compositeKey) else {
                return .failure(message: "Source configuration is unavailable.")
            }
            defer { finishSourcePersistenceOperation(operation) }
            guard let provider = operation.providers[resolution.sourceId.compositeKey] as? MusicSourceChangeFetching else {
                return .failure(message: "Source cannot fetch live changes.")
            }
            do {
                let hints = Set(changes.map(\.hint))
                if hints.isEmpty || hints.contains(where: \.isDeleted) {
                    try await libraryWriter.invalidateInventory(for: resolution.sourceId)
                }
                let result = try await libraryWriter.applyChanges(
                    try await provider.fetchChanges(hints),
                    to: resolution.sourceId
                )
                guard isSourcePersistenceOperationCurrent(operation) else {
                    return .failure(message: "Source configuration changed.")
                }
                await processReparentedTracks()
                guard isSourcePersistenceOperationCurrent(operation) else {
                    return .failure(message: "Source configuration changed.")
                }
                await processArtworkInvalidations()
                guard isSourcePersistenceOperationCurrent(operation) else {
                    return .failure(message: "Source configuration changed.")
                }
                publishContentChangeIfNeeded(for: resolution.sourceId, libraryResult: result, syncedAt: Date())
                if result.hasMaterialChanges {
                    libraryChanges?.send(.catalogChanged)
                }
                return .success
            } catch {
                // Keep reconciliation due even when targeted metadata has no timestamp delta to replay.
                try? await libraryWriter.invalidateInventory(for: resolution.sourceId)
                EnsembleLogger.error(
                    "🔌 SyncCoordinator: Targeted Plex reconciliation failed for \(resolution.compositeKey): \(error.localizedDescription)"
                )
                return .failure(message: "Targeted Plex reconciliation failed.")
            }
        }
        return outcome == .success
    }

    /// Trigger a playlist-only sync for a specific server.
    /// Called by `PlexWebSocketCoordinator` when a playlist update notification arrives.
    /// Does not depend on `isSyncing` so it can run alongside library sync.
    public func syncServerPlaylistsIncremental(serverKey: String) async {
        EnsembleLogger.debug("🔌 SyncCoordinator: WebSocket-triggered playlist sync for server \(serverKey)")
        let serverSourceKey = "plex:\(serverKey)"
        guard let persistenceOperation = beginSourcePersistenceOperation(sourceKey: serverSourceKey) else {
            return
        }
        defer { finishSourcePersistenceOperation(persistenceOperation) }

        do {
            guard let result = try await webSocketSyncController.refreshServerPlaylists(
                serverKey: serverKey,
                providers: persistenceOperation.providers,
                writer: libraryWriter,
                playlistRefreshController: playlistRefreshController
            ) else {
                EnsembleLogger.error("🔌 SyncCoordinator: No playlist refresh result for server \(serverKey)")
                return
            }
            guard isSourcePersistenceOperationCurrent(persistenceOperation) else { return }
            await cachePlaylistArtwork(sourceId: result.sourceId, provider: result.provider)
            guard isSourcePersistenceOperationCurrent(persistenceOperation) else { return }
            publishContentChangeIfNeeded(
                for: result.sourceId,
                playlistResult: result.playlistResult,
                syncedAt: Date()
            )
            EnsembleLogger.debug("🔌 SyncCoordinator: Playlist sync completed for server \(serverKey), posting notification")
            notifyPlaylistRefreshCompleted(serverSourceKey: result.serverSourceKey)
        } catch is CancellationError {
            EnsembleLogger.debug("⏹️ SyncCoordinator: Playlist sync cancelled for server \(serverKey)")
        } catch {
            EnsembleLogger.error("🔌 SyncCoordinator: Playlist sync failed for server \(serverKey): \(error.localizedDescription)")
        }
    }

    /// WebSocket acceleration changes library freshness, not the missed-event fallback.
    public func adjustTimersForWebSocket(hasActiveWebSocket: Bool) {
        periodicLibrarySyncInterval = hasActiveWebSocket ? 4 * 60 * 60 : 60 * 60
    }

    private func notifyPlaylistRefreshCompleted(serverSourceKey: String) {
        emit(.playlistsRefreshed(serverSourceKey: serverSourceKey))
    }

    /// Sends an event to everything listening on `events()`.
    func emit(_ event: Event) {
        eventBroadcast.send(event)
    }

    private func runStartupHealthChecksIfNeeded(
        reason: String,
        completionMessage: String
    ) async -> Bool {
        let eligibleServers = enabledServerKeysForHealthChecks()
        guard !eligibleServers.isEmpty else { return false }
        isCheckingHealth = true

        let didRun = await refreshOrchestrator.runStartupHealthChecksIfNeeded(
            now: nowProviderForTesting,
            runRefresh: { [weak self] in
                guard let self else { return }
                let healthCheckStart = self.nowProviderForTesting()
                EnsembleLogger.debug("🏥 SyncCoordinator: Running \(reason) for \(eligibleServers.count) server(s)...")

                let preCheckStates = self.serverHealthChecker.serverStates
                let summary = await self.runHealthChecks(
                    forceServerRefresh: false,
                    eligibleServerKeys: eligibleServers
                )
                await self.completeHealthRefresh(
                    preCheckStates: preCheckStates,
                    reasonDescription: reason,
                    summary: summary,
                    startedAt: healthCheckStart,
                    completionMessage: completionMessage
                )
            },
            didComplete: { [weak self] completionTime in
                guard let self else { return }
                self.isCheckingHealth = self.refreshOrchestrator.hasScheduledHealthRefresh
                self.lastHealthCheckCompletion = completionTime
            }
        )
        if !didRun {
            isCheckingHealth = false
        }
        return didRun
    }

    private func completeHealthRefresh(
        preCheckStates: [String: ServerConnectionState],
        reasonDescription: String,
        summary: ServerHealthChecker.CheckSummary,
        startedAt: Date,
        completionMessage: String
    ) async {
        updateSourceConnectionStates()

        let postCheckStates = serverHealthChecker.serverStates
        let anyBecameAvailable = preCheckStates.contains { key, preState in
            guard !preState.isAvailable else { return false }
            return postCheckStates[key]?.isAvailable == true
        }
        if anyBecameAvailable {
            libraryChanges?.send(.artworkServersAvailable)
        }

        let duration = nowProviderForTesting().timeIntervalSince(startedAt)
        EnsembleLogger.debug(
            "\(completionMessage) in \(String(format: "%.2f", duration))s — checked=\(summary.checkedCount), skipped=\(summary.skippedCount), reason=\(reasonDescription)"
        )
    }
}

private extension SyncCoordinator {
    func syncAll(registrations: [ConfiguredSourceProvider]) async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        var syncedServerKeys = Set<String>()
        for registration in registrations {
            let provider = registration.provider
            let source = provider.sourceIdentifier
            let shouldSyncPlaylists = syncedServerKeys.insert(MediaSourceIdentity.serverSourceKey(for: source)).inserted
            _ = await runSourceSyncSingleFlight(source: source) {
                await self.syncFullSource(
                    registration,
                    source: source,
                    shouldSyncPlaylists: shouldSyncPlaylists,
                    publishGlobalSyncState: false,
                    libraryProgressWeight: 0.7,
                    playlistProgressBase: 0.8,
                    playlistProgressWeight: 0.2,
                    cacheArtworkAfterLibrarySync: true
                )
            }
        }
    }

    func sync(
        sources: [MusicSourceIdentifier],
        registrations: [ConfiguredSourceProvider]
    ) async {
        var uniqueSources: [MusicSourceIdentifier] = []
        var seenCompositeKeys = Set<String>()
        for source in sources where seenCompositeKeys.insert(source.compositeKey).inserted {
            uniqueSources.append(source)
        }
        guard !uniqueSources.isEmpty else { return }

        let shouldPublishGlobalSyncState = !isSyncing
        if shouldPublishGlobalSyncState {
            isSyncing = true
        }
        defer {
            if shouldPublishGlobalSyncState {
                isSyncing = false
            }
        }

        for source in uniqueSources {
            _ = await syncSingleSource(source, registrations: registrations, publishGlobalSyncState: false)
        }
    }

    func syncAllIncremental(registrations: [ConfiguredSourceProvider]) async {
        guard !isSyncing else {
            EnsembleLogger.debug("⏳ syncAllIncremental: Already syncing, skipping")
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        EnsembleLogger.debug("🔄 syncAllIncremental: Starting...")

        var syncedServerKeys = Set<String>()
        for registration in registrations {
            let provider = registration.provider
            let source = provider.sourceIdentifier
            let shouldSyncPlaylists = syncedServerKeys.insert(MediaSourceIdentity.serverSourceKey(for: source)).inserted
            guard let lastSyncDate = await loadLastSyncDate(for: source) else {
                EnsembleLogger.debug("⚠️ No previous sync found for \(source.compositeKey), performing full sync")
                _ = await runSourceSyncSingleFlight(source: source) {
                    await self.syncFullSource(
                        registration,
                        source: source,
                        shouldSyncPlaylists: shouldSyncPlaylists,
                        publishGlobalSyncState: false,
                        libraryProgressWeight: 0.9,
                        playlistProgressBase: 0.9,
                        playlistProgressWeight: 0.1,
                        cacheArtworkAfterLibrarySync: false
                    )
                }
                continue
            }

            _ = await runSourceSyncSingleFlight(source: source) {
                await self.syncIncrementalSource(
                    registration,
                    source: source,
                    lastSyncDate: lastSyncDate,
                    shouldSyncPlaylists: shouldSyncPlaylists,
                    logTimings: false,
                    cacheArtworkAfterSync: false
                )
            }
        }
    }

    func syncIncremental(
        source: MusicSourceIdentifier,
        registrations: [ConfiguredSourceProvider]
    ) async {
        guard let registration = registrations.first(where: { $0.provider.sourceIdentifier.compositeKey == source.compositeKey }) else { return }
        guard let lastSyncDate = await loadLastSyncDate(for: source) else {
            EnsembleLogger.debug("⚠️ No previous sync found for \(source.compositeKey), performing full sync")
            _ = await syncSingleSource(source, registrations: registrations, publishGlobalSyncState: true)
            return
        }

        _ = await runSourceSyncSingleFlight(source: source) {
            await self.syncIncrementalSource(
                registration,
                source: source,
                lastSyncDate: lastSyncDate,
                shouldSyncPlaylists: true,
                logTimings: true,
                cacheArtworkAfterSync: true
            )
        }
    }

    func performStartupSync(registrations: [ConfiguredSourceProvider]) async {
        EnsembleLogger.debug("🚀 Performing startup sync...")

        guard !isOffline else {
            EnsembleLogger.debug("📴 Offline - skipping startup sync")
            return
        }

        guard !isSyncing else {
            EnsembleLogger.debug("⏳ Sync already in progress - skipping startup sync")
            return
        }

        guard !registrations.isEmpty else {
            EnsembleLogger.debug("ℹ️ No sync providers configured - skipping startup sync")
            return
        }

        await waitForStartupHealthChecksIfNeeded()

        let ranStartupHealthChecks = await runStartupHealthChecksIfNeeded(
            reason: "startup sync",
            completionMessage: "🏥 Startup health checks complete"
        )
        if !enabledServerKeysForHealthChecks().isEmpty && !ranStartupHealthChecks {
            EnsembleLogger.debug("🏥 Skipping startup sync health checks — already handled by the early startup path")
            updateSourceConnectionStates()
        }

        var needsFullSync = false
        for registration in registrations {
            let provider = registration.provider
            let source = provider.sourceIdentifier

            if await sourceNeedsGenreMetadataRepair(source) {
                EnsembleLogger.info("🧩 Source \(source.compositeKey) has sparse restored genre metadata - forcing full sync repair")
                needsFullSync = true
                break
            }

            if let lastSyncDate = await loadLastSyncDate(for: source) {
                let hoursSinceSync = Date().timeIntervalSince(lastSyncDate) / 3600
                if hoursSinceSync > 24 {
                    EnsembleLogger.debug("⏰ Source \(source.compositeKey) last synced \(Int(hoursSinceSync)) hours ago - needs full sync")
                    needsFullSync = true
                    break
                }
            } else {
                EnsembleLogger.debug("⏰ Source \(source.compositeKey) has never been synced - needs full sync")
                needsFullSync = true
                break
            }
        }

        if needsFullSync {
            EnsembleLogger.debug("🔄 Starting full sync on startup...")
            await syncAll(registrations: registrations)
        } else {
            EnsembleLogger.debug("🔄 Starting incremental sync on startup...")
            await syncAllIncremental(registrations: registrations)
        }

        lastStartupSyncCompletion = Date()
    }

    private func waitForStartupHealthChecksIfNeeded() async {
        guard lastHealthCheckCompletion == nil,
              isCheckingHealth else {
            return
        }

        let startupHealthCheckPollNanoseconds: UInt64 = 100_000_000
        let startupHealthCheckWaitTimeout: TimeInterval = 12.0
        let waitStart = Date()
        EnsembleLogger.debug("🏥 SyncCoordinator: Waiting for in-flight startup health checks before sync")

        while lastHealthCheckCompletion == nil,
              isCheckingHealth,
              Date().timeIntervalSince(waitStart) < startupHealthCheckWaitTimeout {
            try? await Task.sleep(nanoseconds: startupHealthCheckPollNanoseconds)
        }

        if let completion = lastHealthCheckCompletion {
            let elapsed = completion.timeIntervalSince(waitStart)
            EnsembleLogger.debug(
                "🏥 SyncCoordinator: Startup sync unblocked after health checks in \(String(format: "%.2f", max(elapsed, 0)))s"
            )
        } else if isCheckingHealth {
            EnsembleLogger.debug(
                "🏥 SyncCoordinator: Timed out waiting for startup health checks after \(String(format: "%.2f", startupHealthCheckWaitTimeout))s"
            )
        }
    }

    private func syncSingleSource(
        _ source: MusicSourceIdentifier,
        registrations: [ConfiguredSourceProvider],
        publishGlobalSyncState: Bool
    ) async -> MusicSourceSyncOutcome {
        return await runSourceSyncSingleFlight(source: source) {
            guard let registration = registrations.first(where: { $0.provider.sourceIdentifier.compositeKey == source.compositeKey }) else {
                let message = "The music source is unavailable. Please try again."
                EnsembleLogger.error("Sync failed for \(source.compositeKey): \(message)")
                self.publishSourceSyncPreflightFailure(source: source, message: message)
                return .failure(message: message)
            }
            return await self.syncFullSource(
                registration,
                source: source,
                shouldSyncPlaylists: true,
                publishGlobalSyncState: publishGlobalSyncState,
                libraryProgressWeight: 0.8,
                playlistProgressBase: 0.8,
                playlistProgressWeight: 0.2,
                cacheArtworkAfterLibrarySync: false
            )
        }
    }

    @discardableResult
    private func syncFullSource(
        _ registration: ConfiguredSourceProvider,
        source: MusicSourceIdentifier,
        shouldSyncPlaylists: Bool,
        publishGlobalSyncState: Bool,
        libraryProgressWeight: Double,
        playlistProgressBase: Double,
        playlistProgressWeight: Double,
        cacheArtworkAfterLibrarySync: Bool,
        libraryCommitted: ((LibrarySyncResult) async -> Void)? = nil,
        playlistsCommitted: ((PlaylistSyncResult) async -> Void)? = nil
    ) async -> MusicSourceSyncOutcome {
        let provider = registration.provider
        guard let sourceWork = beginSourcePersistenceWork(for: registration) else {
            return staleSourceOutcome(for: source, publishFailure: true)
        }
        defer { finishSourcePersistenceWork(sourceWork.lease) }

        let shouldPublishGlobalSyncState = publishGlobalSyncState && !isSyncing
        if shouldPublishGlobalSyncState {
            isSyncing = true
        }
        defer {
            if shouldPublishGlobalSyncState {
                isSyncing = false
            }
        }

        let currentConnectionState = sourceStatuses[source]?.connectionState ?? .unknown
        let previousStatus = sourceStatuses[source]
        var libraryResult: LibrarySyncResult?
        sourceStatuses[source] = MusicSourceStatus(syncStatus: .syncing(progress: 0), connectionState: currentConnectionState)

        do {
            libraryResult = try await syncLibrary(
                provider,
                source: source,
                since: nil,
                progressHandler: { [self] progress in
                    Task { @MainActor in
                        guard isSourcePersistenceWorkCurrent(sourceKey: source.compositeKey, revision: sourceWork.revision, lease: sourceWork.lease) else { return }
                        throttledProgressUpdate(for: source, mappedProgress: progress * libraryProgressWeight)
                    }
                }
            )
            guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                return staleSourceOutcome(for: source)
            }

            await processReparentedTracks()
            guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                return staleSourceOutcome(for: source)
            }
            await processArtworkInvalidations()
            guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                return staleSourceOutcome(for: source)
            }

            if cacheArtworkAfterLibrarySync {
                await cacheArtworkForSource(sourceId: source, provider: provider)
                guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                    return staleSourceOutcome(for: source)
                }
            }

            try RefreshExecution.checkCancellation()
            if let libraryResult { await libraryCommitted?(libraryResult) }
            try RefreshExecution.checkCancellation()
            let playlistResult = try await syncPlaylistsIfNeeded(
                provider: provider,
                source: source,
                enabled: shouldSyncPlaylists,
                progressBase: playlistProgressBase,
                progressWeight: playlistProgressWeight,
                sourceWork: sourceWork
            )
            guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                return staleSourceOutcome(for: source)
            }
            await processArtworkInvalidations()
            guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                return staleSourceOutcome(for: source)
            }

            if cacheArtworkAfterLibrarySync, playlistResult != nil {
                await cachePlaylistArtwork(sourceId: source, provider: provider)
                guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                    return staleSourceOutcome(for: source)
                }
            }

            try RefreshExecution.checkCancellation()
            if let playlistResult { await playlistsCommitted?(playlistResult) }

            return await completeSourceSync(
                source: source,
                sourceWork: sourceWork,
                currentConnectionState: currentConnectionState,
                libraryResult: libraryResult,
                playlistResult: playlistResult
            )
        } catch {
            return failSourceSync(
                error,
                source: source,
                sourceWork: sourceWork,
                previousStatus: previousStatus,
                currentConnectionState: currentConnectionState,
                libraryResult: libraryResult
            )
        }
    }

    private func completeSourceSync(
        source: MusicSourceIdentifier,
        sourceWork: (revision: SourceProviderRevision, lease: SourcePersistenceLease),
        currentConnectionState: ServerConnectionState,
        libraryResult: LibrarySyncResult?,
        playlistResult: PlaylistSyncResult?
    ) async -> MusicSourceSyncOutcome {
        guard !Task.isCancelled else { return .failure(message: "Sync was cancelled.") }
        let syncedAt = Date()
        var resolvedConnectionState = currentConnectionState
        if source.type == .plex,
           let client = accountManager.makeAPIClient(accountId: source.accountId, serverId: source.serverId),
           let url = try? await client.getCurrentServerURL() {
            if case .degraded = currentConnectionState {
                resolvedConnectionState = .degraded(url: url)
            } else {
                resolvedConnectionState = .connected(url: url)
            }
        }
        guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
            return staleSourceOutcome(for: source)
        }
        if source == .appleMusic { accountManager.markAppleMusicInitialSyncCompleted() }
        sourceStatuses[source] = MusicSourceStatus(syncStatus: .lastSynced(syncedAt), connectionState: resolvedConnectionState)
        publishContentChangeIfNeeded(for: source, libraryResult: libraryResult, playlistResult: playlistResult, syncedAt: syncedAt)
        if libraryResult?.hasMaterialChanges == true || playlistResult?.hasMaterialChanges == true {
            libraryChanges?.send(.catalogChanged)
        }
        // A rejected (stale) library apply wrote nothing, so there is nothing for plays to follow.
        if libraryResult?.rejectedAsStale != true {
            requestListeningHistoryImport(for: source, libraryChanged: libraryResult?.changedNames == true)
        }
        if playlistResult?.rejectedAsStale == true {
            return .partial(message: "A newer playlist read superseded this one; playlists will be read again.")
        }
        if let unresolved = playlistResult?.unresolvedPlaylists, !unresolved.isEmpty {
            EnsembleLogger.info("Sync of \(source.compositeKey) is partial: \(unresolved.count) playlist bodies unresolved")
            return .partial(message: "\(unresolved.count) playlists could not be fully read and will be retried.")
        }
        return .success
    }

    /// After the library synced: reads the source's own play history, then brings imported plays up to the
    /// library's names, so Stats sees plays made elsewhere under today's names.
    private func requestListeningHistoryImport(for source: MusicSourceIdentifier, libraryChanged: Bool) {
        guard let importer = listeningHistoryImporter, let provider = syncProviders[source.compositeKey] else { return }
        Task(priority: .utility) {
            await importer.importHistory(source: source, provider: provider)
            await importer.refreshNames(source: source, libraryChanged: libraryChanged)
        }
    }

    private func failSourceSync(
        _ error: Error,
        source: MusicSourceIdentifier,
        sourceWork: (revision: SourceProviderRevision, lease: SourcePersistenceLease),
        previousStatus: MusicSourceStatus?,
        currentConnectionState: ServerConnectionState,
        libraryResult: LibrarySyncResult?
    ) -> MusicSourceSyncOutcome {
        guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
            return staleSourceOutcome(for: source)
        }
        publishCommittedLibraryChangesIfNeeded(libraryResult, source: source)
        if error is CancellationError || Task.isCancelled {
            restoreStatusAfterCancellation(for: source, previousStatus: previousStatus, fallbackConnectionState: currentConnectionState)
            return .failure(message: "Sync was cancelled.")
        }
        let message = syncErrorMessage(for: error)
        EnsembleLogger.error("Sync failed for \(source.compositeKey): \(message)")
        sourceStatuses[source] = MusicSourceStatus(
            syncStatus: .error(message),
            connectionState: effectiveConnectionState(for: currentConnectionState)
        )
        return .failure(message: message)
    }

    private func publishCommittedLibraryChangesIfNeeded(
        _ libraryResult: LibrarySyncResult?,
        source: MusicSourceIdentifier
    ) {
        guard libraryResult?.hasMaterialChanges == true else { return }
        publishContentChangeIfNeeded(for: source, libraryResult: libraryResult, syncedAt: Date())
        libraryChanges?.send(.catalogChanged)
    }

    private func syncIncrementalSource(
        _ registration: ConfiguredSourceProvider,
        source: MusicSourceIdentifier,
        lastSyncDate: Date,
        shouldSyncPlaylists: Bool,
        logTimings: Bool,
        cacheArtworkAfterSync: Bool,
        libraryCommitted: ((LibrarySyncResult) async -> Void)? = nil,
        playlistsCommitted: ((PlaylistSyncResult) async -> Void)? = nil
    ) async -> MusicSourceSyncOutcome {
        let provider = registration.provider
        guard let sourceWork = beginSourcePersistenceWork(for: registration) else {
            return staleSourceOutcome(for: source, publishFailure: true)
        }
        defer { finishSourcePersistenceWork(sourceWork.lease) }

        let overallStart = CFAbsoluteTimeGetCurrent()
        let currentConnectionState = sourceStatuses[source]?.connectionState ?? .unknown
        let previousStatus = sourceStatuses[source]
        var libraryResult: LibrarySyncResult?
        sourceStatuses[source] = MusicSourceStatus(syncStatus: .syncing(progress: 0), connectionState: currentConnectionState)

        do {
            libraryResult = try await syncLibrary(
                provider,
                source: source,
                since: lastSyncDate.addingTimeInterval(-5),
                progressHandler: { [self] progress in
                    Task { @MainActor in
                        guard isSourcePersistenceWorkCurrent(sourceKey: source.compositeKey, revision: sourceWork.revision, lease: sourceWork.lease) else { return }
                        throttledProgressUpdate(for: source, mappedProgress: progress * 0.9)
                    }
                }
            )
            guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                return staleSourceOutcome(for: source)
            }

            await processReparentedTracks()
            guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                return staleSourceOutcome(for: source)
            }
            await processArtworkInvalidations()
            guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                return staleSourceOutcome(for: source)
            }

            let playlistPhaseStart = CFAbsoluteTimeGetCurrent()
            try RefreshExecution.checkCancellation()
            if let libraryResult { await libraryCommitted?(libraryResult) }
            try RefreshExecution.checkCancellation()
            let playlistResult = try await syncPlaylistsIfNeeded(
                provider: provider,
                source: source,
                enabled: shouldSyncPlaylists,
                progressBase: 0.9,
                progressWeight: 0.1,
                sourceWork: sourceWork
            )
            guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                return staleSourceOutcome(for: source)
            }

            if logTimings, playlistResult != nil {
                EnsembleLogger.debug(
                    "⏱️ SyncCoordinator: playlist phase took \(String(format: "%.2f", CFAbsoluteTimeGetCurrent() - playlistPhaseStart))s"
                )
            }

            await processArtworkInvalidations()
            guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                return staleSourceOutcome(for: source)
            }

            if cacheArtworkAfterSync {
                async let albums: Void = cacheAlbumArtwork(sourceId: source, provider: provider)
                async let artists: Void = cacheArtistArtwork(sourceId: source, provider: provider)
                async let playlists: Void = cachePlaylistArtwork(sourceId: source, provider: provider)
                _ = await (albums, artists, playlists)
                guard isSourcePersistenceWorkCurrent(sourceWork, for: source) else {
                    return staleSourceOutcome(for: source)
                }
            }

            if let playlistResult {
                if let playlistsCommitted { await playlistsCommitted(playlistResult) }
                else { notifyPlaylistRefreshCompleted(serverSourceKey: MediaSourceIdentity.serverSourceKey(for: source)) }
            }

            if logTimings {
                EnsembleLogger.debug(
                    "⏱️ SyncCoordinator: incremental sync total \(String(format: "%.2f", CFAbsoluteTimeGetCurrent() - overallStart))s for \(source.compositeKey)"
                )
            }

            return await completeSourceSync(
                source: source,
                sourceWork: sourceWork,
                currentConnectionState: currentConnectionState,
                libraryResult: libraryResult,
                playlistResult: playlistResult
            )
        } catch {
            return failSourceSync(
                error,
                source: source,
                sourceWork: sourceWork,
                previousStatus: previousStatus,
                currentConnectionState: currentConnectionState,
                libraryResult: libraryResult
            )
        }
    }

    /// Syncs one source's library: a writer plan, the connector's fetch, then the writer's apply.
    /// A nil `since` syncs the whole library.
    private func syncLibrary(
        _ provider: MusicSourceConnector,
        source: MusicSourceIdentifier,
        since: Date?,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws -> LibrarySyncResult {
        progressHandler(0.1)
        let plan = try await libraryWriter.libraryPlan(for: source, since: since)
        progressHandler(0.3)
        let batch = try await provider.fetchLibrary(plan: plan)
        progressHandler(0.8)
        await listeningPlayCountImporter?.recordChanges(in: batch, source: source, provider: provider)
        let result = try await libraryWriter.apply(batch, to: source)
        progressHandler(1.0)
        return result
    }

    private func syncPlaylistsIfNeeded(
        provider: MusicSourceConnector,
        source: MusicSourceIdentifier,
        enabled: Bool,
        progressBase: Double,
        progressWeight: Double,
        sourceWork: (revision: SourceProviderRevision, lease: SourcePersistenceLease)
    ) async throws -> PlaylistSyncResult? {
        guard enabled else { return nil }
        return try await playlistRefreshController.sync(
            provider: provider,
            writer: libraryWriter,
            progressHandler: { [self] progress in
                Task { @MainActor in
                    guard isSourcePersistenceWorkCurrent(sourceKey: source.compositeKey, revision: sourceWork.revision, lease: sourceWork.lease) else { return }
                    throttledProgressUpdate(for: source, mappedProgress: progressBase + (progress * progressWeight))
                }
            }
        )
    }

    private func beginSourcePersistenceWork(
        for registration: ConfiguredSourceProvider
    ) -> (revision: SourceProviderRevision, lease: SourcePersistenceLease)? {
        guard let lease = beginSourcePersistenceWork(
            sourceKey: registration.provider.sourceIdentifier.compositeKey,
            revision: registration.revision
        ) else { return nil }
        return (registration.revision, lease)
    }

    private func isSourcePersistenceWorkCurrent(
        _ work: (revision: SourceProviderRevision, lease: SourcePersistenceLease),
        for source: MusicSourceIdentifier
    ) -> Bool {
        isSourcePersistenceWorkCurrent(sourceKey: source.compositeKey, revision: work.revision, lease: work.lease)
    }

    private func staleSourceOutcome(
        for source: MusicSourceIdentifier,
        publishFailure: Bool = false
    ) -> MusicSourceSyncOutcome {
        let message = "The music source changed while syncing. Please try again."
        EnsembleLogger.debug("⏹️ Ignoring stale sync work for \(source.compositeKey)")
        if publishFailure {
            publishSourceSyncPreflightFailure(source: source, message: message)
        }
        return .failure(message: message)
    }

}
