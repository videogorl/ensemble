import AsyncAlgorithms
import EnsembleCloud
import EnsembleDomain
import EnsemblePersistence
import EnsembleSupport
import Foundation
#if os(iOS) || os(tvOS)
import MusicKit
#endif

extension TrackCopyQuery {
    /// A Shared Playlist item as design section 3.1 describes it: the stored artist, and numbers that stay nil
    /// when unknown (the stand-in turns those into 0, so they never match).
    public init(_ item: CloudPlaylistItem) {
        self.init(
            title: item.title,
            artist: item.artist,
            album: item.album,
            trackNumber: item.trackNumber,
            discNumber: item.discNumber,
            durationMs: item.durationMs.map { Int(clamping: $0) },
            plexServerID: item.plexServerID,
            plexRatingKey: item.plexRatingKey,
            appleCatalogID: item.appleCatalogID,
            appleLibraryID: item.appleLibraryID
        )
    }
}

/// What `CloudPlaylistResolver` needs from this device: live eligibility, the library, Preferred Libraries and
/// current availability. Built once in `DependencyContainer`; a Shared Playlist page asks it each time it chooses.
@MainActor
public final class CloudPlaylistResolverContext {
    private let accountManager: AccountManager
    private let visibilityStore: LibraryVisibilityStore
    private let libraryRepository: LibraryRepositoryProtocol
    private let availabilityResolver: TrackAvailabilityResolver
    /// Apple Music library and catalog lookups, and what they have saved.
    let lookups: CloudPlaylistLookups
    private var canPlayAppleMusicCatalog = false
    private(set) var subscriptionRevision: UInt64 = 0
    #if os(iOS) || os(tvOS)
    private var sourceChanges: StreamSubscription?
    #endif

    init(
        accountManager: AccountManager,
        visibilityStore: LibraryVisibilityStore,
        libraryRepository: LibraryRepositoryProtocol,
        availabilityResolver: TrackAvailabilityResolver,
        lookups: CloudPlaylistLookups? = nil
    ) {
        self.lookups = lookups ?? CloudPlaylistLookups()
        self.accountManager = accountManager
        self.visibilityStore = visibilityStore
        self.libraryRepository = libraryRepository
        self.availabilityResolver = availabilityResolver
        #if os(iOS) || os(tvOS)
        sourceChanges = accountManager.snapshots().map(\.isAppleMusicEnabled).removeDuplicates()
            .filter { !$0 }.observe(self) { context, _ in
                context.lookups.clearCatalogMatches()
                context.updateSubscription(canPlayCatalog: false)
            }
        #endif
    }

    struct Sources: Equatable {
        let keys: [String]
        /// Apple Music is turned on, even if Focus hides it. Turning it off drops saved catalog matches.
        let isAppleMusicEnabled: Bool
        let isAppleMusicAuthorized: Bool
    }

    /// Synchronous inputs that can be checked again after a suspended lookup.
    var sources: Sources {
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        let isAppleVisible = accountManager.isAppleMusicVisible(in: visibilityStore)
        let enabled = accountManager.enabledSources().map(\.compositeKey)
        let hidden = visibilityStore.effectiveHiddenSourceCompositeKeys(enabledSourceCompositeKeys: Set(enabled))
        let sourceKeys = enabled.filter { $0 == appleKey ? isAppleVisible : !hidden.contains($0) }
        var isAuthorized = false
        #if os(iOS) || os(tvOS)
        isAuthorized = sourceKeys.contains(appleKey) && MusicAuthorization.currentStatus == .authorized
        #endif
        return Sources(keys: sourceKeys, isAppleMusicEnabled: enabled.contains(appleKey), isAppleMusicAuthorized: isAuthorized)
    }

    /// Refresh for display only. A subscription update observed during the read takes precedence.
    func refreshSubscription(for sources: Sources) async {
        #if os(iOS) || os(tvOS)
        guard sources.isAppleMusicAuthorized else { return }
        let revision = subscriptionRevision
        let canPlayCatalog = (try? await MusicSubscription.current.canPlayCatalogContent) ?? false
        guard !Task.isCancelled, revision == subscriptionRevision, self.sources == sources else { return }
        updateSubscription(canPlayCatalog: canPlayCatalog)
        #endif
    }

    /// Playback can choose immediately using the last known subscription answer.
    func eligibility(for sources: Sources) -> CloudPlaylistResolver.Eligibility {
        .init(
            sourceKeys: sources.keys,
            isAppleMusicAuthorized: sources.isAppleMusicAuthorized,
            canPlayAppleMusicCatalog: sources.isAppleMusicAuthorized && canPlayAppleMusicCatalog
        )
    }

    private func updateSubscription(canPlayCatalog: Bool) {
        guard canPlayAppleMusicCatalog != canPlayCatalog else { return }
        canPlayAppleMusicCatalog = canPlayCatalog
        subscriptionRevision &+= 1
    }

    /// Candidate library rows for each query, without loading the library.
    public func rows(for queries: [TrackCopyQuery], sourceKeys: [String]) async throws -> [[Track]] {
        try await CloudPlaylistResolver.libraryRows(for: queries, sourceKeys: Set(sourceKeys), repository: libraryRepository)
    }

    @concurrent nonisolated static func rankedCopies(
        for queries: [TrackCopyQuery], rows: [[Track]], eligibility: CloudPlaylistResolver.Eligibility,
        preferences: EnsembleMergingPreferences
    ) async -> [[Track]]? {
        var ranked: [[Track]] = []
        ranked.reserveCapacity(queries.count)
        for (query, copies) in zip(queries, rows) {
            guard !Task.isCancelled else { return nil }
            ranked.append(CloudPlaylistResolver.rankedCopies(
                of: query, rows: copies, eligibility: eligibility, preferences: preferences
            ))
        }
        return ranked
    }

    func canPlay(_ track: Track) -> Bool {
        track.isPlayable && availabilityResolver.availability(for: track).canPlay
    }

    /// Fires when the Apple Music subscription changes. Never fires where Apple Music has no copies.
    public func subscriptionChanges() -> AsyncStream<Void> {
        AsyncStream { continuation in
            #if os(iOS) || os(tvOS)
            let task = Task { [weak self] in
                for await subscription in MusicSubscription.subscriptionUpdates {
                    guard let self, !Task.isCancelled else { break }
                    updateSubscription(canPlayCatalog: subscription.canPlayCatalogContent)
                    continuation.yield()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
            #else
            continuation.finish()
            #endif
        }
    }
}
