import EnsemblePersistence
import EnsembleSupport
import Foundation

@MainActor
public final class VisibleCatalogPool {
    private let libraryRepository: LibraryRepositoryProtocol
    private let accountManager: AccountManager?
    private let visibilityStore: LibraryVisibilityStore?
    private let hiddenMediaStore: HiddenMediaStore

    public init(
        libraryRepository: LibraryRepositoryProtocol,
        accountManager: AccountManager? = nil,
        visibilityStore: LibraryVisibilityStore? = nil,
        hiddenMediaStore: HiddenMediaStore? = nil
    ) {
        self.libraryRepository = libraryRepository
        self.accountManager = accountManager
        self.visibilityStore = visibilityStore
        self.hiddenMediaStore = hiddenMediaStore ?? .shared
    }

    public var currentSourceConfiguration: SourceConfigurationSnapshot? {
        accountManager?.sourceConfigurationSnapshot
    }

    public var activeSourceFilter: SourceConfigurationSnapshot? {
        currentSourceConfiguration.flatMap {
            $0.hasAnySources || !$0.isAuthoritative ? $0 : nil
        }
    }

    public func snapshot(includesHidden: Bool = false) -> LibraryVisibilitySnapshot {
        LibraryVisibilitySnapshot.capture(
            accountManager: accountManager,
            visibilityStore: visibilityStore,
            hiddenMediaStore: hiddenMediaStore,
            includesHidden: includesHidden
        )
    }

    public func isHiddenSourceKey(_ sourceKey: String) -> Bool {
        let currentSnapshot = snapshot()
        return LibraryVisibilityFiltering.isHiddenSourceKey(
            sourceKey,
            hiddenSourceCompositeKeys: currentSnapshot.effectiveHiddenSourceKeys(candidateKeys: [sourceKey]),
            sourceConfiguration: currentSourceConfiguration
        )
    }

    public func isSourceVisible(_ sourceKey: String) -> Bool {
        if let activeSourceFilter, !activeSourceFilter.shouldPreserveSourceKey(sourceKey) {
            return false
        }
        return !isHiddenSourceKey(sourceKey)
    }

    public func filterArtists(_ artists: [Artist], includesHidden: Bool = false) -> [Artist] {
        filter(artists, includesHidden: includesHidden, fallsBackToHiddenMediaOnlyWhenUnconfigured: false)
    }

    public func filterAlbums(_ albums: [Album], includesHidden: Bool = false) -> [Album] {
        filter(albums, includesHidden: includesHidden, fallsBackToHiddenMediaOnlyWhenUnconfigured: true)
    }

    public func filterTracks(_ tracks: [Track], includesHidden: Bool = false) -> [Track] {
        filter(tracks, includesHidden: includesHidden, fallsBackToHiddenMediaOnlyWhenUnconfigured: true)
    }

    public func filterPlaylistTracks(_ tracks: [Track], includesHidden: Bool = false) -> [Track] {
        LibraryVisibilityFiltering.visiblePlaylistTracks(
            tracks,
            snapshot: snapshot(includesHidden: includesHidden),
            includesHidden: includesHidden
        )
    }

    public func fetchVisibleArtists(includesHidden: Bool = false) async throws -> [Artist] {
        let artists = try await libraryRepository.fetchArtists().map(Artist.init(from:))
        return filterArtists(artists, includesHidden: includesHidden)
    }

    public func observeChanges<Target: AnyObject>(
        for target: Target,
        onChange: @escaping @MainActor (Target) -> Void
    ) -> [StreamSubscription] {
        var subscriptions: [StreamSubscription] = [
            hiddenMediaStore.snapshots()
                .dropFirst()
                .observe(target) { target, _ in onChange(target) }
        ]
        if let visibilityStore {
            subscriptions.append(
                visibilityStore.snapshots()
                    .dropFirst()
                    .observe(target) { target, _ in onChange(target) }
            )
        }
        if let accountManager {
            subscriptions.append(
                accountManager.sourceConfigurations()
                    .dropFirst()
                    .observe(target) { target, _ in onChange(target) }
            )
        }
        return subscriptions
    }

    private func filter<Item: LibraryVisibilitySourceIdentifiable>(
        _ items: [Item],
        includesHidden: Bool,
        fallsBackToHiddenMediaOnlyWhenUnconfigured: Bool
    ) -> [Item] {
        let currentSnapshot = snapshot(includesHidden: includesHidden)
        if fallsBackToHiddenMediaOnlyWhenUnconfigured, visibilityStore == nil, accountManager == nil {
            return items.filter { !$0.isHidden(in: currentSnapshot.hiddenMedia) }
        }
        return LibraryVisibilityFiltering.visibleItems(items, snapshot: currentSnapshot)
    }
}
