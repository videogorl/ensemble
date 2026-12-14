import CoreData
import EnsembleAPI
import XCTest

@testable import EnsembleCore
@testable import EnsembleDomain
@testable import EnsemblePersistence

@MainActor
final class MergedAssetResolverTests: XCTestCase {
    private enum MockError: Error {
        case unimplemented
    }

    private final class TestKeychain: KeychainServiceProtocol, @unchecked Sendable {
        private var storage: [String: String] = [:]
        func save(_ value: String, forKey key: String) throws { storage[key] = value }
        func get(_ key: String) throws -> String? { storage[key] }
        func delete(_ key: String) throws { storage.removeValue(forKey: key) }
    }

    private final class ArtworkDownloadManagerStub: ArtworkDownloadManagerProtocol, @unchecked Sendable {
        func predownloadArtwork(for albums: [CDAlbum], size: Int) async throws -> Int { 0 }
        func predownloadArtwork(for artists: [CDArtist], size: Int) async throws -> Int { 0 }
        func downloadAndCacheArtwork(from url: URL, ratingKey: String, type: ArtworkType) async throws {}
        func getLocalArtworkPath(for ratingKey: String, type: ArtworkType) async throws -> String? { nil }
        func deleteArtwork(for ratingKey: String, type: ArtworkType) async {}
        func deleteArtwork(forRatingKeys ratingKeys: Set<String>) async {}
        func clearArtworkCache() async throws {}
        func getArtworkCacheSize() async throws -> Int64 { 0 }
    }

    private final class PlaylistRepositoryStub: PlaylistRepositoryProtocol, @unchecked Sendable {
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
        ) async throws -> CDPlaylist { throw MockError.unimplemented }
        func setPlaylistTracks(
            _ trackRatingKeys: [String], forPlaylist playlistRatingKey: String, sourceCompositeKey: String?
        ) async throws {}
        func deletePlaylists(sourceCompositeKey: String) async throws {}
        func deletePlaylist(ratingKey: String, sourceCompositeKey: String) async throws -> Bool { false }
        func removeOrphanedPlaylists(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws
            -> Int
        { 0 }
    }

    private final class AssetProviderStub:
        MusicSourceConnector,
        MusicSourceArtistAssetProviding,
        MusicSourceDetailProviding,
        @unchecked Sendable
    {
        let sourceIdentifier: MusicSourceIdentifier
        var backdropByArtistKey: [String: (name: String, path: String)] = [:]
        var artworkPathsByArtistKey: [String: [String]] = [:]
        var artistDetailByKey: [String: ArtistDetail] = [:]
        var albumDetailByKey: [String: AlbumDetail] = [:]
        var similarAlbumsByKey: [String: [Album]] = [:]

        init(sourceIdentifier: MusicSourceIdentifier) {
            self.sourceIdentifier = sourceIdentifier
        }

        func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch {
            LibraryBatch(queryStartedAt: Date())
        }
        func fetchPlaylistHeaders() async throws -> PlaylistHeaderList {
            PlaylistHeaderList(headers: [], inventory: nil, queryStartedAt: Date())
        }
        func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { [] }
        func getArtworkURL(path: String?, size: Int) async throws -> URL? { nil }
        func getHomeHubs(limit: Int) async throws -> [Hub] { [] }

        func getArtistBackdrop(artistKey: String) async throws -> (name: String, path: String)? {
            backdropByArtistKey[artistKey]
        }

        func getArtistArtworkPaths(artistKey: String, limit: Int) async -> [String] {
            Array((artworkPathsByArtistKey[artistKey] ?? []).prefix(limit))
        }

        func getAlbumTracks(albumKey: String) async throws -> [Track] { [] }
        func getArtistAlbums(artistKey: String) async throws -> [Album] { [] }
        func getArtistTracks(artistKey: String) async throws -> [Track] { [] }
        func getArtistDetail(artistKey: String) async throws -> ArtistDetail? { artistDetailByKey[artistKey] }
        func getAlbumDetail(albumKey: String) async throws -> AlbumDetail? { albumDetailByKey[albumKey] }
        func getSimilarAlbums(albumKey: String) async throws -> [Album] { similarAlbumsByKey[albumKey] ?? [] }
    }

    private final class LibraryRepositoryStub: LibraryRepositoryProtocol, @unchecked Sendable {
        var artists: [CDArtist] = []
        var albumsByArtistSource: [String: [CDAlbum]] = [:]

        func refreshContext() async {}
        func fetchArtists() async throws -> [CDArtist] { artists }
        func fetchArtist(ratingKey: String) async throws -> CDArtist? {
            artists.first { $0.ratingKey == ratingKey }
        }
        func fetchArtist(ratingKey: String, sourceCompositeKey: String?) async throws -> CDArtist? {
            artists.first {
                $0.ratingKey == ratingKey
                    && (sourceCompositeKey == nil || $0.sourceCompositeKey == sourceCompositeKey)
            }
        }
        func fetchAlbums() async throws -> [CDAlbum] { albumsByArtistSource.values.flatMap { $0 } }
        func fetchAlbum(ratingKey: String) async throws -> CDAlbum? { nil }
        func fetchAlbums(forArtist artistRatingKey: String) async throws -> [CDAlbum] { [] }
        func fetchAlbums(forArtist artistRatingKey: String, sourceCompositeKey: String) async throws -> [CDAlbum] {
            albumsByArtistSource["\(sourceCompositeKey)||\(artistRatingKey)"] ?? []
        }
        func fetchTracks() async throws -> [CDTrack] { [] }
        func fetchTracks(forSource sourceCompositeKey: String) async throws -> [CDTrack] { [] }
        func fetchSiriEligibleTracks() async throws -> [CDTrack] { [] }
        func fetchTracks(forAlbum albumRatingKey: String) async throws -> [CDTrack] { [] }
        func fetchTracks(forAlbum albumRatingKey: String, sourceCompositeKey: String) async throws -> [CDTrack] { [] }
        func fetchTracks(forArtist artistRatingKey: String) async throws -> [CDTrack] { [] }
        func fetchTracks(forArtist artistRatingKey: String, sourceCompositeKey: String) async throws -> [CDTrack] { [] }
        func fetchFavoriteTracks() async throws -> [CDTrack] { [] }
        func fetchTrack(ratingKey: String) async throws -> CDTrack? { nil }
        func fetchTrack(ratingKey: String, sourceCompositeKey: String?) async throws -> CDTrack? { nil }
        func upsertTrack(
            ratingKey: String, key: String, title: String, artistName: String?, albumName: String?,
            albumRatingKey: String?, trackNumber: Int?, discNumber: Int?, duration: Int?, thumbPath: String?,
            streamKey: String?, dateAdded: Date?, dateModified: Date?, lastPlayed: Date?, lastRatedAt: Date?,
            rating: Int?, playCount: Int?, genreNames: String?, sourceCompositeKey: String?
        ) async throws -> CDTrack { throw MockError.unimplemented }
        func fetchGenres() async throws -> [CDGenre] { [] }
        func upsertGenre(ratingKey: String?, key: String, title: String, sourceCompositeKey: String?) async throws
            -> CDGenre
        { throw MockError.unimplemented }
        func searchTracks<Value: Sendable>(query: String, map: @escaping @Sendable ([CDTrack]) -> [Value]) async throws
            -> [Value]
        { [] }
        func searchArtists<Value: Sendable>(query: String, map: @escaping @Sendable ([CDArtist]) -> [Value])
            async throws -> [Value]
        { [] }
        func searchAlbums<Value: Sendable>(query: String, map: @escaping @Sendable ([CDAlbum]) -> [Value]) async throws
            -> [Value]
        { [] }
        func findTracksByTitle(_ title: String, sourceCompositeKeys: Set<String>?) async throws -> [CDTrack] { [] }
        func findArtistsByName(_ name: String, sourceCompositeKeys: Set<String>?) async throws -> [CDArtist] {
            artists.filter { artist in
                let matchesName = artist.name.localizedCaseInsensitiveContains(name)
                let matchesSource =
                    sourceCompositeKeys.map { keys in
                        artist.sourceCompositeKey.map(keys.contains) ?? false
                    } ?? true
                return matchesName && matchesSource
            }
        }
        func findAlbumsByTitle(_ title: String, sourceCompositeKeys: Set<String>?) async throws -> [CDAlbum] { [] }
        func fetchMusicSources() async throws -> [CDMusicSource] { [] }
        func upsertMusicSource(
            compositeKey: String, type: String, accountId: String, serverId: String, libraryId: String,
            displayName: String?, accountName: String?
        ) async throws -> CDMusicSource { throw MockError.unimplemented }
        func updateMusicSourceSyncTimestamp(compositeKey: String) async throws {}
        func deleteAllData(forSourceCompositeKey: String) async throws {}
        func deleteAllLibraryData() async throws {}
        func removeOrphanedArtists(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int
        { 0 }
        func removeOrphanedAlbums(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int {
            0
        }
        func removeOrphanedTracks(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int {
            0
        }
        func fetchArtistTimestamps(forSource sourceKey: String) async throws -> [String: Date] { [:] }
        func removeOrphanedGenres(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int {
            0
        }
        func batchUpsertArtists(_ inputs: [ArtistUpsertInput], sourceCompositeKey: String) async throws {}
        func batchUpsertAlbums(_ inputs: [AlbumUpsertInput], sourceCompositeKey: String) async throws {}
        func batchUpsertTracks(_ inputs: [TrackUpsertInput], sourceCompositeKey: String) async throws {}
        func drainTrackReparentInfo() -> [TrackReparentInfo] { [] }
    }

    private func makeStack() -> CoreDataStack {
        CoreDataStack.inMemory()
    }

    private func makeCDArtist(
        in stack: CoreDataStack,
        ratingKey: String,
        name: String,
        sourceKey: String,
        artPath: String? = nil,
        thumbPath: String? = nil,
        summary: String? = nil
    ) -> CDArtist {
        let artist = CDArtist(context: stack.viewContext)
        artist.ratingKey = ratingKey
        artist.key = "/library/metadata/\(ratingKey)"
        artist.name = name
        artist.sourceCompositeKey = sourceKey
        artist.artPath = artPath
        artist.thumbPath = thumbPath
        artist.summary = summary
        return artist
    }

    private func makeCDAlbum(
        in stack: CoreDataStack,
        ratingKey: String,
        title: String,
        artistName: String,
        sourceKey: String,
        thumbPath: String? = nil
    ) -> CDAlbum {
        let album = CDAlbum(context: stack.viewContext)
        album.ratingKey = ratingKey
        album.key = "/library/metadata/\(ratingKey)"
        album.title = title
        album.artistName = artistName
        album.sourceCompositeKey = sourceKey
        album.thumbPath = thumbPath
        return album
    }

    private func makeHarness(
        plexKey: String = "plex:acct:srv:lib",
        secondaryKey: String = "plex:acct:srv:lib2",
        includeAccountManager: Bool = true
    ) -> (
        stack: CoreDataStack,
        repository: LibraryRepositoryStub,
        accountManager: AccountManager?,
        visibilityStore: LibraryVisibilityStore,
        hiddenMediaStore: HiddenMediaStore,
        settingsManager: SettingsManager,
        syncCoordinator: SyncCoordinator,
        plexProvider: AssetProviderStub,
        secondaryProvider: AssetProviderStub,
        resolver: MergedAssetResolver
    ) {
        let stack = makeStack()
        let repository = LibraryRepositoryStub()
        let accountManager = AccountManager(keychain: TestKeychain())
        accountManager.addPlexAccount(
            PlexAccountConfig(
                id: "acct",
                email: "test@example.com",
                authToken: "token",
                servers: [
                    PlexServerConfig(
                        id: "srv",
                        name: "Minibar",
                        url: "http://127.0.0.1:32400",
                        token: "server-token",
                        libraries: [
                            PlexLibraryConfig(id: "lib", key: "lib", title: "Music", isEnabled: true, allowSync: true),
                            PlexLibraryConfig(
                                id: "lib2", key: "lib2", title: "Secondary", isEnabled: true, allowSync: true),
                        ]
                    )
                ]
            ))

        let visibilityStore = LibraryVisibilityStore(userDefaults: .isolated())
        let hiddenMediaStore = HiddenMediaStore(defaults: .isolated())
        let settingsManager = SettingsManager(defaults: .isolated())

        let networkMonitor = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 1_000,
            monitorQueue: DispatchQueue(label: "test.merged-asset.network"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        let serverHealthChecker = ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitor)
        let syncCoordinator = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: repository,
            playlistRepository: PlaylistRepositoryStub(),
            artworkDownloadManager: ArtworkDownloadManagerStub(),
            networkMonitor: networkMonitor,
            serverHealthChecker: serverHealthChecker
        )

        let plexID = MusicSourceIdentifier(compositeKey: plexKey)!
        let secondaryID = MusicSourceIdentifier(compositeKey: secondaryKey)!
        let plexProvider = AssetProviderStub(sourceIdentifier: plexID)
        let secondaryProvider = AssetProviderStub(sourceIdentifier: secondaryID)
        syncCoordinator.setSyncProvidersForTesting([
            plexKey: plexProvider,
            secondaryKey: secondaryProvider,
        ])

        let resolver = MergedAssetResolver(
            libraryRepository: repository,
            syncCoordinator: syncCoordinator,
            accountManager: includeAccountManager ? accountManager : nil,
            visibilityStore: visibilityStore,
            hiddenMediaStore: hiddenMediaStore,
            settingsManager: settingsManager
        )

        return (
            stack, repository, includeAccountManager ? accountManager : nil, visibilityStore, hiddenMediaStore,
            settingsManager, syncCoordinator, plexProvider, secondaryProvider, resolver
        )
    }

    func testAppleMusicTrackPicksUpPreferredPlexArtistBackdropAndSlideshow() async {
        let plexKey = "plex:acct:srv:lib"
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        let h = makeHarness(plexKey: plexKey, secondaryKey: appleKey, includeAccountManager: false)
        h.settingsManager.setMergingPreferences(
            EnsembleMergingPreferences(
                isEnabled: true,
                preferredSourceKeys: [plexKey, appleKey]
            ))

        h.repository.artists = [
            makeCDArtist(
                in: h.stack,
                ratingKey: "apple-artist:m83",
                name: "M83",
                sourceKey: appleKey,
                thumbPath: "https://music.apple.com/m83.jpg"
            ),
            makeCDArtist(
                in: h.stack,
                ratingKey: "42",
                name: "M83",
                sourceKey: plexKey,
                artPath: "/library/metadata/42/art/1",
                thumbPath: "/library/metadata/42/thumb/1"
            ),
        ]
        h.plexProvider.artworkPathsByArtistKey["42"] = [
            "/library/metadata/42/art/2",
            "/library/metadata/42/poster/1",
        ]

        let backdrop = await h.resolver.resolveArtistBackdrop(
            artistID: "apple-artist:m83",
            artistName: "M83",
            sourceKey: appleKey
        )

        XCTAssertEqual(backdrop?.name, "M83")
        XCTAssertEqual(
            backdrop?.requests.map { "\($0.sourceKey ?? "")|\($0.path ?? "")" },
            [
                "\(plexKey)|/library/metadata/42/art/1",
                "\(plexKey)|/library/metadata/42/thumb/1",
                "\(appleKey)|https://music.apple.com/m83.jpg",
            ]
        )

        let slideshow = await h.resolver.resolveArtistSlideshowRequests(
            artistID: "apple-artist:m83",
            artistName: "M83",
            sourceKey: appleKey,
            existingRequests: backdrop?.requests ?? [],
            limit: 6
        )

        XCTAssertEqual(
            slideshow.map { "\($0.sourceKey ?? "")|\($0.path ?? "")" },
            [
                "\(plexKey)|/library/metadata/42/art/1",
                "\(plexKey)|/library/metadata/42/thumb/1",
                "\(plexKey)|/library/metadata/42/art/2",
                "\(plexKey)|/library/metadata/42/poster/1",
                "\(appleKey)|https://music.apple.com/m83.jpg",
            ]
        )
    }

    func testHiddenPlexLibraryDoesNotLeakArtistAssetsToOtherVisibleLibrary() async {
        let plexKey = "plex:acct:srv:lib"
        let secondaryKey = "plex:acct:srv:lib2"
        let h = makeHarness(plexKey: plexKey, secondaryKey: secondaryKey, includeAccountManager: true)
        h.settingsManager.setMergingPreferences(
            EnsembleMergingPreferences(
                isEnabled: true,
                preferredSourceKeys: [plexKey, secondaryKey]
            ))
        let profile = h.visibilityStore.createProfile(name: "Secondary Only")
        h.visibilityStore.setHiddenSourceCompositeKeys([plexKey], inProfile: profile.id)
        h.visibilityStore.setActiveProfile(id: profile.id)

        h.repository.artists = [
            makeCDArtist(
                in: h.stack,
                ratingKey: "sec-m83",
                name: "M83",
                sourceKey: secondaryKey,
                thumbPath: "/sec/m83.jpg"
            ),
            makeCDArtist(
                in: h.stack,
                ratingKey: "42",
                name: "M83",
                sourceKey: plexKey,
                artPath: "/library/metadata/42/art/1",
                thumbPath: "/library/metadata/42/thumb/1"
            ),
        ]
        h.plexProvider.artworkPathsByArtistKey["42"] = ["/library/metadata/42/art/2"]

        let backdrop = await h.resolver.resolveArtistBackdrop(
            artistID: "sec-m83",
            artistName: "M83",
            sourceKey: secondaryKey
        )
        XCTAssertEqual(
            backdrop?.requests.map { "\($0.sourceKey ?? "")|\($0.path ?? "")" },
            ["\(secondaryKey)|/sec/m83.jpg"]
        )

        let slideshow = await h.resolver.resolveArtistSlideshowRequests(
            artistID: "sec-m83",
            artistName: "M83",
            sourceKey: secondaryKey,
            existingRequests: backdrop?.requests ?? [],
            limit: 6
        )
        XCTAssertEqual(
            slideshow.map { "\($0.sourceKey ?? "")|\($0.path ?? "")" },
            ["\(secondaryKey)|/sec/m83.jpg"]
        )
    }

    func testPreferredLibrariesOrderChangeFlipsBackdropOrderAndPoolFingerprint() async {
        let plexKey = "plex:acct:srv:lib"
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        let h = makeHarness(plexKey: plexKey, secondaryKey: appleKey, includeAccountManager: false)

        h.repository.artists = [
            makeCDArtist(
                in: h.stack,
                ratingKey: "apple-artist:m83",
                name: "M83",
                sourceKey: appleKey,
                thumbPath: "https://music.apple.com/m83.jpg"
            ),
            makeCDArtist(
                in: h.stack,
                ratingKey: "42",
                name: "M83",
                sourceKey: plexKey,
                artPath: "/library/metadata/42/art/1"
            ),
        ]

        h.settingsManager.setMergingPreferences(
            EnsembleMergingPreferences(
                isEnabled: false,
                preferredSourceKeys: [appleKey, plexKey]
            ))
        let firstFingerprint = h.resolver.poolFingerprint
        let appleFirst = await h.resolver.resolveArtistBackdrop(
            artistID: "apple-artist:m83",
            artistName: "M83",
            sourceKey: appleKey
        )
        XCTAssertEqual(appleFirst?.requests.first?.sourceKey, appleKey)

        h.settingsManager.setMergingPreferences(
            EnsembleMergingPreferences(
                isEnabled: false,
                preferredSourceKeys: [plexKey, appleKey]
            ))
        let secondFingerprint = h.resolver.poolFingerprint
        let plexFirst = await h.resolver.resolveArtistBackdrop(
            artistID: "apple-artist:m83",
            artistName: "M83",
            sourceKey: appleKey
        )
        XCTAssertNotEqual(firstFingerprint, secondFingerprint)
        XCTAssertEqual(plexFirst?.requests.first?.sourceKey, plexKey)
    }

    func testPunctuationNormalizedArtistMatchesAcrossSources() async {
        let plexKey = "plex:acct:srv:lib"
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        let h = makeHarness(plexKey: plexKey, secondaryKey: appleKey, includeAccountManager: false)
        h.settingsManager.setMergingPreferences(
            EnsembleMergingPreferences(
                isEnabled: true,
                preferredSourceKeys: [plexKey, appleKey]
            ))

        h.repository.artists = [
            makeCDArtist(
                in: h.stack,
                ratingKey: "99",
                name: "Guns N' Roses",
                sourceKey: plexKey,
                artPath: "/library/metadata/99/art/1"
            )
        ]

        let backdrop = await h.resolver.resolveArtistBackdrop(
            artistID: "apple-artist:gnr",
            artistName: "Guns N’ Roses",
            sourceKey: appleKey
        )
        XCTAssertEqual(backdrop?.requests.first?.sourceKey, plexKey)
        XCTAssertEqual(backdrop?.requests.first?.path, "/library/metadata/99/art/1")
    }

    func testLockScreenArtworkCandidatesCascadeAndSkipHiddenAlbums() async {
        let plexKey = "plex:acct:srv:lib"
        let secondaryKey = "plex:acct:srv:lib2"
        let h = makeHarness(plexKey: plexKey, secondaryKey: secondaryKey, includeAccountManager: true)
        h.settingsManager.setMergingPreferences(
            EnsembleMergingPreferences(
                isEnabled: true,
                preferredSourceKeys: [plexKey, secondaryKey]
            ))

        h.repository.artists = [
            makeCDArtist(
                in: h.stack,
                ratingKey: "42",
                name: "M83",
                sourceKey: plexKey,
                artPath: "/library/metadata/42/art/1"
            ),
            makeCDArtist(
                in: h.stack,
                ratingKey: "sec-m83",
                name: "M83",
                sourceKey: secondaryKey,
                thumbPath: "/sec/m83.jpg"
            ),
        ]
        h.repository.albumsByArtistSource["\(plexKey)||42"] = [
            makeCDAlbum(
                in: h.stack, ratingKey: "alb-visible", title: "Hurry Up", artistName: "M83", sourceKey: plexKey,
                thumbPath: "/alb-visible"),
            makeCDAlbum(
                in: h.stack, ratingKey: "alb-hidden", title: "Hidden Album", artistName: "M83", sourceKey: plexKey,
                thumbPath: "/alb-hidden"),
        ]
        h.hiddenMediaStore.setHidden(
            true,
            identity: HiddenMediaIdentity(kind: .album, itemID: "alb-hidden", sourceCompositeKey: plexKey)
        )

        let requests = await h.resolver.resolveLockScreenArtworkCandidates(
            artistID: "sec-m83",
            artistName: "M83",
            sourceKey: secondaryKey,
            excludingAlbumId: nil,
            limit: 8
        )

        XCTAssertEqual(
            requests.map { "\($0.sourceKey ?? "")|\($0.path ?? "")" },
            [
                "\(plexKey)|/library/metadata/42/art/1",
                "\(secondaryKey)|/sec/m83.jpg",
                "\(plexKey)|/alb-visible",
            ]
        )
    }

    func testArtistDetailCascadesBioQuickFactsAndSimilarArtistsFromSecondaryVisibleSource() async {
        let plexKey = "plex:acct:srv:lib"
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        let h = makeHarness(plexKey: plexKey, secondaryKey: appleKey, includeAccountManager: false)
        h.settingsManager.setMergingPreferences(
            EnsembleMergingPreferences(
                isEnabled: true,
                preferredSourceKeys: [appleKey, plexKey]
            ))

        h.repository.artists = [
            makeCDArtist(
                in: h.stack,
                ratingKey: "42",
                name: "M83",
                sourceKey: plexKey,
                thumbPath: "/plex/m83.jpg",
                summary: "French electronic band led by Anthony Gonzalez."
            ),
            makeCDArtist(
                in: h.stack,
                ratingKey: "77",
                name: "CHVRCHES",
                sourceKey: plexKey,
                thumbPath: "/plex/chvrches.jpg"
            ),
        ]
        h.plexProvider.artistDetailByKey["42"] = ArtistDetail(
            genres: ["Electronic", "Synth-pop"],
            country: "France",
            similarArtists: ["CHVRCHES"],
            styles: ["Dream Pop"],
            artistName: "M83"
        )

        let appleArtist = Artist(
            id: "apple-artist:m83",
            key: "/apple/artist/m83",
            name: "M83",
            summary: nil,
            thumbPath: nil,
            sourceCompositeKey: appleKey
        )
        let vm = ArtistDetailViewModel(
            artist: appleArtist,
            libraryRepository: h.repository,
            syncCoordinator: h.syncCoordinator,
            accountManager: h.accountManager,
            visibilityStore: h.visibilityStore,
            hiddenMediaStore: h.hiddenMediaStore,
            mergedAssetResolver: h.resolver
        )

        await vm.loadArtistDetail()

        XCTAssertEqual(vm.resolvedSummary, "French electronic band led by Anthony Gonzalez.")
        XCTAssertEqual(vm.artistDetail?.country, "France")
        XCTAssertEqual(vm.artistDetail?.genres, ["Electronic", "Synth-pop"])
        XCTAssertEqual(vm.artistDetail?.styles, ["Dream Pop"])
        XCTAssertEqual(vm.resolvedSimilarArtists.map(\.name), ["CHVRCHES"])
        XCTAssertEqual(vm.pooledArtworkCandidates.first?.sourceCompositeKey, plexKey)
    }

    func testAlbumDetailCascadesRichMetadataAndSimilarAlbumsFromSecondaryConstituent() async {
        let plexKey = "plex:acct:srv:lib"
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        let h = makeHarness(plexKey: plexKey, secondaryKey: appleKey, includeAccountManager: false)
        h.settingsManager.setMergingPreferences(
            EnsembleMergingPreferences(
                isEnabled: true,
                preferredSourceKeys: [appleKey, plexKey]
            ))

        h.plexProvider.albumDetailByKey["plex-alb-1"] = AlbumDetail(
            genres: ["Synth-pop"],
            styles: ["Shoegaze"],
            studio: "Mute",
            summary: "Double studio album.",
            albumTitle: "Hurry Up, We're Dreaming",
            artistName: "M83"
        )
        let similarAlbum = Album(
            id: "plex-alb-2",
            key: "/library/metadata/plex-alb-2",
            title: "Saturdays = Youth",
            artistName: "M83",
            year: 2008,
            sourceCompositeKey: plexKey
        )
        h.plexProvider.similarAlbumsByKey["plex-alb-1"] = [similarAlbum]

        let appleAlbum = Album(
            id: "apple-alb-1",
            key: "/apple/alb-1",
            title: "Hurry Up, We're Dreaming",
            artistName: "M83",
            year: 2011,
            thumbPath: nil,
            sourceCompositeKey: appleKey
        )
        let plexAlbum = Album(
            id: "plex-alb-1",
            key: "/library/metadata/plex-alb-1",
            title: "Hurry Up, We're Dreaming",
            artistName: "M83",
            year: 2011,
            thumbPath: "/plex/cover.jpg",
            sourceCompositeKey: plexKey
        )
        let displayAlbum = DisplayAlbum(id: "merged:hurry-up", albums: [appleAlbum, plexAlbum])
        let vm = AlbumDetailViewModel(
            displayAlbum: displayAlbum,
            libraryRepository: h.repository,
            syncCoordinator: h.syncCoordinator,
            accountManager: h.accountManager,
            visibilityStore: h.visibilityStore,
            hiddenMediaStore: h.hiddenMediaStore,
            settingsManager: h.settingsManager
        )

        await vm.loadAlbumDetail()
        await vm.loadSimilarAlbums()

        XCTAssertEqual(vm.artworkAlbum.sourceCompositeKey, plexKey)
        XCTAssertEqual(vm.albumDetail?.studio, "Mute")
        XCTAssertEqual(vm.albumDetail?.summary, "Double studio album.")
        XCTAssertEqual(vm.albumDetail?.genres, ["Synth-pop"])
        XCTAssertEqual(vm.similarAlbums.map(\.id), ["plex-alb-2"])
    }

    func testDisplayModelsCascadeArtworkAndSummaryAcrossConstituents() {
        let artistWithoutArt = Artist(
            id: "a1", key: "/a1", name: "M83", summary: nil, thumbPath: nil, sourceCompositeKey: "s1")
        let artistWithFallback = Artist(
            id: "a2",
            key: "/a2",
            name: "M83",
            summary: "Bio text",
            thumbPath: nil,
            sourceCompositeKey: "s2",
            fallbackThumbPath: "/fallback"
        )
        let artistWithDirect = Artist(
            id: "a3", key: "/a3", name: "M83", summary: "Second bio", thumbPath: "/direct", sourceCompositeKey: "s3")
        let displayArtist = DisplayArtist(
            id: "merged:m83", name: "M83", artists: [artistWithoutArt, artistWithFallback, artistWithDirect])
        XCTAssertEqual(displayArtist.artworkCandidates.map(\.id), ["a3", "a2", "a1"])
        XCTAssertEqual(displayArtist.summary, "Bio text")

        let albumWithoutArt = Album(
            id: "al1", key: "/al1", title: "Album", artistName: "M83", year: nil, thumbPath: nil,
            sourceCompositeKey: "s1")
        let albumWithArt = Album(
            id: "al2", key: "/al2", title: "Album", artistName: "M83", year: 2011, thumbPath: "/alb",
            sourceCompositeKey: "s2")
        let displayAlbum = DisplayAlbum(id: "merged:album", albums: [albumWithoutArt, albumWithArt])
        XCTAssertEqual(displayAlbum.artworkAlbum.id, "al2")
        XCTAssertEqual(displayAlbum.year, 2011)

        let playlistWithoutArt = Playlist(
            id: "p1", key: "/p1", title: "Mix", summary: nil, isSmart: false, trackCount: 3, duration: 100,
            compositePath: nil, sourceCompositeKey: "s1")
        let playlistWithArt = Playlist(
            id: "p2", key: "/p2", title: "Mix", summary: "Late night", isSmart: false, trackCount: 4, duration: 120,
            compositePath: "/pl", sourceCompositeKey: "s2")
        let displayPlaylist = DisplayPlaylist(
            id: "merged:mix", title: "Mix", isSmart: false, playlists: [playlistWithoutArt, playlistWithArt])
        XCTAssertEqual(displayPlaylist.artworkPlaylist.id, "p2")
        XCTAssertEqual(displayPlaylist.compositePath, "/pl")
        XCTAssertEqual(displayPlaylist.summary, "Late night")

        let hubWithoutArt = HubItem(
            id: "h1", type: "album", title: "Album", subtitle: "M83", thumbPath: nil, year: 2011,
            sourceCompositeKey: "s1")
        let hubWithArt = HubItem(
            id: "h2", type: "album", title: "Album", subtitle: "M83", thumbPath: "/hub", year: 2011,
            sourceCompositeKey: "s2")
        let displayHub = DisplayHubItem(items: [hubWithoutArt, hubWithArt])
        XCTAssertEqual(displayHub.artworkItem.id, "h2")

        let artOnlyAlbum = Album(
            id: "al-art", key: "/al-art", title: "Album", artistName: "M83", year: 2011, thumbPath: nil,
            artPath: "/only-art", sourceCompositeKey: "s1")
        let thumbAlbum = Album(
            id: "al-thumb", key: "/al-thumb", title: "Album", artistName: "M83", year: 2011, thumbPath: "/thumb",
            sourceCompositeKey: "s2")
        XCTAssertEqual(
            DisplayAlbum(id: "merged:thumb", albums: [artOnlyAlbum, thumbAlbum]).artworkAlbum.id, "al-thumb")
    }

    func testHiddenSoleSourceAndHiddenArtistDoNotLeakBackdropOrLockScreenCandidates() async {
        let plexKey = "plex:acct:srv:lib"
        let secondaryKey = "plex:acct:srv:lib2"
        let h = makeHarness(plexKey: plexKey, secondaryKey: secondaryKey, includeAccountManager: true)
        let profile = h.visibilityStore.createProfile(name: "Hide Primary")
        h.visibilityStore.setHiddenSourceCompositeKeys([plexKey], inProfile: profile.id)
        h.visibilityStore.setActiveProfile(id: profile.id)

        h.repository.artists = [
            makeCDArtist(in: h.stack, ratingKey: "42", name: "M83", sourceKey: plexKey, artPath: "/plex/art")
        ]
        h.repository.albumsByArtistSource["\(plexKey)||42"] = [
            makeCDAlbum(
                in: h.stack, ratingKey: "alb-1", title: "Hurry Up", artistName: "M83", sourceKey: plexKey,
                thumbPath: "/alb-1")
        ]

        let hiddenLibraryBackdrop = await h.resolver.resolveArtistBackdrop(
            artistID: "42",
            artistName: "M83",
            sourceKey: plexKey
        )
        XCTAssertNil(hiddenLibraryBackdrop)

        let hiddenLibraryLockScreen = await h.resolver.resolveLockScreenArtworkCandidates(
            artistID: "42",
            artistName: "M83",
            sourceKey: plexKey,
            excludingAlbumId: nil,
            limit: 8
        )
        XCTAssertTrue(hiddenLibraryLockScreen.isEmpty)

        h.visibilityStore.setHiddenSourceCompositeKeys([], inProfile: profile.id)
        h.hiddenMediaStore.setHidden(
            true,
            identity: HiddenMediaIdentity(kind: .artist, itemID: "42", sourceCompositeKey: plexKey)
        )
        let hiddenArtistLockScreen = await h.resolver.resolveLockScreenArtworkCandidates(
            artistID: "42",
            artistName: "M83",
            sourceKey: plexKey,
            excludingAlbumId: nil,
            limit: 8
        )
        XCTAssertTrue(hiddenArtistLockScreen.isEmpty)
    }

    func testArtistDetailRanksHigherPriorityVisiblePeerAboveSingleArtistAndClearsWhenHidden() async {
        let plexKey = "plex:acct:srv:lib"
        let secondaryKey = "plex:acct:srv:lib2"
        let h = makeHarness(plexKey: plexKey, secondaryKey: secondaryKey, includeAccountManager: true)
        h.settingsManager.setMergingPreferences(
            EnsembleMergingPreferences(
                isEnabled: true,
                preferredSourceKeys: [plexKey, secondaryKey]
            ))

        h.repository.artists = [
            makeCDArtist(
                in: h.stack, ratingKey: "42", name: "M83", sourceKey: plexKey, thumbPath: "/plex/m83.jpg",
                summary: "Preferred Plex bio"),
            makeCDArtist(
                in: h.stack, ratingKey: "sec-42", name: "M83", sourceKey: secondaryKey, thumbPath: "/sec/m83.jpg",
                summary: "Secondary bio"),
        ]
        h.plexProvider.artistDetailByKey["42"] = ArtistDetail(
            genres: ["Electronic"], country: "France", similarArtists: [], styles: [], artistName: "M83")
        h.secondaryProvider.artistDetailByKey["sec-42"] = ArtistDetail(
            genres: ["Pop"], country: "USA", similarArtists: [], styles: [], artistName: "M83")

        let secondaryArtist = Artist(
            id: "sec-42", key: "/sec-42", name: "M83", summary: "Secondary bio", thumbPath: "/sec/m83.jpg",
            sourceCompositeKey: secondaryKey)
        let vm = ArtistDetailViewModel(
            artist: secondaryArtist,
            libraryRepository: h.repository,
            syncCoordinator: h.syncCoordinator,
            accountManager: h.accountManager,
            visibilityStore: h.visibilityStore,
            hiddenMediaStore: h.hiddenMediaStore,
            mergedAssetResolver: h.resolver
        )
        vm.start()
        await vm.loadArtistDetail()

        XCTAssertEqual(vm.resolvedSummary, "Preferred Plex bio")
        XCTAssertEqual(vm.artistDetail?.country, "France")
        XCTAssertEqual(vm.pooledArtworkCandidates.first?.sourceCompositeKey, plexKey)

        let profile = h.visibilityStore.createProfile(name: "Hide Primary")
        h.visibilityStore.setHiddenSourceCompositeKeys([plexKey], inProfile: profile.id)
        h.visibilityStore.setActiveProfile(id: profile.id)

        for _ in 0..<40 where vm.artistDetail?.country != "USA" {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.resolvedSummary, "Secondary bio")
        XCTAssertEqual(vm.artistDetail?.country, "USA")
        XCTAssertEqual(vm.pooledArtworkCandidates.first?.sourceCompositeKey, secondaryKey)
    }

    func testAlbumDetailReactsToHidingSoleCopyAndExactSourcePreservesProviderDetail() async {
        let plexKey = "plex:acct:srv:lib"
        let secondaryKey = "plex:acct:srv:lib2"
        let h = makeHarness(plexKey: plexKey, secondaryKey: secondaryKey, includeAccountManager: true)

        let providerDetail = AlbumDetail(
            genres: ["Electronic"],
            styles: [],
            studio: "Mute",
            summary: "Provider bio",
            albumTitle: "Hurry Up",
            artistName: "M83 (Provider)"
        )
        h.plexProvider.albumDetailByKey["alb-1"] = providerDetail

        let cachedAlbumWithoutArtist = Album(
            id: "alb-1",
            key: "/library/metadata/alb-1",
            title: "Hurry Up",
            artistName: nil,
            year: 2011,
            thumbPath: "/alb-1",
            sourceCompositeKey: plexKey
        )

        let exactVM = AlbumDetailViewModel(
            displayAlbum: .single(cachedAlbumWithoutArtist),
            libraryRepository: h.repository,
            syncCoordinator: h.syncCoordinator,
            accountManager: h.accountManager,
            visibilityStore: h.visibilityStore,
            hiddenMediaStore: h.hiddenMediaStore,
            settingsManager: h.settingsManager,
            exactSource: true
        )
        await exactVM.loadAlbumDetail()
        XCTAssertEqual(exactVM.albumDetail?.artistName, "M83 (Provider)")
        XCTAssertEqual(exactVM.albumDetail?.wikipediaURL, providerDetail.wikipediaURL)

        let catalogVM = AlbumDetailViewModel(
            displayAlbum: .single(cachedAlbumWithoutArtist),
            libraryRepository: h.repository,
            syncCoordinator: h.syncCoordinator,
            accountManager: h.accountManager,
            visibilityStore: h.visibilityStore,
            hiddenMediaStore: h.hiddenMediaStore,
            settingsManager: h.settingsManager
        )
        catalogVM.start()
        await catalogVM.loadAlbumDetail()
        XCTAssertFalse(catalogVM.isCurrentAlbumHidden)
        XCTAssertEqual(catalogVM.albumDetail?.studio, "Mute")

        let profile = h.visibilityStore.createProfile(name: "Hide Primary")
        h.visibilityStore.setHiddenSourceCompositeKeys([plexKey], inProfile: profile.id)
        h.visibilityStore.setActiveProfile(id: profile.id)

        for _ in 0..<40 where !catalogVM.isCurrentAlbumHidden {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(catalogVM.isCurrentAlbumHidden)
        XCTAssertNil(catalogVM.albumDetail)
    }
}
