import AsyncAlgorithms
import Combine
import EnsembleCloud
import EnsembleDomain
import EnsemblePersistence
import EnsembleSupport
import Foundation
import Observation

struct PlaylistDetailTrackDerivation: Equatable {
    let filteredTracks: [Track]
    let totalDuration: String

    @MainActor
    static func make(tracks: [Track], filterOptions: FilterOptions) -> PlaylistDetailTrackDerivation {
        let filteredTracks = filter(tracks, with: filterOptions)
        return PlaylistDetailTrackDerivation(
            filteredTracks: filteredTracks,
            totalDuration: MediaFormatters.trackCollectionDuration(filteredTracks)
        )
    }

    static func genres(in tracks: [Track]) -> [String] {
        LibraryViewModel.extractUniqueGenres(from: tracks.flatMap(\.genres))
    }

    static func filter(_ tracks: [Track], with options: FilterOptions) -> [Track] {
        MediaFilterEngine.filterTracks(tracks, with: options, configuration: .playlistDetail)
    }

    /// The filtered tracks keep playlist order. Match each to its own membership, including repeated songs.
    static func rowIDs(for filteredTracks: [Track], in items: [PlaylistItem]) -> [String]? {
        let allIDs = rowIDs(of: items)
        var rows = filteredTracks.makeIterator()
        var next = rows.next()
        let ids = zip(items, allIDs).compactMap { item, id -> String? in
            guard item.track == next else { return nil }
            next = rows.next()
            return id
        }
        return next == nil ? ids : nil
    }

    static func removalIndex(for track: Track, rowID: String?, in items: [PlaylistItem]) -> Int? {
        let copies = items.indices.filter { items[$0].track.sourceScopedID == track.sourceScopedID }
        guard let rowID else { return copies.count == 1 ? copies[0] : nil }
        let ids = rowIDs(of: items)
        return copies.first { ids[$0] == rowID }
    }

    /// One ID per entry: its playlist entry ID where the source gives one. Otherwise the song, which copy it is and
    /// how many copies there are, so a row captured before a copy came or went matches nothing afterwards.
    private static func rowIDs(of items: [PlaylistItem]) -> [String] {
        let unkeyedTotals = Dictionary(
            items.lazy.filter { $0.playlistItemID == nil }.map { ($0.track.sourceScopedID, 1) }, uniquingKeysWith: +
        )
        var unkeyedCopies: [String: Int] = [:]
        return items.map { item in
            let source = item.track.sourceScopedID
            if let membership = item.playlistItemID { return "item:\(source)|\(membership)" }
            let copy = unkeyedCopies[source, default: 0]
            unkeyedCopies[source] = copy + 1
            return "track:\(source)#\(copy)/\(unkeyedTotals[source] ?? 1)"
        }
    }

    func publishChanges(
        filteredTracks currentFilteredTracks: inout [Track],
        totalDuration currentTotalDuration: inout String
    ) {
        if currentFilteredTracks != filteredTracks {
            currentFilteredTracks = filteredTracks
        }
        if currentTotalDuration != totalDuration {
            currentTotalDuration = totalDuration
        }
    }
}

private struct PlaylistPresentationSnapshot: Equatable {
    let searchText: String
    let displayPlaylists: [DisplayPlaylist]
    let sortedDisplayPlaylists: [DisplayPlaylist]
    let nameCollisionTitles: Set<String>
}

@MainActor
@Observable
public final class PlaylistViewModel {
    private static let optimisticCreatePrefix = "creating:"
    private static var lastGoodPlaylistsSnapshot: [Playlist] = []

    static func resetLastGoodSnapshotForTesting() {
        lastGoodPlaylistsSnapshot = []
    }

    public private(set) var playlists: [Playlist] = []
    public private(set) var isLoading = false
    public private(set) var error: String?
    public private(set) var isShowingStaleSnapshot = false
    public var playlistSortOption: PlaylistSortOption = .title {
        didSet {
            filterOptions.sortBy = playlistSortOption.rawValue
            schedulePlaylistPresentation()
        }
    }
    public var filterOptions: FilterOptions {
        didSet {
            FilterPersistence.save(filterOptions, for: "Playlists")
            schedulePlaylistPresentation()
        }
    }

    // MARK: - Merge Support

    public private(set) var isMergeEnabled: Bool
    private var mergingPreferences: EnsembleMergingPreferences {
        didSet { schedulePlaylistPresentation() }
    }
    /// Merge-aware playlist list for the UI — groups same-named playlists when merge is on
    public private(set) var displayPlaylists: [DisplayPlaylist] = []
    /// Whether the displayed list has caught up to the typed filter and the latest Shared Playlist read.
    public var hasCurrentSearchProjection: Bool {
        presentedSearchText == filterOptions.searchText &&
            cloudPlaylistService?.isRefreshing != true &&
            cloudPlaylistService?.revision == cloudPresentationRevision &&
            cloudPlaylistService?.generation == cloudGeneration
    }
    /// Merge-aware sorted list for the macOS sidebar
    public private(set) var sortedDisplayPlaylists: [DisplayPlaylist] = []
    /// Titles that appear on 2+ servers (used for showing server name chips when merge is off)
    public private(set) var nameCollisionTitles: Set<String> = []

    private let playlistRepository: PlaylistRepositoryProtocol
    private let syncCoordinator: SyncCoordinator
    private let mutationCoordinator: MutationCoordinator
    private let toastCenter: ToastCenter
    private let accountManager: AccountManager?
    private let visibilityStore: LibraryVisibilityStore
    private let hiddenMediaStore: HiddenMediaStore
    private let settingsManager: SettingsManager
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    private let observesExternalChanges: Bool
    private var allPlaylists: [Playlist] = []
    /// Shared Playlist rows. They stay apart from source playlists, `allPlaylists`, the last-good
    /// snapshot and optimistic state, and join only the input of the presentation snapshot.
    private var cloudPlaylists: [Playlist] = []
    private let cloudPlaylistService: CloudPlaylistService?
    /// The account generation the Shared Playlist rows were read under; edits pass it back.
    private(set) var cloudGeneration: Int?
    private var cloudPresentationRevision: Int?
    private var presentedSearchText: String
    private var playlistPresentationGeneration: UInt64 = 0
    private var playlistPresentationTask: Task<Void, Never>?
    private var coalescedReloadTask: Task<Void, Never>?
    private var hasLoadedPlaylists = false
    private var optimisticCreatingPlaylists: [Playlist] = []
    private var optimisticRenamedPlaylistTitlesByIdentity: [String: String] = [:]
    private var optimisticDeletedPlaylistIdentities: Set<String> = []
    private var lastObservedSourceConfiguration: SourceConfigurationSnapshot?
    /// A settled empty credential read is not proof that cached browse data was deleted.
    /// Once this ViewModel observes an explicit source removal, however, it must not
    /// re-publish that source's cache while cleanup converges.
    private var preservesAuthoritativeEmptySourceSnapshot = true
    internal private(set) var sourceCleanupReloadCountForTesting = 0
    /// Suppresses observer-triggered reloads during pull-to-refresh so intermediate
    /// CoreData states (partial data while sync rebuilds records) don't clobber the list.
    /// Published so the view can freeze its cached list during refresh.
    public private(set) var isRefreshingFromServer = false

    @ObservationIgnored private let libraryChanges: LibraryChanges?

    public init(
        playlistRepository: PlaylistRepositoryProtocol,
        syncCoordinator: SyncCoordinator,
        mutationCoordinator: MutationCoordinator,
        toastCenter: ToastCenter,
        accountManager: AccountManager? = nil,
        visibilityStore: LibraryVisibilityStore? = nil,
        hiddenMediaStore: HiddenMediaStore? = nil,
        settingsManager: SettingsManager? = nil,
        observesExternalChanges: Bool = true,
        libraryChanges: LibraryChanges? = nil,
        cloudPlaylistService: CloudPlaylistService? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.cloudPlaylistService = cloudPlaylistService
        let settingsManager = settingsManager ?? SettingsManager()
        self.settingsManager = settingsManager
        self.playlistRepository = playlistRepository
        self.syncCoordinator = syncCoordinator
        self.mutationCoordinator = mutationCoordinator
        self.toastCenter = toastCenter
        self.accountManager = accountManager
        self.visibilityStore = visibilityStore ?? .shared
        self.hiddenMediaStore = hiddenMediaStore ?? .shared
        self.lastObservedSourceConfiguration = accountManager?.sourceConfigurationSnapshot
        self.observesExternalChanges = observesExternalChanges
        let mergingPreferences = settingsManager.mergingPreferences
        self.mergingPreferences = mergingPreferences
        self.isMergeEnabled = mergingPreferences.isEnabled && mergingPreferences.mergePlaylists
        let savedFilters = FilterPersistence.load(for: "Playlists")
        self.filterOptions = savedFilters
        self.presentedSearchText = savedFilters.searchText

        // Load sort option from filters
        if let savedSort = PlaylistSortOption(rawValue: savedFilters.sortBy) {
            self.playlistSortOption = savedSort
        }

        seedFromLastGoodSnapshotIfAvailable()
        updateCloudPlaylists()
    }

    /// Starts visibility, merge-preference, and external-change observation.
    /// Safe to call on every appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        setupVisibilityObservation()
        setupPlaylistMergePreferenceObservation()
        updateCloudPlaylists()
        observeCloudPlaylists()

        if observesExternalChanges {
            observeExternalChanges()
        }

        subscriptions += ViewModelChangeObserver.observeLibraryDataCleared(from: libraryChanges, for: self) { model in
            model.handleLibraryDataCleared()
        }
        subscriptions.append(ViewModelChangeObserver.observeSourceCleanupCompleted(from: syncCoordinator, for: self) { model in
            model.sourceCleanupReloadCountForTesting += 1
            await model.reloadPlaylists(showLoading: false)
        })
    }

    private func observeExternalChanges() {
        // Auto-reload when sync completes (skip during pull-to-refresh — it does its own reload)
        subscriptions.append(syncCoordinator.snapshots().map(\.isSyncing).removeDuplicates().observe(self) { model, syncing in
            if !syncing, !model.isRefreshingFromServer {
                model.scheduleCoalescedPlaylistReload(reason: "sync-complete")
            }
        })

        subscriptions.append(hiddenMediaStore.snapshots().dropFirst().observe(self) { model, _ in
            model.applyVisibilityToPublishedPlaylists()
        })

        // Auto-reload when playlists are refreshed after a mutation (e.g. track counts changed)
        subscriptions.append(ViewModelChangeObserver.observePlaylistRefresh(
            from: syncCoordinator,
            for: self,
            matchingSourceKeys: { _ in [] }
        ) { model, serverKey in
            guard !model.isRefreshingFromServer else { return }
            EnsembleLogger.debug("📋 PlaylistViewModel: playlists refreshed from \(serverKey)")
            model.scheduleCoalescedPlaylistReload(reason: "playlistsDidRefresh")
        })

        if let accountManager {
            subscriptions.append(accountManager.sourceConfigurations().dropFirst().observe(self) { model, configuration in
                model.handleSourceConfigurationChange(configuration)
            })
        }
    }
    
    private func setupVisibilityObservation() {
        subscriptions.append(visibilityStore.snapshots().dropFirst().observe(self) { model, _ in
            model.applyVisibilityToPublishedPlaylists()
        })
    }

    /// No `dropFirst`: the stream's first value is the current preference, which may
    /// differ from the value read in `init` if it changed before `start()`.
    private func setupPlaylistMergePreferenceObservation() {
        subscriptions.append(settingsManager.snapshots().map(\.mergingPreferences).removeDuplicates().observe(self) { model, preferences in
            if model.mergingPreferences != preferences { model.mergingPreferences = preferences }
            let isEnabled = preferences.isEnabled && preferences.mergePlaylists
            if model.isMergeEnabled != isEnabled { model.isMergeEnabled = isEnabled }
        })
    }

    public func loadPlaylistsIfNeeded() async {
        guard !hasLoadedPlaylists else { return }
        hasLoadedPlaylists = true
        await reloadPlaylists(showLoading: playlists.isEmpty)
    }

    public func loadPlaylists() async {
        hasLoadedPlaylists = true
        await reloadPlaylists(showLoading: playlists.isEmpty)
    }

    /// Sync playlists from server, then reload from cache. Shared Playlists refresh alongside.
    public func refreshFromServer() async {
        cloudPlaylistService?.scheduleRefresh(.pullToRefresh)
        // Check if offline
        if syncCoordinator.isOffline {
            EnsembleLogger.debug("📴 Offline - loading playlists from cache only")
            await loadPlaylists()
            return
        }

        // Check if sync is already in progress
        if syncCoordinator.isSyncing {
            EnsembleLogger.debug("⏳ Sync already in progress - loading playlists from cache")
            toastCenter.show(
                ToastPayload(
                    style: .info,
                    iconSystemName: "arrow.triangle.2.circlepath",
                    title: "Sync in progress",
                    message: "A background sync is already running.",
                    dedupeKey: "sync-already-in-progress"
                )
            )
            await loadPlaylists()
            return
        }

        error = nil

        // Suppress observer-triggered reloads during sync to prevent intermediate
        // CoreData states (partial data while records are rebuilt) from clobbering the list.
        // refreshFromServer does its own loadPlaylists() after sync completes.
        isRefreshingFromServer = true

        // Run sync in a detached task to avoid SwiftUI's .refreshable cancellation
        EnsembleLogger.debug("🔄 Starting playlist sync (detached)...")
        await Task.detached { [syncCoordinator] in
            await syncCoordinator.syncPlaylistsOnly()
        }.value
        EnsembleLogger.debug("✅ Playlist sync complete")

        // Reload from updated cache (now that sync is fully committed).
        // Keep the flag set until AFTER loadPlaylists finishes — clearing it before
        // would let queued debounced observers fire in the window between flag-clear
        // and loadPlaylists, potentially publishing partial CoreData state.
        await loadPlaylists()
        isRefreshingFromServer = false
    }

    public func deletePlaylist(_ playlist: Playlist) async -> Bool {
        do {
            _ = try await mutationCoordinator.deletePlaylist(playlist)
            applyOptimisticDelete(for: playlist)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    public func applyOptimisticDelete(for playlist: Playlist) {
        let identity = playlist.sourceScopedID
        optimisticDeletedPlaylistIdentities.insert(identity)
        optimisticCreatingPlaylists.removeAll { $0.sourceScopedID == identity }
        optimisticRenamedPlaylistTitlesByIdentity.removeValue(forKey: identity)
        publishPlaylistsIfChanged(
            applyOptimisticRenames(to: filterOptimisticallyDeletedPlaylists(allPlaylists))
        )
        updateLastGoodSnapshotIfNeeded(allPlaylists)
    }

    public func clearOptimisticDelete(forPlaylistIdentity playlistIdentity: String) {
        optimisticDeletedPlaylistIdentities.remove(playlistIdentity)
    }

    public func createPlaylist(title: String, serverSourceKey: String) async -> Bool {
        do {
            try await createPlaylistOptimistically(title: title, serverSourceKey: serverSourceKey)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    public func createPlaylists(title: String, serverSourceKeys: [String]) async -> PlaylistBatchMutationResult {
        let result = await mutationCoordinator.createPlaylists(
            title: title,
            tracks: [],
            serverSourceKeys: serverSourceKeys,
            createPlaylist: { [self] sourceKey in
                try await createPlaylistOptimistically(title: title, serverSourceKey: sourceKey)
            }
        )
        toastCenter.show(result.resultToast)
        return result
    }

    private func createPlaylistOptimistically(title: String, serverSourceKey: String) async throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PlaylistMutationError.emptyTitle
        }

        addOptimisticCreatingPlaylist(title: trimmed, serverSourceKey: serverSourceKey)

        do {
            _ = try await mutationCoordinator.createPlaylist(
                title: trimmed,
                tracks: [],
                serverSourceKey: serverSourceKey
            )
            Task { [weak self] in
                await self?.awaitCreatedPlaylistMaterialization(
                    title: trimmed,
                    serverSourceKey: serverSourceKey
                )
            }
        } catch {
            removeOptimisticCreatingPlaylist(title: trimmed, serverSourceKey: serverSourceKey)
            await reloadPlaylists(showLoading: false)
            self.error = error.localizedDescription
            throw error
        }
    }

    public func isPlaylistPendingCreation(_ playlist: Playlist) -> Bool {
        Self.isOptimisticCreatingPlaylistID(playlist.id)
    }
    
    // MARK: - Sort & Filter (static, used by Combine pipeline)

    nonisolated public static func sortDisplayPlaylists(
        _ playlists: [DisplayPlaylist],
        by option: PlaylistSortOption,
        ascending asc: Bool
    ) -> [DisplayPlaylist] {
        switch option {
        case .title:
            return playlists.sortedByCachedStringKey({ $0.title.sortingKey }, ascending: asc)
        case .trackCount:
            return playlists.sortedByComparableKey(\.trackCount, ascending: asc)
        case .duration:
            return playlists.sortedByComparableKey(\.duration, ascending: asc)
        case .dateAdded:
            return playlists.sortedByOptionalComparableKey(\.dateAdded, stableID: \.id, ascending: asc)
        case .dateModified:
            return playlists.sortedByOptionalComparableKey(\.dateModified, stableID: \.id, ascending: asc)
        case .lastPlayed:
            return playlists.sortedByOptionalComparableKey(\.lastPlayed, stableID: \.id, ascending: asc)
        }
    }

    nonisolated private static func filterPlaylists(_ playlists: [Playlist], searchText: String) -> [Playlist] {
        guard !searchText.isEmpty else { return playlists }
        let searchLower = searchText.lowercased()
        return playlists.filter { $0.title.lowercased().contains(searchLower) }
    }

    /// Background queue for sort/filter computation so the main thread stays responsive

    /// Rebuilds the merge-aware presentation off the main actor, coalescing
    /// changes within 50 ms and dropping results a newer change superseded.
    private func schedulePlaylistPresentation() {
        playlistPresentationGeneration &+= 1
        let generation = playlistPresentationGeneration
        let playlists = playlists + cloudPlaylists
        let preferences = mergingPreferences
        let sortOption = playlistSortOption
        let filterOptions = filterOptions
        playlistPresentationTask?.cancel()
        playlistPresentationTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            let snapshot = await Task.detached(priority: .userInitiated) {
                PlaylistViewModel.makePlaylistPresentationSnapshot(
                    playlists: playlists,
                    preferences: preferences,
                    sortOption: sortOption,
                    filterOptions: filterOptions
                )
            }.value
            guard let self, self.playlistPresentationGeneration == generation else { return }
            self.publishPlaylistPresentationSnapshot(snapshot)
        }
    }

    nonisolated private static func makePlaylistPresentationSnapshot(
        playlists: [Playlist],
        preferences: EnsembleMergingPreferences,
        sortOption: PlaylistSortOption,
        filterOptions: FilterOptions
    ) -> PlaylistPresentationSnapshot {
        let playlists = filterOptions.showsSharedPlaylistsOnly ? playlists.filter { $0.cloudPlaylistID != nil } : playlists
        let merge = preferences.isEnabled && preferences.mergePlaylists
        let groupedPlaylists = DisplayPlaylist.group(playlists, merge: merge, preferences: preferences)
        let ascending = filterOptions.sortDirection == .ascending
        let sortedDisplayPlaylists = sortDisplayPlaylists(groupedPlaylists, by: sortOption, ascending: ascending)
        let displayPlaylists: [DisplayPlaylist]
        if filterOptions.searchText.isEmpty {
            displayPlaylists = sortedDisplayPlaylists
        } else {
            let matchingSourceIDs = Set(
                filterPlaylists(playlists, searchText: filterOptions.searchText).map(\.sourceScopedID)
            )
            let matchingGroups = groupedPlaylists.compactMap { group -> DisplayPlaylist? in
                let members = group.playlists.filter { matchingSourceIDs.contains($0.sourceScopedID) }
                guard !members.isEmpty else { return nil }
                if members.count == 1 { return .single(members[0]) }
                return .merged(
                    title: members[0].title,
                    isSmart: members.contains(where: \.isSmart),
                    playlists: members
                )
            }
            displayPlaylists = sortDisplayPlaylists(matchingGroups, by: sortOption, ascending: ascending)
        }
        return PlaylistPresentationSnapshot(
            searchText: filterOptions.searchText,
            displayPlaylists: displayPlaylists,
            sortedDisplayPlaylists: sortedDisplayPlaylists,
            nameCollisionTitles: DisplayPlaylist.detectNameCollisions(playlists)
        )
    }

    private func publishPlaylistPresentationSnapshot(_ snapshot: PlaylistPresentationSnapshot) {
        if presentedSearchText != snapshot.searchText { presentedSearchText = snapshot.searchText }
        if displayPlaylists != snapshot.displayPlaylists { displayPlaylists = snapshot.displayPlaylists }
        if sortedDisplayPlaylists != snapshot.sortedDisplayPlaylists {
            sortedDisplayPlaylists = snapshot.sortedDisplayPlaylists
        }
        if nameCollisionTitles != snapshot.nameCollisionTitles {
            nameCollisionTitles = snapshot.nameCollisionTitles
        }
    }

    /// Whether a playlist title has name collisions across servers (for showing server chips)
    public func hasNameCollision(_ title: String) -> Bool {
        nameCollisionTitles.contains(title)
    }

    /// Checks if a DisplayPlaylist contains any pending-creation playlists
    public func isDisplayPlaylistPendingCreation(_ dp: DisplayPlaylist) -> Bool {
        dp.playlists.contains { Self.isOptimisticCreatingPlaylistID($0.id) }
    }

    private func reloadPlaylists(showLoading: Bool) async {
        if showLoading && playlists.isEmpty {
            isLoading = true
        }
        error = nil

        do {
            let serverPlaylists = try await fetchCachedPlaylists()
            optimisticCreatingPlaylists.removeAll { optimistic in
                serverPlaylists.contains(where: { matchesPlaylistIdentity($0, optimistic) })
            }
            let renamedApplied = applyOptimisticRenames(to: serverPlaylists)
            let merged = filterPlaylistsForSourceConfiguration(
                filterOptimisticallyDeletedPlaylists(
                    mergeWithOptimisticCreatingPlaylists(renamedApplied)
                )
            )

            // Never replace populated playlists with empty or degraded results.
            // CoreData can return empty mid-sync while records are being rebuilt,
            // or return partial records with empty titles before the full sync commits.
            let emptyTitleCount = merged.lazy.filter { $0.title.isEmpty }.count
            let hasDegradedData = emptyTitleCount > 0
            if merged.isEmpty && shouldTreatEmptyPlaylistCacheAsAuthoritative {
                clearLocalPlaylistCache(resetLastGoodSnapshot: true)
            } else if (merged.isEmpty || hasDegradedData) && !allPlaylists.isEmpty {
                EnsembleLogger.debug("📋 PlaylistViewModel: skipping degraded reload (\(merged.count) playlists, \(emptyTitleCount) empty titles, preserving \(self.allPlaylists.count) existing)")
            } else {
                publishPlaylistsIfChanged(merged)
                updateLastGoodSnapshotIfNeeded(merged)
            }
        } catch {
            self.error = error.localizedDescription
        }

        if showLoading && isLoading {
            isLoading = false
        }
    }

    private func seedFromLastGoodSnapshotIfAvailable() {
        let snapshot = Self.lastGoodPlaylistsSnapshot
        guard !snapshot.isEmpty else { return }
        let configuredSnapshot = filterPlaylistsForSourceConfiguration(snapshot)
        if configuredSnapshot != snapshot {
            Self.lastGoodPlaylistsSnapshot = configuredSnapshot
        }
        guard !configuredSnapshot.isEmpty else { return }
        allPlaylists = configuredSnapshot
        applyVisibilityToPublishedPlaylists()
        isShowingStaleSnapshot = true
    }

    private func updateLastGoodSnapshotIfNeeded(_ playlists: [Playlist]) {
        guard !playlists.isEmpty, !playlists.contains(where: { $0.title.isEmpty }) else { return }
        if Self.lastGoodPlaylistsSnapshot != playlists {
            Self.lastGoodPlaylistsSnapshot = playlists
        }
        isShowingStaleSnapshot = false
    }

    private var shouldTreatEmptyPlaylistCacheAsAuthoritative: Bool {
        guard let accountManager else {
            return isShowingStaleSnapshot
        }

        let configuration = accountManager.sourceConfigurationSnapshot
        return configuration.isAuthoritative &&
            ((configuration.enabledSources.isEmpty && configuration.hasAnySources) ||
             !preservesAuthoritativeEmptySourceSnapshot)
    }

    private func clearLocalPlaylistCache(resetLastGoodSnapshot: Bool) {
        playlistPresentationGeneration &+= 1
        if resetLastGoodSnapshot {
            Self.lastGoodPlaylistsSnapshot = []
        }
        allPlaylists = []
        optimisticCreatingPlaylists = []
        optimisticRenamedPlaylistTitlesByIdentity = [:]
        optimisticDeletedPlaylistIdentities = []
        publishPlaylistsIfChanged([])
        publishPresentation()
        isShowingStaleSnapshot = false
    }

    private func publishPlaylistsIfChanged(_ nextPlaylists: [Playlist]) {
        if allPlaylists != nextPlaylists {
            allPlaylists = nextPlaylists
        }
        applyVisibilityToPublishedPlaylists()
    }

    private func applyVisibilityToPublishedPlaylists() {
        let configuredPlaylists = filterPlaylistsForSourceConfiguration(allPlaylists)
        let snapshot = LibraryVisibilitySnapshot.capture(
            accountManager: accountManager,
            visibilityStore: visibilityStore,
            hiddenMediaStore: hiddenMediaStore
        )
        let hiddenSourceCompositeKeys = snapshot.effectiveHiddenSourceKeys(
            candidateKeys: Set(configuredPlaylists.compactMap(\.sourceCompositeKey))
        )
        let visiblePlaylists = configuredPlaylists.filter { playlist in
            guard !snapshot.hiddenMedia.isHidden(playlist) else { return false }
            guard let sourceKey = playlist.sourceCompositeKey else { return false }
            return !LibraryVisibilityFiltering.isHiddenSourceKey(
                sourceKey,
                hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
                sourceConfiguration: accountManager?.sourceConfigurationSnapshot
            )
        }
        guard playlists != visiblePlaylists else { return }
        playlists = visiblePlaylists
        publishPresentation()
    }

    /// Publishes the presentation of source playlists and Shared Playlists now, superseding any pending one.
    private func publishPresentation() {
        playlistPresentationGeneration &+= 1
        publishPlaylistPresentationSnapshot(
            Self.makePlaylistPresentationSnapshot(
                playlists: playlists + cloudPlaylists,
                preferences: mergingPreferences,
                sortOption: playlistSortOption,
                filterOptions: filterOptions
            )
        )
    }

    // MARK: - Shared Playlists

    /// Follows the service's list. An account change empties it at once, which removes the rows.
    private func observeCloudPlaylists() {
        guard let cloudPlaylistService else { return }
        withObservationTracking {
            _ = cloudPlaylistService.revision
            _ = cloudPlaylistService.playlistRows
            _ = cloudPlaylistService.generation
            _ = hiddenMediaStore.snapshot
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateCloudPlaylists()
                self?.observeCloudPlaylists()
            }
        }
    }

    private func updateCloudPlaylists() {
        let next = (cloudPlaylistService?.playlistRows ?? [])
            .filter { !hiddenMediaStore.snapshot.isHidden($0) }
        cloudGeneration = cloudPlaylistService?.generation
        cloudPresentationRevision = cloudPlaylistService?.revision
        guard next != cloudPlaylists else { return }
        cloudPlaylists = next
        publishPresentation()
    }

    private func filterOptimisticallyDeletedPlaylists(_ playlists: [Playlist]) -> [Playlist] {
        guard !optimisticDeletedPlaylistIdentities.isEmpty else { return playlists }
        return playlists.filter { !optimisticDeletedPlaylistIdentities.contains($0.sourceScopedID) }
    }

    private func scheduleCoalescedPlaylistReload(reason: String) {
        coalescedReloadTask?.cancel()
        coalescedReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, !Task.isCancelled, !self.isRefreshingFromServer else { return }
            EnsembleLogger.debug("📋 PlaylistViewModel: coalesced reload reason=\(reason)")
            await self.loadPlaylists()
            self.coalescedReloadTask = nil
        }
    }

    private func handleSourceConfigurationChange(_ configuration: SourceConfigurationSnapshot) {
        let previous = lastObservedSourceConfiguration
        lastObservedSourceConfiguration = configuration

        let removedEnabledSources = previous?.enabledSourceKeys
            .subtracting(configuration.enabledSourceKeys) ?? []
        if configuration.hasAnySources {
            preservesAuthoritativeEmptySourceSnapshot = true
        } else if !removedEnabledSources.isEmpty || previous?.hasAnySources == true {
            preservesAuthoritativeEmptySourceSnapshot = false
        }

        optimisticCreatingPlaylists = filterPlaylistsForSourceConfiguration(
            optimisticCreatingPlaylists,
            configuration: configuration
        )
        let configured = filterPlaylistsForSourceConfiguration(
            allPlaylists,
            configuration: configuration
        )
        if configured != allPlaylists {
            publishPlaylistsIfChanged(configured)
            if !configured.contains(where: { $0.title.isEmpty }) {
                Self.lastGoodPlaylistsSnapshot = configured
            }
            if configured.isEmpty {
                isShowingStaleSnapshot = false
            }
        } else {
            applyVisibilityToPublishedPlaylists()
        }

        scheduleCoalescedPlaylistReload(reason: "source-configuration")
    }

    private func handleLibraryDataCleared() {
        coalescedReloadTask?.cancel()
        coalescedReloadTask = nil
        error = nil
        isLoading = false
        isRefreshingFromServer = false
        clearLocalPlaylistCache(resetLastGoodSnapshot: true)
    }

    private func awaitCreatedPlaylistMaterialization(title: String, serverSourceKey: String) async {
        for _ in 0..<20 {
            await reloadPlaylists(showLoading: false)
            let hasPending = optimisticCreatingPlaylists.contains(where: {
                normalizedTitle($0.title) == normalizedTitle(title) &&
                $0.sourceCompositeKey == serverSourceKey
            })
            if !hasPending {
                return
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private func addOptimisticCreatingPlaylist(title: String, serverSourceKey: String) {
        let placeholder = Playlist(
            id: "\(Self.optimisticCreatePrefix)\(UUID().uuidString)",
            key: "/playlists/pending",
            title: title,
            isSmart: false,
            trackCount: 0,
            duration: 0,
            dateAdded: Date(),
            dateModified: Date(),
            sourceCompositeKey: serverSourceKey
        )
        optimisticCreatingPlaylists.removeAll(where: { matchesPlaylistIdentity($0, placeholder) })
        optimisticCreatingPlaylists.append(placeholder)
        publishPlaylistsIfChanged(
            mergeWithOptimisticCreatingPlaylists(
                allPlaylists.filter { !Self.isOptimisticCreatingPlaylistID($0.id) }
            )
        )
    }

    private func removeOptimisticCreatingPlaylist(title: String, serverSourceKey: String) {
        let matchesPlaceholder: (Playlist) -> Bool = {
            Self.isOptimisticCreatingPlaylistID($0.id)
                && self.normalizedTitle($0.title) == self.normalizedTitle(title)
                && $0.sourceCompositeKey == serverSourceKey
        }
        optimisticCreatingPlaylists.removeAll(where: matchesPlaceholder)
        publishPlaylistsIfChanged(allPlaylists.filter { !matchesPlaceholder($0) })
    }

    private func mergeWithOptimisticCreatingPlaylists(_ serverPlaylists: [Playlist]) -> [Playlist] {
        let unresolvedOptimistic = optimisticCreatingPlaylists.filter { optimistic in
            !serverPlaylists.contains(where: { matchesPlaylistIdentity($0, optimistic) })
        }
        return serverPlaylists + unresolvedOptimistic
    }

    private func applyOptimisticRenames(to playlists: [Playlist]) -> [Playlist] {
        playlists.map { playlist in
            guard let optimisticTitle = optimisticRenamedPlaylistTitlesByIdentity[playlist.sourceScopedID] else {
                return playlist
            }
            return playlist.withTitle(optimisticTitle)
        }
    }

    public func applyOptimisticRename(for playlist: Playlist, newTitle: String) {
        applyOptimisticRename(forPlaylistIdentity: playlist.sourceScopedID, newTitle: newTitle)
    }

    public func applyOptimisticRename(forPlaylistIdentity playlistIdentity: String, newTitle: String) {
        optimisticRenamedPlaylistTitlesByIdentity[playlistIdentity] = newTitle
        publishPlaylistsIfChanged(applyOptimisticRenames(to: allPlaylists))
    }

    public func clearOptimisticRename(forPlaylistIdentity playlistIdentity: String) {
        optimisticRenamedPlaylistTitlesByIdentity.removeValue(forKey: playlistIdentity)
    }

    public func awaitRenamedPlaylistMaterialization(
        forPlaylistIdentity playlistIdentity: String,
        expectedTitle: String
    ) async {
        let normalizedExpectedTitle = normalizedTitle(expectedTitle)

        for _ in 0..<20 {
            do {
                let serverPlaylists = try await fetchCachedPlaylists()
                let hasMaterializedTitle = serverPlaylists.contains {
                    $0.sourceScopedID == playlistIdentity &&
                        normalizedTitle($0.title) == normalizedExpectedTitle
                }

                if hasMaterializedTitle {
                    clearOptimisticRename(forPlaylistIdentity: playlistIdentity)
                    publishPlaylistsIfChanged(
                        mergeWithOptimisticCreatingPlaylists(applyOptimisticRenames(to: serverPlaylists))
                    )
                    return
                }

                publishPlaylistsIfChanged(
                    mergeWithOptimisticCreatingPlaylists(applyOptimisticRenames(to: serverPlaylists))
                )
            } catch {
                self.error = error.localizedDescription
                return
            }

            try? await Task.sleep(nanoseconds: 300_000_000)
        }

        clearOptimisticRename(forPlaylistIdentity: playlistIdentity)
        await reloadPlaylists(showLoading: false)
    }

    private static func isOptimisticCreatingPlaylistID(_ id: String) -> Bool {
        id.hasPrefix(optimisticCreatePrefix)
    }

    private func matchesPlaylistIdentity(_ lhs: Playlist, _ rhs: Playlist) -> Bool {
        normalizedTitle(lhs.title) == normalizedTitle(rhs.title) &&
        lhs.sourceCompositeKey == rhs.sourceCompositeKey
    }

    private func normalizedTitle(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func fetchCachedPlaylists() async throws -> [Playlist] {
        var sourceKeys: Set<String>?
        if let configuration = accountManager?.sourceConfigurationSnapshot,
            configuration.isAuthoritative,
            configuration.hasAnySources || !preservesAuthoritativeEmptySourceSnapshot
        {
            let keys = configuration.enabledSourceKeys.union(
                configuration.enabledSources.map { MediaSourceIdentity.serverSourceKey(for: $0) }
            )
            guard !keys.isEmpty else { return [] }
            sourceKeys = keys
        }
        let cachedPlaylists: [Playlist]
        if let repository = playlistRepository as? PlaylistRepository {
            cachedPlaylists = try await repository.mapPlaylists(sourceCompositeKeys: sourceKeys) { Playlist(from: $0) }
        } else if let sourceKeys {
            cachedPlaylists = try await playlistRepository.fetchPlaylists(sourceCompositeKeys: sourceKeys).map(
                Playlist.init(from:))
        } else {
            cachedPlaylists = try await playlistRepository.fetchPlaylists().map(Playlist.init(from:))
        }
        return filterPlaylistsForSourceConfiguration(cachedPlaylists)
    }

    private func filterPlaylistsForSourceConfiguration(
        _ playlists: [Playlist],
        configuration: SourceConfigurationSnapshot? = nil
    ) -> [Playlist] {
        guard let accountManager else {
            return playlists
        }

        let configuration = configuration ?? accountManager.sourceConfigurationSnapshot
        let sourceFilter = configuration.hasAnySources ||
            !configuration.isAuthoritative ||
            !preservesAuthoritativeEmptySourceSnapshot
            ? configuration
            : nil
        return LibraryVisibilityFiltering.visibleItems(
            playlists,
            hiddenSourceCompositeKeys: [],
            sourceConfiguration: sourceFilter
        )
    }
}

// MARK: - Playlist Detail ViewModel

@MainActor
@Observable
public final class PlaylistDetailViewModel: MediaDetailViewModelProtocol {
    public private(set) var playlist: Playlist
    public private(set) var tracks: [Track] = [] {
        didSet { updateDerivedTrackState(refreshGenres: true) }
    }
    public private(set) var playlistItems: [PlaylistItem] = []
    public private(set) var filteredRowIDs: [String]?
    public private(set) var availableGenres: [String] = []
    public private(set) var filteredTracks: [Track] = []
    public private(set) var totalDuration: String = "0 min"
    public private(set) var isLoading = false
    public private(set) var hasLoadedTracks = false
    public private(set) var hasUnavailableTracks = false
    public private(set) var error: String?
    public var filterOptions: FilterOptions {
        didSet {
            updateDerivedTrackState()
            FilterPersistence.save(filterOptions, for: "PlaylistDetail-\(playlist.sourceScopedID)")
        }
    }

    private let playlistRepository: PlaylistRepositoryProtocol
    private let syncCoordinator: SyncCoordinator
    private let mutationCoordinator: MutationCoordinator
    private let accountManager: AccountManager?
    private let visibilityStore: LibraryVisibilityStore?
    private let hiddenMediaStore: HiddenMediaStore
    private let includesHidden: Bool
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    private let observesExternalChanges: Bool
    private var shouldSkipNextLoadAfterLocalEdit = false
    private var hasPendingTrackLoad = false
    private var trackLoadTask: Task<Void, Never>?
    private var trackSnapshotRevision: UInt64 = 0

    @ObservationIgnored private let libraryChanges: LibraryChanges?

    public init(
        playlist: Playlist,
        playlistRepository: PlaylistRepositoryProtocol,
        syncCoordinator: SyncCoordinator,
        mutationCoordinator: MutationCoordinator,
        initialTracks: [Track]? = nil,
        initialItems: [PlaylistItem]? = nil,
        observesExternalChanges: Bool = true,
        accountManager: AccountManager? = nil,
        visibilityStore: LibraryVisibilityStore? = nil,
        hiddenMediaStore: HiddenMediaStore? = nil,
        includesHidden: Bool = false,
        libraryChanges: LibraryChanges? = nil
    ) {
        self.libraryChanges = libraryChanges
        let hiddenMediaStore = hiddenMediaStore ?? .shared
        self.playlist = playlist
        if let initialItems {
            self.playlistItems = initialItems
            self.tracks = initialItems.map(\.track)
            self.hasUnavailableTracks = initialItems.contains { !$0.isAvailable }
            self.hasLoadedTracks = true
        } else if let initialTracks {
            self.tracks = initialTracks
            self.hasLoadedTracks = true
        } else {
            self.isLoading = true
        }
        self.playlistRepository = playlistRepository
        self.syncCoordinator = syncCoordinator
        self.mutationCoordinator = mutationCoordinator
        self.accountManager = accountManager
        self.visibilityStore = visibilityStore
        self.hiddenMediaStore = hiddenMediaStore
        self.includesHidden = includesHidden
        self.filterOptions = FilterPersistence.load(for: "PlaylistDetail-\(playlist.sourceScopedID)")
        self.observesExternalChanges = observesExternalChanges
        updateDerivedTrackState(refreshGenres: true)
    }

    /// Starts hidden-media and external-change observation. Safe to call on
    /// every appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        subscriptions.append(hiddenMediaStore.snapshots().dropFirst().observe(self) { model, _ in
            guard !model.includesHidden else { return }
            model.updateDerivedTrackState(refreshGenres: true)
        })
        if let visibilityStore {
            subscriptions.append(
                visibilityStore.snapshots().dropFirst().observe(self) { model, _ in
                    model.updateDerivedTrackState(refreshGenres: true)
                })
        }
        if let accountManager {
            subscriptions.append(
                accountManager.sourceConfigurations().dropFirst().observe(self) { model, _ in
                    model.updateDerivedTrackState(refreshGenres: true)
                })
        }

        if observesExternalChanges {
            // Re-fetch tracks when download, metadata, or playlist state changes.
            observeReloadTriggers()
            observePlaylistRefresh()
        }
    }

    /// Reload tracks when playlists are refreshed (e.g. after adding/removing tracks via mutation).
    private func observePlaylistRefresh() {
        subscriptions.append(ViewModelChangeObserver.observePlaylistRefresh(
            from: syncCoordinator,
            for: self,
            matchingSourceKeys: { model in
                guard let serverKey = MediaSourceIdentity.serverSourceKey(from: model.playlist.sourceCompositeKey) else {
                    return []
                }
                return [serverKey]
            }
        ) { model, serverSourceKey in
            EnsembleLogger.debug("📋 PlaylistDetailViewModel: playlists refreshed from \(serverSourceKey)")
            await model.loadTracks()
        })
    }

    private func observeReloadTriggers() {
        subscriptions += ViewModelChangeObserver.observeDownloadAndMetadataChanges(from: libraryChanges, for: self) { model in
            await model.loadTracks()
        }
    }

    public func loadTracks() async {
        if shouldSkipNextLoadAfterLocalEdit {
            shouldSkipNextLoadAfterLocalEdit = false
            return
        }

        if let trackLoadTask {
            hasPendingTrackLoad = true
            await trackLoadTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let isFirstLoad = !self.hasLoadedTracks
            if isFirstLoad { self.isLoading = true }
            if self.error != nil { self.error = nil }
            repeat {
                self.hasPendingTrackLoad = false
                await self.performTrackLoad()
            } while self.hasPendingTrackLoad
            if isFirstLoad {
                self.hasLoadedTracks = true
                self.isLoading = false
            }
            self.trackLoadTask = nil
        }
        trackLoadTask = task
        await task.value
    }

    private struct CachedPlaylist: Sendable {
        let playlist: Playlist
        let items: [PlaylistItem]
        let tracks: [Track]
        let hasUnavailableTracks: Bool

        init(_ row: CDPlaylist) {
            let mapper = TrackBatchMapper()
            playlist = Playlist(from: row)
            items = row.playlistItemsArray.map {
                PlaylistItem(from: $0, track: $0.track.map(mapper.track))
            }
            tracks = items.map(\.track)
            hasUnavailableTracks = row.hasUnavailableTracks
        }
    }

    private func cachedPlaylist(for playlist: Playlist) async throws -> CachedPlaylist? {
        if let repository = playlistRepository as? PlaylistRepository {
            return try await repository.mapPlaylist(
                ratingKey: playlist.id, sourceCompositeKey: playlist.sourceCompositeKey
            ) { CachedPlaylist($0) }
        }
        return try await playlistRepository.fetchPlaylist(
            ratingKey: playlist.id, sourceCompositeKey: playlist.sourceCompositeKey
        ).map(CachedPlaylist.init)
    }

    private func performTrackLoad() async {
        if shouldSkipNextLoadAfterLocalEdit {
            shouldSkipNextLoadAfterLocalEdit = false
            return
        }
        let revision = trackSnapshotRevision
        let playlistSnapshot = playlist
        func isCurrentSnapshot() -> Bool {
            revision == trackSnapshotRevision && playlistSnapshot.sourceScopedID == playlist.sourceScopedID
        }

        do {
            if let cached = try await cachedPlaylist(for: playlistSnapshot) {
                guard isCurrentSnapshot() else { return }
                if playlist != cached.playlist { playlist = cached.playlist }
                if hasUnavailableTracks != cached.hasUnavailableTracks {
                    hasUnavailableTracks = cached.hasUnavailableTracks
                }
                if shouldPublishTrackSnapshot(cached.tracks, cachedTrackCount: cached.playlist.trackCount) {
                    publishLoadedItems(cached.items, tracks: cached.tracks)
                } else {
                    EnsembleLogger.debug("📋 PlaylistDetailVM.loadTracks '\(playlist.title)': preserving \(self.tracks.count) tracks during empty intermediate reload")
                }
            } else {
                guard isCurrentSnapshot() else { return }
                hasUnavailableTracks = false
                #if os(iOS) || os(tvOS)
                if playlistSnapshot.sourceType == .appleMusic, #available(iOS 18, *) {
                    let catalogTracks = try await syncCoordinator.getAppleMusicCatalogPlaylistTracks(
                        playlistID: playlistSnapshot.id
                    )
                    guard isCurrentSnapshot() else { return }
                    let catalogItems = catalogTracks.enumerated().map { index, track in
                        PlaylistItem(id: "catalog:\(index):\(track.sourceScopedID)", playlistItemID: nil, track: track)
                    }
                    publishLoadedItems(catalogItems, tracks: catalogTracks)
                } else if !tracks.isEmpty {
                    EnsembleLogger.debug("📋 PlaylistDetailVM.loadTracks '\(playlist.title)': preserving \(self.tracks.count) tracks while cached playlist is temporarily unavailable")
                }
                #else
                if !tracks.isEmpty {
                    EnsembleLogger.debug("📋 PlaylistDetailVM.loadTracks '\(playlist.title)': preserving \(self.tracks.count) tracks while cached playlist is temporarily unavailable")
                }
                #endif
            }
        } catch {
            if isCurrentSnapshot() { self.error = error.localizedDescription }
        }
    }

    /// Sync this playlist's tracks from the server, then reload from cache.
    /// Uses a detached task to survive SwiftUI `.refreshable` cancellation.
    public func refreshFromServer() async {
        guard !syncCoordinator.isOffline else {
            await loadTracks()
            return
        }
        guard !syncCoordinator.isSyncing else {
            await loadTracks()
            return
        }

        error = nil

        // Run in a detached task so SwiftUI's .refreshable cancellation doesn't kill the sync
        await Task.detached { [syncCoordinator] in
            await syncCoordinator.syncPlaylistsOnly()
        }.value

        await loadTracks()
    }

    // MARK: - Filtered Collections

    private func publishLoadedItems(_ items: [PlaylistItem], tracks newTracks: [Track]) {
        let itemsChanged = playlistItems != items
        if itemsChanged { playlistItems = items }
        if tracks != newTracks {
            tracks = newTracks
        } else if itemsChanged {
            updateFilteredRowIDs()
        }
    }

    private func updateDerivedTrackState(refreshGenres: Bool = false) {
        let snapshot = LibraryVisibilitySnapshot.capture(
            accountManager: accountManager,
            visibilityStore: visibilityStore,
            hiddenMediaStore: hiddenMediaStore,
            includesHidden: includesHidden
        )
        let visibleTracks = LibraryVisibilityFiltering.visiblePlaylistTracks(
            tracks,
            snapshot: snapshot,
            includesHidden: includesHidden
        )
        if refreshGenres {
            let genres = PlaylistDetailTrackDerivation.genres(in: visibleTracks)
            if availableGenres != genres { availableGenres = genres }
        }
        PlaylistDetailTrackDerivation.make(tracks: visibleTracks, filterOptions: filterOptions)
            .publishChanges(
                filteredTracks: &filteredTracks,
                totalDuration: &totalDuration
            )
        updateFilteredRowIDs()
    }

    private func updateFilteredRowIDs() {
        let ids = PlaylistDetailTrackDerivation.rowIDs(for: filteredTracks, in: playlistItems)
        if filteredRowIDs != ids { filteredRowIDs = ids }
    }

    private func shouldPublishTrackSnapshot(_ nextTracks: [Track], cachedTrackCount: Int) -> Bool {
        if !nextTracks.isEmpty || tracks.isEmpty {
            return true
        }

        // A zero-track playlist is valid only when the cached metadata agrees.
        // During playlist refreshes CoreData can briefly expose relationships
        // before tracks are wired, which should not blank an already visible list.
        return cachedTrackCount == 0
    }

    @discardableResult
    public func renamePlaylist(to newTitle: String) async -> Bool {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            error = "Playlist name cannot be empty."
            return false
        }

        let previousPlaylist = playlist
        trackSnapshotRevision &+= 1
        playlist = playlist.withTitle(trimmed)
        error = nil

        do {
            _ = try await mutationCoordinator.renamePlaylist(playlist, to: trimmed)
            // Keep the optimistic title. MutationCoordinator persists it and emits
            // a refresh notification after the cache update succeeds.
            return true
        } catch {
            trackSnapshotRevision &+= 1
            playlist = previousPlaylist
            self.error = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func renamePlaylist(
        toTrimmedTitle trimmed: String,
        scope: PlaylistMutationToastScope = .playlist
    ) async throws -> (outcome: MutationOutcome, successToast: ToastPayload) {
        let previousPlaylist = playlist
        trackSnapshotRevision &+= 1
        playlist = playlist.withTitle(trimmed)
        error = nil

        do {
            let result = try await mutationCoordinator.finishRename(
                playlist: playlist,
                trimmedTitle: trimmed,
                scope: scope
            )
            // Keep the optimistic title until the persisted refresh arrives.
            return result
        } catch {
            trackSnapshotRevision &+= 1
            playlist = previousPlaylist
            self.error = error.localizedDescription
            throw error
        }
    }

    public func deletePlaylist() async -> Bool {
        do {
            try await mutationCoordinator.deletePlaylist(playlist)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    public var playlistOrigins: PlaylistQueueOrigins {
        PlaylistQueueOrigins(title: playlist.title, playlists: [(playlist, playlistItems)])
    }

    public var canEditPlaylistItems: Bool {
        guard playlist.supportsPlaylistEditing, !playlistItems.isEmpty,
              let sourceType = playlist.sourceType else { return false }
        return !sourceType.capabilities.playlistEditsRequireItemIdentifiers
            || playlistItems.allSatisfy { $0.playlistItemID != nil }
    }

    @discardableResult
    public func removeTrackFromPlaylist(_ track: Track, displayIndex _: Int? = nil, rowID: String? = nil) async -> Bool {
        guard playlist.supportsPlaylistEditing else {
            error = PlaylistMutationError.smartPlaylistReadOnly.localizedDescription
            return false
        }
        guard let removalIndex = PlaylistDetailTrackDerivation.removalIndex(for: track, rowID: rowID, in: playlistItems) else {
            error = "Track is no longer in this playlist."
            return false
        }
        let previousItems = playlistItems
        let previousHasUnavailableTracks = hasUnavailableTracks
        var editedItems = playlistItems
        editedItems.remove(at: removalIndex)
        applyItemSnapshot(editedItems, skipNextLoadAfterLocalEdit: true)

        do {
            try await mutationCoordinator.editPlaylistItems(
                playlist,
                originalItems: previousItems,
                editedItems: editedItems
            )
            Task {
                // Refresh from cache once post-mutation sync catches up.
                try? await Task.sleep(nanoseconds: 500_000_000)
                self.shouldSkipNextLoadAfterLocalEdit = false
                await self.loadTracks()
            }
            return true
        } catch {
            applyItemSnapshot(previousItems, skipNextLoadAfterLocalEdit: false)
            hasUnavailableTracks = previousHasUnavailableTracks
            self.error = error.localizedDescription
            return false
        }
    }

    private func applyTrackSnapshot(_ editedTracks: [Track], skipNextLoadAfterLocalEdit: Bool) {
        trackSnapshotRevision &+= 1
        shouldSkipNextLoadAfterLocalEdit = skipNextLoadAfterLocalEdit
        tracks = editedTracks
        playlist = playlist.withTracks(editedTracks)
    }

    private func applyItemSnapshot(_ editedItems: [PlaylistItem], skipNextLoadAfterLocalEdit: Bool) {
        playlistItems = editedItems
        hasUnavailableTracks = editedItems.contains { !$0.isAvailable }
        applyTrackSnapshot(editedItems.map(\.track), skipNextLoadAfterLocalEdit: skipNextLoadAfterLocalEdit)
    }

    public func saveEditedItems(_ editedItems: [PlaylistItem]) async {
        let previousItems = playlistItems
        let previousHasUnavailableTracks = hasUnavailableTracks
        // Apply immediately so playlist detail reflects edits before network roundtrip.
        applyItemSnapshot(editedItems, skipNextLoadAfterLocalEdit: true)

        do {
            try await mutationCoordinator.editPlaylistItems(
                playlist,
                originalItems: previousItems,
                editedItems: editedItems
            )
            Task {
                // Refresh from cache once post-mutation sync catches up.
                try? await Task.sleep(nanoseconds: 500_000_000)
                self.shouldSkipNextLoadAfterLocalEdit = false
                await self.loadTracks()
            }
        } catch {
            applyItemSnapshot(previousItems, skipNextLoadAfterLocalEdit: false)
            hasUnavailableTracks = previousHasUnavailableTracks
            self.error = error.localizedDescription
        }
    }
}
