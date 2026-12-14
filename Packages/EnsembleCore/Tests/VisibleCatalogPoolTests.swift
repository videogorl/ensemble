import EnsembleDomain
import EnsemblePersistence
import XCTest

@testable import EnsembleCore

@MainActor
final class VisibleCatalogPoolTests: XCTestCase {
    private let plexPrimary = "plex:acct:srv:1"
    private let plexSecondary = "plex:acct:srv:2"
    private let plexDisabled = "plex:acct:srv:3"

    private final class ArtworkStub: ArtworkDownloadManagerProtocol, @unchecked Sendable {
        func predownloadArtwork(for albums: [CDAlbum], size: Int) async throws -> Int { 0 }
        func predownloadArtwork(for artists: [CDArtist], size: Int) async throws -> Int { 0 }
        func downloadAndCacheArtwork(from url: URL, ratingKey: String, type: ArtworkType) async throws {}
        func getLocalArtworkPath(for ratingKey: String, type: ArtworkType) async throws -> String? { nil }
        func deleteArtwork(for ratingKey: String, type: ArtworkType) async {}
        func deleteArtwork(forRatingKeys ratingKeys: Set<String>) async {}
        func clearArtworkCache() async throws {}
        func getArtworkCacheSize() async throws -> Int64 { 0 }
    }

    private final class PlaylistRepoStub: PlaylistRepositoryProtocol, @unchecked Sendable {
        func fetchPlaylists() async throws -> [CDPlaylist] { [] }
        func fetchPlaylists(sourceCompositeKey: String?) async throws -> [CDPlaylist] { [] }
        func fetchPlaylist(ratingKey: String) async throws -> CDPlaylist? { nil }
        func fetchPlaylist(ratingKey: String, sourceCompositeKey: String?) async throws -> CDPlaylist? { nil }
        func searchPlaylists<Value: Sendable>(query: String, map: @escaping @Sendable ([CDPlaylist]) -> [Value])
            async throws -> [Value]
        { [] }
        func findPlaylistsByTitle(_ title: String, sourceCompositeKeys: Set<String>?) async throws -> [CDPlaylist] {
            []
        }
        func upsertPlaylist(
            ratingKey: String, key: String, title: String, summary: String?, compositePath: String?, isSmart: Bool,
            duration: Int?, trackCount: Int?, dateAdded: Date?, dateModified: Date?, lastPlayed: Date?,
            sourceCompositeKey: String?
        ) async throws -> CDPlaylist { fatalError("unused") }
        func setPlaylistTracks(
            _ trackRatingKeys: [String], forPlaylist playlistRatingKey: String, sourceCompositeKey: String?
        ) async throws {}
        func deletePlaylists(sourceCompositeKey: String) async throws {}
        func deletePlaylist(ratingKey: String, sourceCompositeKey: String) async throws -> Bool { false }
        func removeOrphanedPlaylists(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws
            -> Int
        { 0 }
    }

    private func makeAccountManager() -> AccountManager {
        let manager = AccountManager(keychain: TestKeychain())
        manager.addPlexAccount(
            PlexAccountConfig(
                id: "acct",
                email: "test@example.com",
                plexUsername: "tester",
                authToken: "token",
                servers: [
                    PlexServerConfig(
                        id: "srv",
                        name: "Server",
                        url: "http://127.0.0.1:32400",
                        token: "srv-token",
                        libraries: [
                            PlexLibraryConfig(id: "1", key: "1", title: "Primary", isEnabled: true),
                            PlexLibraryConfig(id: "2", key: "2", title: "Secondary", isEnabled: true),
                            PlexLibraryConfig(id: "3", key: "3", title: "Disabled", isEnabled: false),
                        ]
                    )
                ]
            )
        )
        return manager
    }

    func testVisibleCatalogPoolFiltersHiddenDisabledAndHiddenMedia() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let accounts = makeAccountManager()
        let visibility = LibraryVisibilityStore(userDefaults: defaults)
        visibility.setHiddenSourceCompositeKeys([plexSecondary], inProfile: visibility.activeProfile.id)
        let hiddenMedia = HiddenMediaStore(defaults: defaults)
        hiddenMedia.setHidden(
            true,
            identity: HiddenMediaIdentity(kind: .album, itemID: "a1-hidden", sourceCompositeKey: plexPrimary)
        )

        let pool = VisibleCatalogPool(
            libraryRepository: EmptyLibraryRepository(),
            accountManager: accounts,
            visibilityStore: visibility,
            hiddenMediaStore: hiddenMedia
        )

        let albums = [
            Album(id: "a1", key: "/a1", title: "Visible", artistName: "Artist", sourceCompositeKey: plexPrimary),
            Album(
                id: "a1-hidden", key: "/a1-hidden", title: "Hidden Album", artistName: "Artist",
                sourceCompositeKey: plexPrimary),
            Album(id: "a2", key: "/a2", title: "Hidden Lib", artistName: "Artist", sourceCompositeKey: plexSecondary),
            Album(id: "a3", key: "/a3", title: "Disabled Lib", artistName: "Artist", sourceCompositeKey: plexDisabled),
        ]

        XCTAssertEqual(pool.filterAlbums(albums).map { $0.id }, ["a1"])
        XCTAssertEqual(pool.filterAlbums(albums, includesHidden: true).map { $0.id }, ["a1", "a1-hidden"])
        XCTAssertTrue(pool.isSourceVisible(plexPrimary))
        XCTAssertFalse(pool.isSourceVisible(plexSecondary))
        XCTAssertFalse(pool.isSourceVisible(plexDisabled))
    }

    func testMergedArtistVisibleSourceSectionsRespectVisibilityAndPreferredOrder() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let accounts = makeAccountManager()
        let visibility = LibraryVisibilityStore(userDefaults: defaults)
        let hiddenMedia = HiddenMediaStore(defaults: defaults)
        let settings = SettingsManager(defaults: defaults)
        settings.updateMergingPreferences {
            $0.isEnabled = false
            $0.mergeArtists = false
            $0.preferredSourceKeys = [plexSecondary, plexPrimary]
        }

        let repository = LibraryRepository(coreDataStack: .inMemory())
        try await repository.batchUpsertArtists(
            [
                ArtistUpsertInput(
                    ratingKey: "art-1", key: "/art/1", name: "Metric", summary: nil, thumbPath: nil, artPath: nil,
                    dateAdded: nil, dateModified: nil)
            ], sourceCompositeKey: plexPrimary)
        try await repository.batchUpsertArtists(
            [
                ArtistUpsertInput(
                    ratingKey: "art-2", key: "/art/2", name: "Metric", summary: nil, thumbPath: nil, artPath: nil,
                    dateAdded: nil, dateModified: nil)
            ], sourceCompositeKey: plexSecondary)
        try await repository.batchUpsertAlbums(
            [
                AlbumUpsertInput(
                    ratingKey: "alb-1", key: "/alb/1", title: "Fantasies", artistName: "Metric", albumArtist: "Metric",
                    artistRatingKey: "art-1", summary: nil, thumbPath: nil, artPath: nil, year: 2009, trackCount: 10,
                    dateAdded: nil, dateModified: nil, rating: 0, genreNames: nil)
            ], sourceCompositeKey: plexPrimary)
        try await repository.batchUpsertAlbums(
            [
                AlbumUpsertInput(
                    ratingKey: "alb-2", key: "/alb/2", title: "Synthetica", artistName: "Metric", albumArtist: "Metric",
                    artistRatingKey: "art-2", summary: nil, thumbPath: nil, artPath: nil, year: 2012, trackCount: 11,
                    dateAdded: nil, dateModified: nil, rating: 0, genreNames: nil)
            ], sourceCompositeKey: plexSecondary)
        try await repository.batchUpsertTracks(
            [
                TrackUpsertInput(
                    ratingKey: "trk-1", key: "/trk/1", title: "Help I'm Alive", artistName: "Metric",
                    albumName: "Fantasies", albumRatingKey: "alb-1", trackNumber: 1, discNumber: 1, duration: 286_000,
                    thumbPath: nil, streamKey: nil, streamId: nil, dateAdded: nil, dateModified: nil, lastPlayed: nil,
                    lastRatedAt: nil, rating: 0, playCount: 0, genreNames: nil)
            ], sourceCompositeKey: plexPrimary)
        try await repository.batchUpsertTracks(
            [
                TrackUpsertInput(
                    ratingKey: "trk-2", key: "/trk/2", title: "Artificial Nocturne", artistName: "Metric",
                    albumName: "Synthetica", albumRatingKey: "alb-2", trackNumber: 1, discNumber: 1, duration: 344_000,
                    thumbPath: nil, streamKey: nil, streamId: nil, dateAdded: nil, dateModified: nil, lastPlayed: nil,
                    lastRatedAt: nil, rating: 0, playCount: 0, genreNames: nil)
            ], sourceCompositeKey: plexSecondary)

        let networkMonitor = NetworkMonitor(
            defaults: defaults,
            debounceNanoseconds: 1_000,
            monitorQueue: DispatchQueue(label: "test.visible-pool.network"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        networkMonitor.injectNetworkStateForTesting(.offline, debounced: false)
        let syncCoordinator = SyncCoordinator(
            accountManager: accounts,
            libraryRepository: repository,
            playlistRepository: PlaylistRepoStub(),
            artworkDownloadManager: ArtworkStub(),
            networkMonitor: networkMonitor,
            serverHealthChecker: ServerHealthChecker(accountManager: accounts, networkMonitor: networkMonitor)
        )

        let artistPrimary = Artist(id: "art-1", key: "/art/1", name: "Metric", sourceCompositeKey: plexPrimary)
        let artistSecondary = Artist(id: "art-2", key: "/art/2", name: "Metric", sourceCompositeKey: plexSecondary)
        let displayArtist = DisplayArtist.group(
            [artistPrimary, artistSecondary], preferences: settings.mergingPreferences)[0]

        let viewModel = MergedArtistDetailViewModel(
            displayArtist: displayArtist,
            libraryRepository: repository,
            syncCoordinator: syncCoordinator,
            accountManager: accounts,
            visibilityStore: visibility,
            hiddenMediaStore: hiddenMedia,
            settingsManager: settings
        )
        viewModel.start()
        await viewModel.load()

        XCTAssertEqual(
            viewModel.visibleSourceSections.map { $0.artist.sourceCompositeKey }, [plexSecondary, plexPrimary])
        XCTAssertEqual(viewModel.visibleSourceSections.map { $0.albums.map(\.title) }, [["Synthetica"], ["Fantasies"]])

        visibility.setHiddenSourceCompositeKeys([plexSecondary], inProfile: visibility.activeProfile.id)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(viewModel.visibleSourceSections.map { $0.artist.sourceCompositeKey }, [plexPrimary])
        XCTAssertEqual(viewModel.displaySnapshot.filteredAlbums.map(\.title), ["Fantasies"])

        visibility.setHiddenSourceCompositeKeys([], inProfile: visibility.activeProfile.id)
        try? await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(
            viewModel.visibleSourceSections.map { $0.artist.sourceCompositeKey }, [plexSecondary, plexPrimary])

        visibility.setHiddenSourceCompositeKeys([plexSecondary], inProfile: visibility.activeProfile.id)
        let singleStartModel = MergedArtistDetailViewModel(
            displayArtist: .single(artistPrimary),
            libraryRepository: repository,
            syncCoordinator: syncCoordinator,
            accountManager: accounts,
            visibilityStore: visibility,
            hiddenMediaStore: hiddenMedia,
            settingsManager: settings
        )
        singleStartModel.start()
        await singleStartModel.load()
        XCTAssertEqual(singleStartModel.visibleSourceSections.map { $0.artist.sourceCompositeKey }, [plexPrimary])

        visibility.setHiddenSourceCompositeKeys([], inProfile: visibility.activeProfile.id)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(
            singleStartModel.visibleSourceSections.map { $0.artist.sourceCompositeKey }, [plexSecondary, plexPrimary])
    }

    func testVisibleCatalogPoolEnforcesFocusAllowlistWhenEnabledSourcesAreEmpty() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let emptyAccounts = AccountManager(keychain: TestKeychain())
        let visibility = LibraryVisibilityStore(userDefaults: defaults)
        visibility.setFocusVisibleSourceCompositeKeys([plexPrimary])
        let hiddenMedia = HiddenMediaStore(defaults: defaults)
        let pool = VisibleCatalogPool(
            libraryRepository: EmptyLibraryRepository(),
            accountManager: emptyAccounts,
            visibilityStore: visibility,
            hiddenMediaStore: hiddenMedia
        )

        let albums = [
            Album(id: "a1", key: "/a1", title: "Allowed", artistName: "Artist", sourceCompositeKey: plexPrimary),
            Album(
                id: "a2", key: "/a2", title: "Outside Focus", artistName: "Artist", sourceCompositeKey: plexSecondary),
        ]

        XCTAssertEqual(pool.filterAlbums(albums).map { $0.id }, ["a1"])
        XCTAssertTrue(pool.isSourceVisible(plexPrimary))
        XCTAssertFalse(pool.isSourceVisible(plexSecondary))
    }

    func testArtistDetailResolverExactSourceStaysSingleEvenForHiddenSource() async throws {
        let primary = Artist(id: "art-1", key: "/art/1", name: "Metric", sourceCompositeKey: plexPrimary)
        let secondary = Artist(id: "art-2", key: "/art/2", name: "Metric", sourceCompositeKey: plexSecondary)
        let resolver = ArtistDetailResolver(
            libraryRepository: EmptyLibraryRepository(),
            remoteArtist: { _, _, _ in nil },
            visibleArtists: { $0.filter { $0.sourceCompositeKey != self.plexSecondary } },
            mergingPreferences: { EnsembleMergingPreferences(isEnabled: true, mergeArtists: true) },
            exactSource: true
        )

        let resolved = try await resolver.resolve(.artist(secondary), cachedArtists: [primary, secondary])
        XCTAssertEqual(resolved?.artists.map(\.sourceScopedID), [secondary.sourceScopedID])
    }

    func testDisplayAlbumResolvedTracksFiltersHiddenPreferredCopyBeforeMerging() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let accounts = makeAccountManager()
        let visibility = LibraryVisibilityStore(userDefaults: defaults)
        let hiddenMedia = HiddenMediaStore(defaults: defaults)
        hiddenMedia.setHidden(
            true,
            identity: HiddenMediaIdentity(kind: .track, itemID: "trk-1", sourceCompositeKey: plexPrimary)
        )

        let repository = LibraryRepository(coreDataStack: .inMemory())
        try await repository.batchUpsertAlbums(
            [
                AlbumUpsertInput(
                    ratingKey: "alb-1", key: "/alb/1", title: "Synthetica", artistName: "Metric", albumArtist: "Metric",
                    artistRatingKey: "art-1", summary: nil, thumbPath: nil, artPath: nil, year: 2012, trackCount: 1,
                    dateAdded: nil, dateModified: nil, rating: 0, genreNames: nil)
            ], sourceCompositeKey: plexPrimary)
        try await repository.batchUpsertAlbums(
            [
                AlbumUpsertInput(
                    ratingKey: "alb-2", key: "/alb/2", title: "Synthetica", artistName: "Metric", albumArtist: "Metric",
                    artistRatingKey: "art-2", summary: nil, thumbPath: nil, artPath: nil, year: 2012, trackCount: 1,
                    dateAdded: nil, dateModified: nil, rating: 0, genreNames: nil)
            ], sourceCompositeKey: plexSecondary)
        try await repository.batchUpsertTracks(
            [
                TrackUpsertInput(
                    ratingKey: "trk-1", key: "/trk/1", title: "Artificial Nocturne", artistName: "Metric",
                    albumName: "Synthetica", albumRatingKey: "alb-1", trackNumber: 1, discNumber: 1, duration: 344_000,
                    thumbPath: nil, streamKey: nil, streamId: nil, dateAdded: nil, dateModified: nil, lastPlayed: nil,
                    lastRatedAt: nil, rating: 0, playCount: 0, genreNames: nil)
            ], sourceCompositeKey: plexPrimary)
        try await repository.batchUpsertTracks(
            [
                TrackUpsertInput(
                    ratingKey: "trk-2", key: "/trk/2", title: "Artificial Nocturne", artistName: "Metric",
                    albumName: "Synthetica", albumRatingKey: "alb-2", trackNumber: 1, discNumber: 1, duration: 344_000,
                    thumbPath: nil, streamKey: nil, streamId: nil, dateAdded: nil, dateModified: nil, lastPlayed: nil,
                    lastRatedAt: nil, rating: 0, playCount: 0, genreNames: nil)
            ], sourceCompositeKey: plexSecondary)

        let pool = VisibleCatalogPool(
            libraryRepository: repository,
            accountManager: accounts,
            visibilityStore: visibility,
            hiddenMediaStore: hiddenMedia
        )
        let displayAlbum = DisplayAlbum(
            id: "merged:synthetica",
            albums: [
                Album(
                    id: "alb-1", key: "/alb/1", title: "Synthetica", artistName: "Metric", year: 2012,
                    sourceCompositeKey: plexPrimary),
                Album(
                    id: "alb-2", key: "/alb/2", title: "Synthetica", artistName: "Metric", year: 2012,
                    sourceCompositeKey: plexSecondary),
            ]
        )
        let preferences = EnsembleMergingPreferences(
            isEnabled: true,
            mergeTracks: true,
            preferredSourceKeys: [plexPrimary, plexSecondary]
        )

        let tracks = try await displayAlbum.resolvedTracks(
            using: repository,
            preferences: preferences,
            visibleCatalogPool: pool,
            canPlay: { _ in true }
        )

        XCTAssertEqual(tracks.map(\.id), ["trk-2"])
    }
}
