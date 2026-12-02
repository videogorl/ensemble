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
        sourceChanges = accountManager.snapshots().observe(self.lookups) { lookups, snapshot in
            if !snapshot.isAppleMusicEnabled { lookups.clearCatalogMatches() }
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

    /// A current subscription is needed only when Apple Music could contribute a copy.
    func eligibility(for sources: Sources) async -> CloudPlaylistResolver.Eligibility {
        var canPlayCatalog = false
        #if os(iOS) || os(tvOS)
        if sources.isAppleMusicAuthorized {
            canPlayCatalog = (try? await MusicSubscription.current.canPlayCatalogContent) ?? false
        }
        #endif
        return .init(
            sourceKeys: sources.keys,
            isAppleMusicAuthorized: sources.isAppleMusicAuthorized,
            canPlayAppleMusicCatalog: canPlayCatalog
        )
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
            let task = Task {
                for await _ in MusicSubscription.subscriptionUpdates { continuation.yield() }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
            #else
            continuation.finish()
            #endif
        }
    }
}
