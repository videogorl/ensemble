import EnsembleDomain
import EnsemblePersistence
import XCTest

@testable import EnsembleCore

@MainActor
final class VisibleCatalogPoolTests: XCTestCase {
    private let plexPrimary = "plex:acct:srv:1"
    private let plexSecondary = "plex:acct:srv:2"
    private let plexDisabled = "plex:acct:srv:3"
    private let plexServerScope = "plex:acct:srv"

    private func seedAlbumAndTrack(
        in repository: LibraryRepository,
        sourceKey: String,
        artistID: String,
        artistName: String = "Metric",
        albumID: String,
        albumTitle: String,
        year: Int,
        trackID: String,
        trackTitle: String,
        includeArtist: Bool = false
    ) async throws {
        if includeArtist {
            try await repository.batchUpsertArtists(
                [
                    ArtistUpsertInput(
                        ratingKey: artistID, key: "/\(artistID)", name: artistName, summary: nil, thumbPath: nil,
                        artPath: nil, dateAdded: nil, dateModified: nil)
                ], sourceCompositeKey: sourceKey)
        }
        try await repository.batchUpsertAlbums(
            [
                AlbumUpsertInput(
                    ratingKey: albumID, key: "/\(albumID)", title: albumTitle, artistName: artistName,
                    albumArtist: artistName, artistRatingKey: artistID, summary: nil, thumbPath: nil, artPath: nil,
                    year: year, trackCount: 1, dateAdded: nil, dateModified: nil, rating: 0, genreNames: nil)
            ], sourceCompositeKey: sourceKey)
        try await repository.batchUpsertTracks(
            [
                TrackUpsertInput(
                    ratingKey: trackID, key: "/\(trackID)", title: trackTitle, artistName: artistName,
                    albumName: albumTitle, albumRatingKey: albumID, trackNumber: 1, discNumber: 1, duration: 300_000,
                    thumbPath: nil, streamKey: nil, streamId: nil, dateAdded: nil, dateModified: nil, lastPlayed: nil,
                    lastRatedAt: nil, rating: 0, playCount: 0, genreNames: nil)
            ], sourceCompositeKey: sourceKey)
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
        try await seedAlbumAndTrack(
            in: repository, sourceKey: plexPrimary, artistID: "art-1", albumID: "alb-1", albumTitle: "Fantasies",
            year: 2009, trackID: "trk-1", trackTitle: "Help I'm Alive", includeArtist: true)
        try await seedAlbumAndTrack(
            in: repository, sourceKey: plexSecondary, artistID: "art-2", albumID: "alb-2", albumTitle: "Synthetica",
            year: 2012, trackID: "trk-2", trackTitle: "Artificial Nocturne", includeArtist: true)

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
            playlistRepository: EmptyPlaylistRepository(),
            artworkDownloadManager: EmptyArtworkDownloadManager(),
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
        try await seedAlbumAndTrack(
            in: repository, sourceKey: plexPrimary, artistID: "art-1", albumID: "alb-1", albumTitle: "Synthetica",
            year: 2012, trackID: "trk-1", trackTitle: "Artificial Nocturne")
        try await seedAlbumAndTrack(
            in: repository, sourceKey: plexSecondary, artistID: "art-2", albumID: "alb-2", albumTitle: "Synthetica",
            year: 2012, trackID: "trk-2", trackTitle: "Artificial Nocturne")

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

    func testArtistHeroCascadesArtistPhotosAndArtBeforeAnyAlbumCover() {
        let preferred = Artist(
            id: "a", key: "/a", name: "Metric", thumbPath: nil, artPath: "/a/art",
            sourceCompositeKey: plexPrimary, fallbackThumbPath: "/a/album", fallbackRatingKey: "alb-a"
        )
        let secondary = Artist(
            id: "b", key: "/b", name: "Metric", thumbPath: "/b/thumb", artPath: "/b/art",
            sourceCompositeKey: plexSecondary, fallbackThumbPath: "/b/album", fallbackRatingKey: "alb-hidden"
        )
        let hidden = HiddenMediaSnapshot(identities: [
            HiddenMediaIdentity(kind: .album, itemID: "alb-hidden", sourceCompositeKey: plexSecondary)
        ])
        func heroPaths(allowsHiddenAlbumFallback: Bool) -> [String] {
            ArtworkRequest.artistHero(
                [preferred, secondary], hiddenMedia: hidden, allowsHiddenAlbumFallback: allowsHiddenAlbumFallback
            ).map { $0.path ?? "" }
        }

        XCTAssertEqual(heroPaths(allowsHiddenAlbumFallback: false), ["/b/thumb", "/a/art", "/b/art", "/a/album"])
        XCTAssertEqual(
            heroPaths(allowsHiddenAlbumFallback: true), ["/b/thumb", "/a/art", "/b/art", "/a/album", "/b/album"]
        )
    }

    func testArtistArtworkRequestStripsHiddenAlbumFallbackUnlessAllowed() {
        let artist = Artist(
            id: "art-1",
            key: "/art/1",
            name: "Metric",
            thumbPath: nil,
            sourceCompositeKey: plexPrimary,
            fallbackThumbPath: "/albums/alb-hidden/thumb",
            fallbackRatingKey: "alb-hidden"
        )
        let hidden = HiddenMediaSnapshot(identities: [
            HiddenMediaIdentity(kind: .album, itemID: "alb-hidden", sourceCompositeKey: plexPrimary)
        ])

        let stripped = ArtworkRequest.artist(artist, tier: .standard, priority: .normal, hiddenMedia: hidden)
        XCTAssertNil(stripped.fallbackPath)
        XCTAssertNil(stripped.fallbackRatingKey)
        XCTAssertFalse(stripped.hasArtwork)

        let allowed = ArtworkRequest.artist(
            artist,
            tier: .standard,
            priority: .normal,
            hiddenMedia: hidden,
            allowsHiddenAlbumFallback: true
        )
        XCTAssertEqual(allowed.fallbackPath, "/albums/alb-hidden/thumb")
        XCTAssertTrue(allowed.hasArtwork)
    }

    func testFocusAllowlistHandlesServerScopedPlexPlaylists() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let emptyAccounts = AccountManager(keychain: TestKeychain())
        let visibility = LibraryVisibilityStore(userDefaults: defaults)
        let hiddenMedia = HiddenMediaStore(defaults: defaults)
        let playlist = Playlist(
            id: "pl-1",
            key: "/playlists/1",
            title: "Roadtrip",
            sourceCompositeKey: plexServerScope
        )

        visibility.setFocusVisibleSourceCompositeKeys([plexPrimary])
        let allowedSnapshot = LibraryVisibilitySnapshot.capture(
            accountManager: emptyAccounts,
            visibilityStore: visibility,
            hiddenMediaStore: hiddenMedia
        )
        XCTAssertEqual(
            LibraryVisibilityFiltering.visibleItems([playlist], snapshot: allowedSnapshot).map(\.id), ["pl-1"])

        visibility.setFocusVisibleSourceCompositeKeys(["appleMusic:local"])
        let excludedSnapshot = LibraryVisibilitySnapshot.capture(
            accountManager: emptyAccounts,
            visibilityStore: visibility,
            hiddenMediaStore: hiddenMedia
        )
        XCTAssertTrue(LibraryVisibilityFiltering.visibleItems([playlist], snapshot: excludedSnapshot).isEmpty)
    }
}
