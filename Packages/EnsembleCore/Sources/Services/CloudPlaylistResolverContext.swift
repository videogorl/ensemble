import EnsembleCloud
import EnsembleDomain
import EnsemblePersistence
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
    private let settingsManager: SettingsManager
    private let libraryRepository: LibraryRepositoryProtocol
    private let availabilityResolver: TrackAvailabilityResolver

    public init(
        accountManager: AccountManager,
        visibilityStore: LibraryVisibilityStore,
        settingsManager: SettingsManager,
        libraryRepository: LibraryRepositoryProtocol,
        availabilityResolver: TrackAvailabilityResolver
    ) {
        self.accountManager = accountManager
        self.visibilityStore = visibilityStore
        self.settingsManager = settingsManager
        self.libraryRepository = libraryRepository
        self.availabilityResolver = availabilityResolver
    }

    /// This device's enabled, unhidden sources, Apple Music authorization and a current subscription (design 3.2).
    /// Authorization and the subscription are read only when Apple Music could contribute a copy.
    public func eligibility() async -> CloudPlaylistResolver.Eligibility {
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        let isAppleVisible = accountManager.isAppleMusicVisible(in: visibilityStore)
        let enabled = accountManager.enabledSources().map(\.compositeKey)
        let hidden = visibilityStore.effectiveHiddenSourceCompositeKeys(enabledSourceCompositeKeys: Set(enabled))
        let sourceKeys = enabled.filter { $0 == appleKey ? isAppleVisible : !hidden.contains($0) }
        var isAuthorized = false
        var canPlayCatalog = false
        #if os(iOS) || os(tvOS)
        if sourceKeys.contains(appleKey), MusicAuthorization.currentStatus == .authorized {
            isAuthorized = true
            canPlayCatalog = (try? await MusicSubscription.current.canPlayCatalogContent) ?? false
        }
        #endif
        return .init(sourceKeys: sourceKeys, isAppleMusicAuthorized: isAuthorized, canPlayAppleMusicCatalog: canPlayCatalog)
    }

    /// Candidate library rows for each query, without loading the library.
    public func rows(for queries: [TrackCopyQuery], sourceKeys: [String]) async throws -> [[Track]] {
        try await CloudPlaylistResolver.libraryRows(for: queries, sourceKeys: Set(sourceKeys), repository: libraryRepository)
    }

    public func resolve(
        _ query: TrackCopyQuery, rows: [Track], eligibility: CloudPlaylistResolver.Eligibility
    ) -> CloudPlaylistResolver.Resolution {
        CloudPlaylistResolver.resolve(
            query, rows: rows, eligibility: eligibility, preferences: settingsManager.mergingPreferences
        ) { [availabilityResolver] track in
            track.isPlayable && availabilityResolver.availability(for: track).canPlay
        }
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
