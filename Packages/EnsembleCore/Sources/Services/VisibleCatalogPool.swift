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

    public func effectiveHiddenSourceKeys(fallbackEnabledKeys: @autoclosure () -> Set<String> = []) -> Set<String> {
        let candidateKeys = (currentSourceConfiguration?.enabledSourceKeys ?? []).union(fallbackEnabledKeys())
        return visibilityStore?.effectiveHiddenSourceCompositeKeys(
            enabledSourceCompositeKeys: candidateKeys
        ) ?? []
    }

    public func isHiddenSourceKey(_ sourceKey: String) -> Bool {
        let sourceConfiguration = currentSourceConfiguration
        let hiddenKeys = effectiveHiddenSourceKeys(fallbackEnabledKeys: [sourceKey])
        return LibraryVisibilityFiltering.isHiddenSourceKey(
            sourceKey,
            hiddenSourceCompositeKeys: hiddenKeys,
            sourceConfiguration: sourceConfiguration
        )
    }

    public func isSourceVisible(_ sourceKey: String) -> Bool {
        if let activeSourceFilter, !activeSourceFilter.shouldPreserveSourceKey(sourceKey) {
            return false
        }
        return !isHiddenSourceKey(sourceKey)
    }

    public func filterArtists(_ artists: [Artist], includesHidden: Bool = false) -> [Artist] {
        let hiddenKeys = effectiveHiddenSourceKeys(
            fallbackEnabledKeys: Set(artists.compactMap(\.sourceCompositeKey))
        )
        let hiddenMedia = includesHidden ? .empty : hiddenMediaStore.snapshot
        return LibraryVisibilityFiltering.visibleArtists(
            artists,
            hiddenSourceCompositeKeys: hiddenKeys,
            sourceConfiguration: activeSourceFilter,
            hiddenMedia: hiddenMedia
        )
    }

    public func filterAlbums(_ albums: [Album], includesHidden: Bool = false) -> [Album] {
        let hiddenMedia = includesHidden ? .empty : hiddenMediaStore.snapshot
        guard visibilityStore != nil || accountManager != nil else {
            return albums.filter { !hiddenMedia.isHidden($0) }
        }
        let hiddenKeys = effectiveHiddenSourceKeys(
            fallbackEnabledKeys: Set(albums.compactMap(\.sourceCompositeKey))
        )
        return LibraryVisibilityFiltering.visibleAlbums(
            albums,
            hiddenSourceCompositeKeys: hiddenKeys,
            sourceConfiguration: activeSourceFilter,
            hiddenMedia: hiddenMedia
        )
    }

    public func filterTracks(_ tracks: [Track], includesHidden: Bool = false) -> [Track] {
        let hiddenMedia = includesHidden ? .empty : hiddenMediaStore.snapshot
        guard visibilityStore != nil || accountManager != nil else {
            return hiddenMedia.visibleTracks(tracks)
        }
        let hiddenKeys = effectiveHiddenSourceKeys(
            fallbackEnabledKeys: Set(tracks.compactMap(\.sourceCompositeKey))
        )
        return LibraryVisibilityFiltering.visibleTracks(
            tracks,
            hiddenSourceCompositeKeys: hiddenKeys,
            sourceConfiguration: activeSourceFilter,
            hiddenMedia: hiddenMedia
        )
    }

    public func filterPlaylistTracks(_ tracks: [Track], includesHidden: Bool = false) -> [Track] {
        let hiddenKeys = effectiveHiddenSourceKeys(
            fallbackEnabledKeys: Set(tracks.compactMap(\.sourceCompositeKey))
        )
        return LibraryVisibilityFiltering.visiblePlaylistTracks(
            tracks,
            hiddenSourceCompositeKeys: hiddenKeys,
            sourceConfiguration: activeSourceFilter,
            hiddenMedia: hiddenMediaStore.snapshot,
            includesHidden: includesHidden
        )
    }

    public func filterGenres(_ genres: [Genre]) -> [Genre] {
        let hiddenKeys = effectiveHiddenSourceKeys(
            fallbackEnabledKeys: Set(genres.compactMap(\.sourceCompositeKey))
        )
        return LibraryVisibilityFiltering.visibleItems(
            genres,
            hiddenSourceCompositeKeys: hiddenKeys,
            sourceConfiguration: activeSourceFilter,
            hiddenMedia: .empty
        )
    }

    public func filterPlaylists(_ playlists: [Playlist], includesHidden: Bool = false) -> [Playlist] {
        let hiddenKeys = effectiveHiddenSourceKeys(
            fallbackEnabledKeys: Set(playlists.compactMap(\.sourceCompositeKey))
        )
        let hiddenMedia = includesHidden ? .empty : hiddenMediaStore.snapshot
        return LibraryVisibilityFiltering.visibleItems(
            playlists,
            hiddenSourceCompositeKeys: hiddenKeys,
            sourceConfiguration: activeSourceFilter,
            hiddenMedia: hiddenMedia
        )
    }

    public func fetchVisibleArtists(includesHidden: Bool = false) async throws -> [Artist] {
        let artists = try await libraryRepository.fetchArtists().map(Artist.init(from:))
        return filterArtists(artists, includesHidden: includesHidden)
    }

    public func fetchVisibleAlbums(includesHidden: Bool = false) async throws -> [Album] {
        let albums = try await libraryRepository.fetchAlbums().map(Album.init(from:))
        return filterAlbums(albums, includesHidden: includesHidden)
    }

    public func fetchVisibleTracks(includesHidden: Bool = false) async throws -> [Track] {
        let tracks = try await libraryRepository.fetchTracks().map(Track.init(from:))
        return filterTracks(tracks, includesHidden: includesHidden)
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
}
