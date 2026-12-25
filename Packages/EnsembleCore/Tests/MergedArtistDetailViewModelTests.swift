import CoreData
import EnsembleAPI
@testable import EnsembleCore
@testable import EnsemblePersistence
import XCTest

@MainActor
final class MergedArtistDetailViewModelTests: XCTestCase {
    private enum MockError: Error {
        case unimplemented
    }

    private final class LibraryRepositorySpy: LibraryRepositoryProtocol, @unchecked Sendable {
        var albumsByArtistSource: [String: [CDAlbum]] = [:]
        var tracksByArtistSource: [String: [CDTrack]] = [:]
        var artistsByName: [String: [CDArtist]] = [:]
        var albumFetches: [(artistRatingKey: String, sourceCompositeKey: String)] = []
        var trackFetches: [(artistRatingKey: String, sourceCompositeKey: String)] = []

        func refreshContext() async {}
        func fetchArtists() async throws -> [CDArtist] { [] }
        func fetchArtist(ratingKey: String) async throws -> CDArtist? { nil }
        func fetchAlbums() async throws -> [CDAlbum] { [] }
        func fetchAlbum(ratingKey: String) async throws -> CDAlbum? { nil }
        func fetchAlbums(forArtist artistRatingKey: String) async throws -> [CDAlbum] { [] }
        func fetchAlbums(forArtist artistRatingKey: String, sourceCompositeKey: String) async throws -> [CDAlbum] {
            albumFetches.append((artistRatingKey, sourceCompositeKey))
            return albumsByArtistSource[Self.key(artistRatingKey, sourceCompositeKey)] ?? []
        }
        func fetchTracks() async throws -> [CDTrack] { [] }
        func fetchTracks(forSource sourceCompositeKey: String) async throws -> [CDTrack] { [] }
        func fetchSiriEligibleTracks() async throws -> [CDTrack] { [] }
        func fetchTracks(forAlbum albumRatingKey: String) async throws -> [CDTrack] { [] }
        func fetchTracks(forAlbum albumRatingKey: String, sourceCompositeKey: String) async throws -> [CDTrack] { [] }
        func fetchTracks(forArtist artistRatingKey: String) async throws -> [CDTrack] { [] }
        func fetchTracks(forArtist artistRatingKey: String, sourceCompositeKey: String) async throws -> [CDTrack] {
            trackFetches.append((artistRatingKey, sourceCompositeKey))
            return tracksByArtistSource[Self.key(artistRatingKey, sourceCompositeKey)] ?? []
        }
        func fetchFavoriteTracks() async throws -> [CDTrack] { [] }
        func fetchTrack(ratingKey: String) async throws -> CDTrack? { nil }
        func fetchTrack(ratingKey: String, sourceCompositeKey: String?) async throws -> CDTrack? { nil }
        func upsertTrack(ratingKey: String, key: String, title: String, artistName: String?, albumName: String?, albumRatingKey: String?, trackNumber: Int?, discNumber: Int?, duration: Int?, thumbPath: String?, streamKey: String?, dateAdded: Date?, dateModified: Date?, lastPlayed: Date?, lastRatedAt: Date?, rating: Int?, playCount: Int?, genreNames: String?, sourceCompositeKey: String?) async throws -> CDTrack { throw MockError.unimplemented }
        func fetchGenres() async throws -> [CDGenre] { [] }
        func upsertGenre(ratingKey: String?, key: String, title: String, sourceCompositeKey: String?) async throws -> CDGenre { throw MockError.unimplemented }
        func searchTracks<Value: Sendable>(query: String, map: @escaping @Sendable ([CDTrack]) -> [Value]) async throws -> [Value] { [] }
        func searchArtists<Value: Sendable>(query: String, map: @escaping @Sendable ([CDArtist]) -> [Value]) async throws -> [Value] { [] }
        func searchAlbums<Value: Sendable>(query: String, map: @escaping @Sendable ([CDAlbum]) -> [Value]) async throws -> [Value] { [] }
        func findTracksByTitle(_ title: String, sourceCompositeKeys: Set<String>?) async throws -> [CDTrack] { [] }
        func findArtistsByName(_ name: String, sourceCompositeKeys: Set<String>?) async throws -> [CDArtist] {
            let matches = artistsByName[name.lowercased()] ?? []
            guard let sourceCompositeKeys else { return matches }
            return matches.filter { $0.sourceCompositeKey.map(sourceCompositeKeys.contains) ?? false }
        }
        func findAlbumsByTitle(_ title: String, sourceCompositeKeys: Set<String>?) async throws -> [CDAlbum] { [] }
        func fetchMusicSources() async throws -> [CDMusicSource] { [] }
        func upsertMusicSource(compositeKey: String, type: String, accountId: String, serverId: String, libraryId: String, displayName: String?, accountName: String?) async throws -> CDMusicSource { throw MockError.unimplemented }
        func updateMusicSourceSyncTimestamp(compositeKey: String) async throws {}
        func deleteAllData(forSourceCompositeKey: String) async throws {}
        func deleteAllLibraryData() async throws {}
        func removeOrphanedArtists(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int { 0 }
        func removeOrphanedAlbums(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int { 0 }
        func removeOrphanedTracks(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int { 0 }
        func fetchArtistTimestamps(forSource sourceKey: String) async throws -> [String: Date] { [:] }
        func removeOrphanedGenres(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int { 0 }
        func batchUpsertArtists(_ inputs: [ArtistUpsertInput], sourceCompositeKey: String) async throws {}
        func batchUpsertAlbums(_ inputs: [AlbumUpsertInput], sourceCompositeKey: String) async throws {}
        func batchUpsertTracks(_ inputs: [TrackUpsertInput], sourceCompositeKey: String) async throws {}
        func drainTrackReparentInfo() -> [TrackReparentInfo] { [] }

        static func key(_ artistRatingKey: String, _ sourceCompositeKey: String) -> String {
            "\(sourceCompositeKey)||\(artistRatingKey)"
        }
    }

    private final class PlaylistRepositoryMock: PlaylistRepositoryProtocol, @unchecked Sendable {
        func fetchPlaylists() async throws -> [CDPlaylist] { [] }
        func fetchPlaylists(sourceCompositeKey: String?) async throws -> [CDPlaylist] { [] }
        func fetchPlaylist(ratingKey: String) async throws -> CDPlaylist? { nil }
        func fetchPlaylist(ratingKey: String, sourceCompositeKey: String?) async throws -> CDPlaylist? { nil }
        func searchPlaylists<Value: Sendable>(query: String, map: @escaping @Sendable ([CDPlaylist]) -> [Value]) async throws -> [Value] { [] }
        func findPlaylistsByTitle(_ title: String, sourceCompositeKeys: Set<String>?) async throws -> [CDPlaylist] { [] }
        func upsertPlaylist(ratingKey: String, key: String, title: String, summary: String?, compositePath: String?, isSmart: Bool, duration: Int?, trackCount: Int?, dateAdded: Date?, dateModified: Date?, lastPlayed: Date?, sourceCompositeKey: String?) async throws -> CDPlaylist { throw MockError.unimplemented }
        func setPlaylistTracks(_ trackRatingKeys: [String], forPlaylist playlistRatingKey: String, sourceCompositeKey: String?) async throws {}
        func deletePlaylists(sourceCompositeKey: String) async throws {}
        func deletePlaylist(ratingKey: String, sourceCompositeKey: String) async throws -> Bool { false }
        func removeOrphanedPlaylists(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int { 0 }
    }

    private final class ArtworkDownloadManagerMock: ArtworkDownloadManagerProtocol, @unchecked Sendable {
        func getLocalArtworkPath(for album: CDAlbum) async throws -> String? { nil }
        func getLocalArtworkPath(for artist: CDArtist) async throws -> String? { nil }
        func getLocalArtworkPath(for playlist: CDPlaylist) async throws -> String? { nil }
        func downloadAndCacheArtwork(from url: URL, ratingKey: String, type: ArtworkType) async throws {}
        func deleteArtwork(ratingKey: String, type: ArtworkType) {}
        func deleteArtwork(forRatingKeys ratingKeys: Set<String>) {}
        func clearArtworkCache() async throws {}
        func getArtworkCacheSize() async throws -> Int64 { 0 }
    }

    private actor ArtistDetailProvider: MusicSourceConnector, MusicSourceDetailProviding {
        let sourceIdentifier: MusicSourceIdentifier
        let albums: [Album]
        let artistDetail: ArtistDetail?
        let beforeArtistAlbums: (@Sendable (Int) async throws -> Void)?
        private var artistAlbumRequests = 0

        init(
            sourceIdentifier: MusicSourceIdentifier, albums: [Album], artistDetail: ArtistDetail? = nil,
            beforeArtistAlbums: (@Sendable (Int) async throws -> Void)? = nil
        ) {
            self.sourceIdentifier = sourceIdentifier
            self.albums = albums
            self.artistDetail = artistDetail
            self.beforeArtistAlbums = beforeArtistAlbums
        }

        func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch { LibraryBatch(queryStartedAt: Date()) }

        func fetchPlaylistHeaders() async throws -> PlaylistHeaderList { PlaylistHeaderList(headers: [], inventory: nil, queryStartedAt: Date()) }
        func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { [] }
        func getArtworkURL(path: String?, size: Int) async throws -> URL? { nil }
        func getAlbumTracks(albumKey: String) async throws -> [Track] { [] }

        func getArtistAlbums(artistKey: String) async throws -> [Album] {
            artistAlbumRequests += 1
            try await beforeArtistAlbums?(artistAlbumRequests)
            return albums
        }

        func getSimilarAlbums(albumKey: String) async throws -> [Album] { albums }

        func getArtistDetail(artistKey: String) async throws -> ArtistDetail? { artistDetail }

        func getArtistTracks(artistKey: String) async throws -> [Track] { [] }

        func requestCount() -> Int {
            artistAlbumRequests
        }
    }

    private let store = CoreDataStack.inMemory()

    private var context: NSManagedObjectContext {
        store.viewContext
    }

    override func tearDown() {
        context.rollback()
        super.tearDown()
    }

    func testLoadKeepsSameNameAndSameRatingKeyArtistsSourceScoped() async throws {
        let sharedSubscriberSource = "plex:subscriber:server:3"
        let sharedFreeSource = "plex:free:server:3"
        let testLibrarySource = "plex:free:server:1"

        let artists = [
            Artist(id: "11617", key: "/library/metadata/11617", name: "AJR", sourceCompositeKey: sharedSubscriberSource),
            Artist(id: "11617", key: "/library/metadata/11617", name: "AJR", sourceCompositeKey: sharedFreeSource),
            Artist(id: "1", key: "/library/metadata/1", name: "AJR", sourceCompositeKey: testLibrarySource)
        ]
        let displayArtist = DisplayArtist.group(artists).first!
        let repository = LibraryRepositorySpy()
        repository.albumsByArtistSource[LibraryRepositorySpy.key("11617", sharedSubscriberSource)] = [
            makeAlbum(ratingKey: "200", title: "The Maybe Man", sourceCompositeKey: sharedSubscriberSource)
        ]
        repository.albumsByArtistSource[LibraryRepositorySpy.key("11617", sharedFreeSource)] = [
            makeAlbum(ratingKey: "200", title: "The Maybe Man", sourceCompositeKey: sharedFreeSource)
        ]
        repository.albumsByArtistSource[LibraryRepositorySpy.key("1", testLibrarySource)] = [
            makeAlbum(ratingKey: "2", title: "The Maybe Man", sourceCompositeKey: testLibrarySource)
        ]
        repository.tracksByArtistSource[LibraryRepositorySpy.key("11617", sharedSubscriberSource)] = [
            makeTrack(ratingKey: "7551", title: "Maybe Man", sourceCompositeKey: sharedSubscriberSource)
        ]
        repository.tracksByArtistSource[LibraryRepositorySpy.key("11617", sharedFreeSource)] = [
            makeTrack(ratingKey: "7551", title: "Maybe Man", sourceCompositeKey: sharedFreeSource)
        ]
        repository.tracksByArtistSource[LibraryRepositorySpy.key("1", testLibrarySource)] = [
            makeTrack(ratingKey: "147", title: "Maybe Man", sourceCompositeKey: testLibrarySource)
        ]

        let accountManager = makeAccountManager()
        let viewModel = MergedArtistDetailViewModel(
            displayArtist: displayArtist,
            libraryRepository: repository,
            syncCoordinator: makeSyncCoordinator(accountManager: accountManager, libraryRepository: repository),
            accountManager: accountManager
        )
        viewModel.start()

        await viewModel.load()

        XCTAssertEqual(viewModel.sourceSections.map(\.id), [
            "\(sharedSubscriberSource)||11617",
            "\(sharedFreeSource)||11617",
            "\(testLibrarySource)||1"
        ])
        XCTAssertEqual(viewModel.sourceSections.map { $0.tracks.map(\.sourceScopedID) }, [
            ["\(sharedSubscriberSource)||7551"],
            ["\(sharedFreeSource)||7551"],
            ["\(testLibrarySource)||147"]
        ])
        XCTAssertEqual(viewModel.sourceSections.map(\.sourceTitle), [
            "Music",
            "Music",
            "Music+Test"
        ])
        XCTAssertEqual(viewModel.sourceSections.map(\.sourceSubtitle), [
            "Subscriber Server · felicity@nysics.com",
            "Free Server · felicity+test@nysics.com",
            "Free Server · felicity+test@nysics.com"
        ])
        XCTAssertEqual(repository.albumFetches.map { "\($0.artistRatingKey)|\($0.sourceCompositeKey)" }, [
            "11617|\(sharedSubscriberSource)",
            "11617|\(sharedFreeSource)",
            "1|\(testLibrarySource)"
        ])
        XCTAssertEqual(repository.trackFetches.map { "\($0.artistRatingKey)|\($0.sourceCompositeKey)" }, [
            "11617|\(sharedSubscriberSource)",
            "11617|\(sharedFreeSource)",
            "1|\(testLibrarySource)"
        ])
    }

    func testFavoritedTracksStaySourceScopedForMergedArtistSections() async throws {
        let sharedSubscriberSource = "plex:subscriber:server:3"
        let sharedFreeSource = "plex:free:server:3"
        let artists = [
            Artist(id: "11617", key: "/library/metadata/11617", name: "AJR", sourceCompositeKey: sharedSubscriberSource),
            Artist(id: "11617", key: "/library/metadata/11617", name: "AJR", sourceCompositeKey: sharedFreeSource)
        ]
        let displayArtist = DisplayArtist.group(artists).first!
        let repository = LibraryRepositorySpy()
        repository.albumsByArtistSource[LibraryRepositorySpy.key("11617", sharedSubscriberSource)] = [
            makeAlbum(ratingKey: "200", title: "The Maybe Man", sourceCompositeKey: sharedSubscriberSource)
        ]
        repository.albumsByArtistSource[LibraryRepositorySpy.key("11617", sharedFreeSource)] = [
            makeAlbum(ratingKey: "200", title: "The Maybe Man", sourceCompositeKey: sharedFreeSource)
        ]
        repository.tracksByArtistSource[LibraryRepositorySpy.key("11617", sharedSubscriberSource)] = [
            makeTrack(ratingKey: "7551", title: "Maybe Man", sourceCompositeKey: sharedSubscriberSource, rating: 10),
            makeTrack(ratingKey: "7552", title: "Ordinaryish People", sourceCompositeKey: sharedSubscriberSource, rating: 6)
        ]
        repository.tracksByArtistSource[LibraryRepositorySpy.key("11617", sharedFreeSource)] = [
            makeTrack(ratingKey: "7551", title: "Maybe Man", sourceCompositeKey: sharedFreeSource, rating: 8)
        ]

        let accountManager = makeAccountManager()
        let viewModel = MergedArtistDetailViewModel(
            displayArtist: displayArtist,
            libraryRepository: repository,
            syncCoordinator: makeSyncCoordinator(accountManager: accountManager, libraryRepository: repository),
            accountManager: accountManager
        )
        viewModel.start()

        await viewModel.load()

        XCTAssertEqual(viewModel.displaySnapshot.favoritedTracks.map(\.sourceScopedID), [
            "\(sharedSubscriberSource)||7551",
            "\(sharedFreeSource)||7551"
        ])

        viewModel.filterOptions.searchText = "Ordinaryish"

        XCTAssertEqual(viewModel.displaySnapshot.filteredTracks.map(\.sourceScopedID), [
            "\(sharedSubscriberSource)||7552"
        ])
    }

    func testHidingLoadedAlbumRemovesItFromMergedArtistSnapshots() async throws {
        let source = "plex:subscriber:server:3"
        let otherSource = "plex:free:server:3"
        let artists = [
            Artist(id: "11617", key: "/library/metadata/11617", name: "Janelle Monáe", sourceCompositeKey: source),
            Artist(id: "42", key: "/library/metadata/42", name: "Janelle Monáe", sourceCompositeKey: otherSource)
        ]
        let displayArtist = DisplayArtist.group(artists).first!
        let repository = LibraryRepositorySpy()
        repository.albumsByArtistSource[LibraryRepositorySpy.key(artists[0].id, source)] = [
            makeAlbum(ratingKey: "200", title: "The ArchAndroid", sourceCompositeKey: source)
        ]
        repository.albumsByArtistSource[LibraryRepositorySpy.key(artists[1].id, otherSource)] = [
            makeAlbum(ratingKey: "300", title: "Dirty Computer", sourceCompositeKey: otherSource)
        ]
        repository.tracksByArtistSource[LibraryRepositorySpy.key(artists[0].id, source)] = [
            makeTrack(ratingKey: "201", title: "Suite II Overture", sourceCompositeKey: source)
        ]
        repository.tracksByArtistSource[LibraryRepositorySpy.key(artists[1].id, otherSource)] = [
            makeTrack(ratingKey: "301", title: "Make Me Feel", sourceCompositeKey: otherSource)
        ]
        let accountManager = makeAccountManager()
        let suiteName = "MergedArtistDetailViewModelTests.hidden.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let hiddenMediaStore = HiddenMediaStore(defaults: defaults)
        let viewModel = MergedArtistDetailViewModel(
            displayArtist: displayArtist,
            libraryRepository: repository,
            syncCoordinator: makeSyncCoordinator(accountManager: accountManager, libraryRepository: repository),
            accountManager: accountManager,
            hiddenMediaStore: hiddenMediaStore
        )
        viewModel.start()

        await viewModel.load()
        XCTAssertEqual(viewModel.filteredAlbums.map(\.id), ["200", "300"])

        hiddenMediaStore.setHidden(
            true,
            identity: HiddenMediaIdentity(kind: .album, itemID: "200", sourceCompositeKey: source)
        )
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }

        XCTAssertEqual(viewModel.filteredAlbums.map(\.sourceScopedID), ["\(otherSource)||300"])
    }

    func testArtistDetailDisplaySnapshotCachesFilteredReleaseAndFavoriteCollections() {
        var filterOptions = FilterOptions()
        filterOptions.searchText = "maybe"
        filterOptions.sortBy = AlbumSortOption.title.rawValue
        filterOptions.sortDirection = .descending

        let snapshot = ArtistDetailDisplaySnapshot(
            albums: [
                Album(id: "album", key: "/library/metadata/album", title: "Maybe Album", sourceCompositeKey: "source", releaseFormat: .album),
                Album(id: "album-2", key: "/library/metadata/album-2", title: "Maybe Better Album", sourceCompositeKey: "source", releaseFormat: .album),
                Album(id: "single", key: "/library/metadata/single", title: "Maybe Single", sourceCompositeKey: "source", releaseFormat: .single),
                Album(id: "other", key: "/library/metadata/other", title: "Other", sourceCompositeKey: "source", releaseFormat: .album)
            ],
            tracks: [
                Track(id: "1", key: "/library/metadata/1", title: "Maybe Man", duration: 180, rating: 10, genres: ["Pop"], sourceCompositeKey: "source"),
                Track(id: "2", key: "/library/metadata/2", title: "Other Song", duration: 200, rating: 6, genres: ["Rock"], sourceCompositeKey: "source")
            ],
            filterOptions: filterOptions
        )

        XCTAssertEqual(snapshot.filteredAlbums.map(\.id), ["single", "album-2", "album"])
        XCTAssertEqual(snapshot.studioAlbums.map(\.id), ["album-2", "album"])
        XCTAssertEqual(snapshot.singlesAndEPs.map(\.id), ["single"])
        XCTAssertEqual(snapshot.filteredTracks.map(\.id), ["1"])
        XCTAssertEqual(snapshot.favoritedTracks.map(\.id), ["1"])
        XCTAssertEqual(snapshot.availableGenres, ["Pop", "Rock"])
        XCTAssertEqual(snapshot.trackCount, 1)
    }

    func testAppleMusicArtistUsesProviderNameInsteadOfUnknownLibrary() async throws {
        let source = MusicSourceIdentifier.appleMusic.compositeKey
        let artist = Artist(id: "apple-artist:ajr", key: "apple-artist:ajr", name: "AJR", sourceCompositeKey: source)
        let repository = LibraryRepositorySpy()
        repository.albumsByArtistSource[LibraryRepositorySpy.key(artist.id, source)] = [
            makeAlbum(ratingKey: "apple-album", title: "The Maybe Man", sourceCompositeKey: source)
        ]
        repository.tracksByArtistSource[LibraryRepositorySpy.key(artist.id, source)] = [
            makeTrack(ratingKey: "apple-song", title: "Maybe Man", sourceCompositeKey: source)
        ]
        let accountManager = makeAccountManager()
        let viewModel = MergedArtistDetailViewModel(
            displayArtist: DisplayArtist.group([artist]).first!,
            libraryRepository: repository,
            syncCoordinator: makeSyncCoordinator(accountManager: accountManager, libraryRepository: repository),
            accountManager: accountManager
        )
        viewModel.start()

        await viewModel.load()

        XCTAssertEqual(viewModel.sourceSections.first?.sourceTitle, "Apple Music")
        XCTAssertEqual(viewModel.sourceSections.first?.sourceSubtitle, "Apple Music · This Device")
    }

    func testAppleMusicArtistUsesOnlyCachedLibraryAlbumsWhenOnline() async throws {
        let source = MusicSourceIdentifier.appleMusic
        let artist = Artist(
            id: "apple-artist:ajr",
            key: "apple-artist:ajr",
            name: "AJR",
            sourceCompositeKey: source.compositeKey
        )
        let repository = LibraryRepositorySpy()
        repository.albumsByArtistSource[LibraryRepositorySpy.key(artist.id, source.compositeKey)] = [
            makeAlbum(ratingKey: "library-album", title: "The Maybe Man", sourceCompositeKey: source.compositeKey)
        ]
        repository.tracksByArtistSource[LibraryRepositorySpy.key(artist.id, source.compositeKey)] = [
            makeTrack(ratingKey: "library-song", title: "Maybe Man", sourceCompositeKey: source.compositeKey)
        ]
        let accountManager = makeAccountManager()
        let coordinator = makeSyncCoordinator(accountManager: accountManager, libraryRepository: repository)
        let provider = ArtistDetailProvider(
            sourceIdentifier: source,
            albums: [
                Album(
                    id: "catalog-album",
                    key: "catalog-album",
                    title: "Catalog Only",
                    sourceCompositeKey: source.compositeKey
                )
            ]
        )
        coordinator.setSyncProvidersForTesting([source.compositeKey: provider])
        let viewModel = MergedArtistDetailViewModel(
            displayArtist: DisplayArtist.group([artist]).first!,
            libraryRepository: repository,
            syncCoordinator: coordinator,
            accountManager: accountManager
        )
        viewModel.start()

        await viewModel.load()

        let requestCount = await provider.requestCount()
        XCTAssertEqual(viewModel.sourceSections.flatMap(\.albums).map(\.id), ["library-album"])
        XCTAssertEqual(requestCount, 0)
    }

    func testAlbumDetailFooterRevisionTracksMetadataEditsWithUnchangedShelfIDs() async {
        let source = MusicSourceIdentifier(type: .plex, accountId: "subscriber", serverId: "server", libraryId: "3")
        let repository = LibraryRepositorySpy()
        let coordinator = makeSyncCoordinator(accountManager: makeAccountManager(), libraryRepository: repository)
        let model = AlbumDetailViewModel(
            displayAlbum: .single(
                Album(
                id: "1", key: "/1", title: "Current", artistRatingKey: "artist", sourceCompositeKey: source.compositeKey
                )),
            libraryRepository: repository,
            syncCoordinator: coordinator
        )
        func setShelf(title: String, cover: String) {
            let album = Album(
                id: "2", key: "/2", title: title, thumbPath: cover, sourceCompositeKey: source.compositeKey)
            let provider = ArtistDetailProvider(sourceIdentifier: source, albums: [album])
            coordinator.setSyncProvidersForTesting([source.compositeKey: provider])
        }

        setShelf(title: "Original", cover: "/old")
        await model.loadRelatedAlbums()
        await model.loadSimilarAlbums()
        let initial = model.footerMetadataRevision
        XCTAssertEqual(initial, 2)
        XCTAssertEqual(model.relatedAlbums.first?.title, "Original")
        XCTAssertEqual(model.similarAlbums.first?.thumbPath, "/old")

        setShelf(title: "Renamed", cover: "/old")
        await model.loadRelatedAlbums()
        XCTAssertEqual(model.footerMetadataRevision, initial + 1)
        XCTAssertEqual(model.relatedAlbums.first?.title, "Renamed")
        await model.loadRelatedAlbums()
        XCTAssertEqual(model.footerMetadataRevision, initial + 1)

        setShelf(title: "Original", cover: "/new")
        await model.loadSimilarAlbums()
        XCTAssertEqual(model.footerMetadataRevision, initial + 2)
        XCTAssertEqual(model.similarAlbums.first?.thumbPath, "/new")
        await model.loadSimilarAlbums()
        XCTAssertEqual(model.footerMetadataRevision, initial + 2)
    }

    func testPlexArtistPublishesLocalSectionsBeforeMergingRemoteAlbums() async throws {
        let source = MusicSourceIdentifier(
            type: .plex,
            accountId: "subscriber",
            serverId: "server",
            libraryId: "3"
        )
        let artist = Artist(
            id: "11617",
            key: "/library/metadata/11617",
            name: "AJR",
            sourceCompositeKey: source.compositeKey
        )
        let repository = LibraryRepositorySpy()
        repository.albumsByArtistSource[LibraryRepositorySpy.key(artist.id, source.compositeKey)] = [
            makeAlbum(ratingKey: "library-album", title: "The Maybe Man", sourceCompositeKey: source.compositeKey)
        ]
        repository.tracksByArtistSource[LibraryRepositorySpy.key(artist.id, source.compositeKey)] = [
            makeTrack(ratingKey: "library-song", title: "Maybe Man", sourceCompositeKey: source.compositeKey)
        ]
        let accountManager = makeAccountManager()
        let coordinator = makeSyncCoordinator(accountManager: accountManager, libraryRepository: repository)
        let supplementStarted = expectation(description: "Artist album supplement started")
        let (release, continuation) = AsyncStream<Void>.makeStream()
        let reloadStarted = expectation(description: "Artist album supplement restarted")
        let (failReload, reloadContinuation) = AsyncStream<Void>.makeStream()
        let provider = ArtistDetailProvider(
            sourceIdentifier: source,
            albums: [
                Album(
                    id: "remote-album",
                    key: "/library/metadata/remote-album",
                    title: "Server Supplement",
                    sourceCompositeKey: source.compositeKey
                )
            ],
            beforeArtistAlbums: { request in
                if request == 1 {
                    supplementStarted.fulfill()
                    for await _ in release {}
                } else {
                    reloadStarted.fulfill()
                    for await _ in failReload {}
                    throw URLError(.timedOut)
                }
            }
        )
        coordinator.setSyncProvidersForTesting([source.compositeKey: provider])
        let viewModel = MergedArtistDetailViewModel(
            displayArtist: DisplayArtist.group([artist]).first!,
            libraryRepository: repository,
            syncCoordinator: coordinator,
            accountManager: accountManager
        )
        viewModel.start()

        let loading = Task { await viewModel.load() }
        await fulfillment(of: [supplementStarted], timeout: 2)
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertEqual(viewModel.visibleSourceSections.flatMap(\.albums).map(\.id), ["library-album"])
        XCTAssertEqual(viewModel.visibleSourceSections.flatMap(\.tracks).map(\.id), ["library-song"])
        continuation.finish()
        await loading.value

        XCTAssertEqual(
            Set(viewModel.visibleSourceSections.flatMap(\.albums).map(\.id)), ["library-album", "remote-album"])

        let reloading = Task { await viewModel.load() }
        await fulfillment(of: [reloadStarted], timeout: 2)
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertEqual(
            Set(viewModel.visibleSourceSections.flatMap(\.albums).map(\.id)), ["library-album", "remote-album"])
        reloadContinuation.finish()
        await reloading.value
        XCTAssertEqual(
            Set(viewModel.visibleSourceSections.flatMap(\.albums).map(\.id)), ["library-album", "remote-album"])
        XCTAssertNil(viewModel.error)
    }

    func testArtistDetailAlbumCollectionsMergeReleaseMetadataAndSortDeterministically() {
        let sourceA = "plex:account:server:1"
        let sourceB = "plex:account:server:2"
        let local = [
            Album(id: "1", key: "/library/metadata/1", title: "Beta", year: 2021, sourceCompositeKey: sourceA),
            Album(id: "2", key: "/library/metadata/2", title: "Alpha", year: 2021, sourceCompositeKey: sourceA),
            Album(id: "1", key: "/library/metadata/1", title: "Beta", year: 2021, sourceCompositeKey: sourceB)
        ]
        let remote = [
            Album(id: "1", key: "/library/metadata/1", title: "Beta", year: 2021, sourceCompositeKey: sourceA, releaseFormat: .album),
            Album(id: "2", key: "/library/metadata/2", title: "Alpha", year: 2021, sourceCompositeKey: sourceA),
            Album(id: "3", key: "/library/metadata/3", title: "Gamma", year: 2023, sourceCompositeKey: sourceA)
        ]

        let merged = ArtistDetailAlbumCollections.merged(local: local, remote: remote)

        XCTAssertEqual(merged.map(\.sourceScopedID), [
            "\(sourceA)||3",
            "\(sourceA)||2",
            "\(sourceA)||1",
            "\(sourceB)||1"
        ])
        XCTAssertEqual(merged.first { $0.sourceScopedID == "\(sourceA)||1" }?.releaseFormat, .album)
        XCTAssertNil(merged.first { $0.sourceScopedID == "\(sourceA)||2" }?.releaseFormat)
    }

    func testArtistDetailSimilarArtistsExcludeHiddenLibrariesAndHiddenMedia() async throws {
        let suite = "ArtistSimilarVisibility.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let visibleSource = MusicSourceIdentifier(type: .plex, accountId: "acct", serverId: "srv", libraryId: "visible")
        let visibleSource2 = MusicSourceIdentifier(
            type: .plex, accountId: "acct", serverId: "srv", libraryId: "visible2")
        let hiddenSource = MusicSourceIdentifier(type: .plex, accountId: "acct", serverId: "srv", libraryId: "hidden")
        let visibilityStore = LibraryVisibilityStore(userDefaults: defaults)
        visibilityStore.setHiddenSourceCompositeKeys([hiddenSource.compositeKey])
        let hiddenMediaStore = HiddenMediaStore(defaults: defaults)
        hiddenMediaStore.setHidden(
            true,
            identity: HiddenMediaIdentity(
                kind: .artist, itemID: "sim-hidden-media", sourceCompositeKey: visibleSource.compositeKey))

        let makeCDArtist: (String, String, String) -> CDArtist = { id, name, src in
            let cd = CDArtist(context: self.context)
            cd.ratingKey = id
            cd.key = "/library/metadata/\(id)"
            cd.name = name
            cd.sourceCompositeKey = src
            return cd
        }

        let repository = LibraryRepositorySpy()
        repository.artistsByName["visible peer"] = [
            makeCDArtist("sim-vis", "Visible Peer", visibleSource.compositeKey),
            makeCDArtist("sim-vis-2", "Visible Peer", visibleSource2.compositeKey),
        ]
        repository.artistsByName["hidden library peer"] = [
            makeCDArtist("sim-hl", "Hidden Library Peer", hiddenSource.compositeKey)
        ]
        repository.artistsByName["hidden media peer"] = [
            makeCDArtist("sim-hidden-media", "Hidden Media Peer", visibleSource.compositeKey)
        ]

        let accountManager = AccountManager(keychain: TestKeychain())
        accountManager.addPlexAccount(
            PlexAccountConfig(
                id: "acct",
                email: "test@example.com",
                authToken: "token",
                servers: [
                    PlexServerConfig(
                        id: "srv",
                        name: "Server",
                        url: "http://127.0.0.1:32400",
                        token: "server-token",
                        libraries: [
                            PlexLibraryConfig(
                                id: "visible", key: "visible", title: "Visible", isEnabled: true, allowSync: true),
                            PlexLibraryConfig(
                                id: "visible2", key: "visible2", title: "Visible 2", isEnabled: true, allowSync: true),
                            PlexLibraryConfig(
                                id: "hidden", key: "hidden", title: "Hidden", isEnabled: true, allowSync: true),
                            PlexLibraryConfig(
                                id: "disabled", key: "disabled", title: "Disabled", isEnabled: false, allowSync: false),
                        ]
                    )
                ]
            ))
        let coordinator = makeSyncCoordinator(accountManager: accountManager, libraryRepository: repository)
        let detail = ArtistDetail(
            similarArtists: ["Visible Peer", "Hidden Library Peer", "Hidden Media Peer"]
        )
        coordinator.setSyncProvidersForTesting([
            visibleSource.compositeKey: ArtistDetailProvider(
                sourceIdentifier: visibleSource, albums: [], artistDetail: detail)
        ])

        let artist = Artist(id: "main", key: "/main", name: "Main", sourceCompositeKey: visibleSource.compositeKey)
        let viewModel = ArtistDetailViewModel(
            artist: artist,
            libraryRepository: repository,
            syncCoordinator: coordinator,
            accountManager: accountManager,
            visibilityStore: visibilityStore,
            hiddenMediaStore: hiddenMediaStore
        )
        viewModel.start()

        await viewModel.loadArtistDetail()

        XCTAssertEqual(viewModel.resolvedSimilarArtists.map(\.id), ["sim-vis", "sim-vis-2"])
        let grouped = DisplayArtist.group(viewModel.resolvedSimilarArtists, preferences: .default)
        XCTAssertEqual(grouped.count, 1)
        XCTAssertEqual(grouped[0].artists.map(\.id), ["sim-vis", "sim-vis-2"])
        XCTAssertTrue(grouped[0].id.hasPrefix("merged:"))

        hiddenMediaStore.setHidden(
            true,
            identity: HiddenMediaIdentity(
                kind: .artist, itemID: "sim-vis", sourceCompositeKey: visibleSource.compositeKey)
        )
        await waitUntil { viewModel.resolvedSimilarArtists.map(\.id) == ["sim-vis-2"] }
        XCTAssertEqual(viewModel.resolvedSimilarArtists.map(\.id), ["sim-vis-2"])

        hiddenMediaStore.setHidden(
            true,
            identity: HiddenMediaIdentity(
                kind: .artist, itemID: "sim-vis-2", sourceCompositeKey: visibleSource2.compositeKey)
        )
        await waitUntil { viewModel.resolvedSimilarArtists.isEmpty }
        XCTAssertTrue(viewModel.resolvedSimilarArtists.isEmpty)
    }

    func testMergedAlbumDetailReactsToFocusVisibilityChanges() async throws {
        let suite = "AlbumFocusVisibility.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let sourceA = MusicSourceIdentifier(type: .plex, accountId: "acct", serverId: "srv", libraryId: "a")
        let sourceB = MusicSourceIdentifier(type: .plex, accountId: "acct", serverId: "srv", libraryId: "b")
        let visibilityStore = LibraryVisibilityStore(userDefaults: defaults)
        let hiddenMediaStore = HiddenMediaStore(defaults: defaults)

        let accountManager = AccountManager(keychain: TestKeychain())
        accountManager.addPlexAccount(
            PlexAccountConfig(
                id: "acct",
                email: "test@example.com",
                authToken: "token",
                servers: [
                    PlexServerConfig(
                        id: "srv",
                        name: "Server",
                        url: "http://127.0.0.1:32400",
                        token: "server-token",
                        libraries: [
                            PlexLibraryConfig(id: "a", key: "a", title: "A", isEnabled: true, allowSync: true),
                            PlexLibraryConfig(id: "b", key: "b", title: "B", isEnabled: true, allowSync: true),
                        ]
                    )
                ]
            ))

        let albumA = Album(id: "al-a", key: "/a", title: "Album", year: 2020, sourceCompositeKey: sourceA.compositeKey)
        let albumB = Album(id: "al-b", key: "/b", title: "Album", year: 2020, sourceCompositeKey: sourceB.compositeKey)
        let trackA = Track(
            id: "t-a", key: "/ta", title: "One", trackNumber: 1, discNumber: 1, duration: 180,
            sourceCompositeKey: sourceA.compositeKey)
        let trackB = Track(
            id: "t-b", key: "/tb", title: "Two", trackNumber: 2, discNumber: 1, duration: 180,
            sourceCompositeKey: sourceB.compositeKey)

        let repository = LibraryRepositorySpy()
        let coordinator = makeSyncCoordinator(accountManager: accountManager, libraryRepository: repository)
        let viewModel = AlbumDetailViewModel(
            displayAlbum: DisplayAlbum(id: "merged:album", albums: [albumA, albumB]),
            libraryRepository: repository,
            syncCoordinator: coordinator,
            initialTracks: [trackA, trackB],
            accountManager: accountManager,
            visibilityStore: visibilityStore,
            hiddenMediaStore: hiddenMediaStore
        )
        viewModel.start()
        XCTAssertEqual(viewModel.tracks.map(\.id), ["t-a", "t-b"])

        visibilityStore.setFocusVisibleSourceCompositeKeys([sourceA.compositeKey])
        await waitUntil { viewModel.tracks.map(\.id) == ["t-a"] }
        XCTAssertEqual(viewModel.tracks.map(\.id), ["t-a"])
    }

    private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testAlbumDetailRelatedAndSimilarAlbumsExcludeHiddenMedia() async throws {
        let suite = "AlbumRelatedHidden.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let source = MusicSourceIdentifier(type: .plex, accountId: "acct", serverId: "srv", libraryId: "1")
        let hiddenMediaStore = HiddenMediaStore(defaults: defaults)
        hiddenMediaStore.setHidden(
            true,
            identity: HiddenMediaIdentity(kind: .album, itemID: "hidden-album", sourceCompositeKey: source.compositeKey)
        )

        let repository = LibraryRepositorySpy()
        repository.albumsByArtistSource[LibraryRepositorySpy.key("artist-1", source.compositeKey)] = [
            makeAlbum(ratingKey: "current", title: "Current", sourceCompositeKey: source.compositeKey),
            makeAlbum(ratingKey: "visible-album", title: "Visible", sourceCompositeKey: source.compositeKey),
            makeAlbum(ratingKey: "hidden-album", title: "Hidden", sourceCompositeKey: source.compositeKey),
        ]

        let accountManager = makeAccountManager()
        let coordinator = makeSyncCoordinator(accountManager: accountManager, libraryRepository: repository)
        coordinator.setSyncProvidersForTesting([
            source.compositeKey: ArtistDetailProvider(
                sourceIdentifier: source,
                albums: [
                    Album(id: "visible-album", key: "/v", title: "Visible", sourceCompositeKey: source.compositeKey),
                    Album(id: "hidden-album", key: "/h", title: "Hidden", sourceCompositeKey: source.compositeKey),
                ]
            )
        ])

        let currentAlbum = Album(
            id: "current", key: "/c", title: "Current", artistRatingKey: "artist-1",
            sourceCompositeKey: source.compositeKey
        )
        let viewModel = AlbumDetailViewModel(
            displayAlbum: .single(currentAlbum),
            libraryRepository: repository,
            syncCoordinator: coordinator,
            hiddenMediaStore: hiddenMediaStore
        )

        await viewModel.loadRelatedAlbums()
        await viewModel.loadSimilarAlbums()

        XCTAssertEqual(viewModel.relatedAlbums.map(\.id), ["visible-album"])
        XCTAssertEqual(viewModel.similarAlbums.map(\.id), ["visible-album"])
    }

    private func makeAlbum(ratingKey: String, title: String, sourceCompositeKey: String) -> CDAlbum {
        let album = CDAlbum(context: context)
        album.ratingKey = ratingKey
        album.key = "/library/metadata/\(ratingKey)"
        album.title = title
        album.artistName = "AJR"
        album.trackCount = 1
        album.sourceCompositeKey = sourceCompositeKey
        return album
    }

    private func makeTrack(
        ratingKey: String,
        title: String,
        sourceCompositeKey: String,
        rating: Int16 = 0
    ) -> CDTrack {
        let track = CDTrack(context: context)
        track.ratingKey = ratingKey
        track.key = "/library/metadata/\(ratingKey)"
        track.title = title
        track.artistName = "AJR"
        track.albumName = "The Maybe Man"
        track.duration = 180_000
        track.rating = rating
        track.sourceCompositeKey = sourceCompositeKey
        return track
    }

    private func makeAccountManager() -> AccountManager {
        let manager = AccountManager(keychain: TestKeychain())
        manager.addPlexAccount(PlexAccountConfig(
            id: "subscriber",
            email: "felicity@nysics.com",
            authToken: "subscriber-token",
            servers: [
                PlexServerConfig(
                    id: "server",
                    name: "Subscriber Server",
                    url: "http://127.0.0.1:32400",
                    token: "server-token",
                    libraries: [
                        PlexLibraryConfig(id: "3", key: "3", title: "Music", isEnabled: true, allowSync: true)
                    ]
                )
            ]
        ))
        manager.addPlexAccount(PlexAccountConfig(
            id: "free",
            email: "felicity+test@nysics.com",
            authToken: "free-token",
            servers: [
                PlexServerConfig(
                    id: "server",
                    name: "Free Server",
                    url: "http://127.0.0.1:32400",
                    token: "server-token",
                    libraries: [
                        PlexLibraryConfig(id: "3", key: "3", title: "Music", isEnabled: true, allowSync: true),
                        PlexLibraryConfig(id: "1", key: "1", title: "Music+Test", isEnabled: true, allowSync: true)
                    ]
                )
            ]
        ))
        return manager
    }

    private func makeSyncCoordinator(
        accountManager: AccountManager,
        libraryRepository: LibraryRepositoryProtocol
    ) -> SyncCoordinator {
        let networkMonitor = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 1_000,
            monitorQueue: DispatchQueue(label: "test.merged-artist.network"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        let serverHealthChecker = ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitor)
        return SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: libraryRepository,
            playlistRepository: PlaylistRepositoryMock(),
            artworkDownloadManager: ArtworkDownloadManagerMock(),
            networkMonitor: networkMonitor,
            serverHealthChecker: serverHealthChecker
        )
    }
}
