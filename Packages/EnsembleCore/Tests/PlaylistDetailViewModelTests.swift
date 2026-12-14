import Observation
import XCTest
@testable import EnsembleCore
import Combine
import EnsembleAPI
import EnsembleCloud
import CoreData
import EnsemblePersistence

@MainActor
final class PlaylistDetailViewModelTests: XCTestCase {

    private final class MockLibraryRepository: LibraryRepositoryProtocol, @unchecked Sendable {
        var favoriteTracks: [CDTrack] = []
        var albumTracks: [String: [CDTrack]] = [:]
        var sourceTracks: [String: [CDTrack]] = [:]
        var candidateRead: CandidateReadGate?
        var refreshedFavoriteTracks: [CDTrack]?
        var refreshContextCallCount = 0

        func refreshContext() async {
            refreshContextCallCount += 1
            if let refreshedFavoriteTracks {
                favoriteTracks = refreshedFavoriteTracks
            }
        }
        func fetchArtists() async throws -> [CDArtist] { [] }
        func fetchArtist(ratingKey: String) async throws -> CDArtist? { nil }
        func fetchAlbums() async throws -> [CDAlbum] { [] }
        func fetchAlbum(ratingKey: String) async throws -> CDAlbum? { nil }
        func fetchAlbums(forArtist artistRatingKey: String) async throws -> [CDAlbum] { [] }
        func fetchTracks() async throws -> [CDTrack] { [] }
        func fetchTracks(forSource sourceCompositeKey: String) async throws -> [CDTrack] {
            let tracks = sourceTracks[sourceCompositeKey] ?? []
            try await candidateRead?.holdFirstRead()
            return tracks
        }
        func fetchSiriEligibleTracks() async throws -> [CDTrack] { [] }
        func fetchTracks(forAlbum albumRatingKey: String) async throws -> [CDTrack] { [] }
        func fetchTracks(forAlbum albumRatingKey: String, sourceCompositeKey: String) async throws -> [CDTrack] { albumTracks["\(sourceCompositeKey)|\(albumRatingKey)"] ?? [] }
        func fetchTracks(forArtist artistRatingKey: String) async throws -> [CDTrack] { [] }
        func fetchTracks(forArtist artistRatingKey: String, sourceCompositeKey: String) async throws -> [CDTrack] { [] }
        func fetchFavoriteTracks() async throws -> [CDTrack] {
            let tracks = favoriteTracks
            try await candidateRead?.holdFirstRead()
            return tracks
        }
        func fetchTrack(ratingKey: String) async throws -> CDTrack? { nil }
        func fetchTrack(ratingKey: String, sourceCompositeKey: String?) async throws -> CDTrack? { nil }
        func upsertTrack(ratingKey: String, key: String, title: String, artistName: String?, albumName: String?, albumRatingKey: String?, trackNumber: Int?, discNumber: Int?, duration: Int?, thumbPath: String?, streamKey: String?, dateAdded: Date?, dateModified: Date?, lastPlayed: Date?, lastRatedAt: Date?, rating: Int?, playCount: Int?, genreNames: String?, sourceCompositeKey: String?) async throws -> CDTrack { throw MockError.unimplemented }
        func fetchGenres() async throws -> [CDGenre] { [] }
        func upsertGenre(ratingKey: String?, key: String, title: String, sourceCompositeKey: String?) async throws -> CDGenre { throw MockError.unimplemented }
        func searchTracks<Value: Sendable>(query: String, map: @escaping @Sendable ([CDTrack]) -> [Value]) async throws -> [Value] { [] }
        func searchArtists<Value: Sendable>(query: String, map: @escaping @Sendable ([CDArtist]) -> [Value]) async throws -> [Value] { [] }
        func searchAlbums<Value: Sendable>(query: String, map: @escaping @Sendable ([CDAlbum]) -> [Value]) async throws -> [Value] { [] }
        func findTracksByTitle(_ title: String, sourceCompositeKeys: Set<String>?) async throws -> [CDTrack] { [] }
        func findArtistsByName(_ name: String, sourceCompositeKeys: Set<String>?) async throws -> [CDArtist] { [] }
        func findAlbumsByTitle(_ title: String, sourceCompositeKeys: Set<String>?) async throws -> [CDAlbum] { [] }
        func fetchMusicSources() async throws -> [CDMusicSource] { [] }
        func upsertMusicSource(compositeKey: String, type: String, accountId: String, serverId: String, libraryId: String, displayName: String?, accountName: String?) async throws -> CDMusicSource { throw MockError.unimplemented }
        func updateMusicSourceSyncTimestamp(compositeKey: String) async throws {}
        func deleteAllData(forSourceCompositeKey: String) async throws {}
        func deleteAllLibraryData() async throws {}
        func removeOrphanedArtists(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int { 0 }
        func removeOrphanedAlbums(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int { 0 }
        func removeOrphanedTracks(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int { 0 }
        func removeOrphanedGenres(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int { 0 }
        func fetchArtistTimestamps(forSource sourceKey: String) async throws -> [String: Date] { [:] }
        func batchUpsertArtists(_ inputs: [ArtistUpsertInput], sourceCompositeKey: String) async throws {}
        func batchUpsertAlbums(_ inputs: [AlbumUpsertInput], sourceCompositeKey: String) async throws {}
        func batchUpsertTracks(_ inputs: [TrackUpsertInput], sourceCompositeKey: String) async throws {}
        func drainTrackReparentInfo() -> [TrackReparentInfo] { [] }
    }

    private actor CandidateReadGate {
        let fails: Bool
        private var entered = false
        private var read: CheckedContinuation<Void, Never>?
        private var start: CheckedContinuation<Void, Never>?

        init(fails: Bool) { self.fails = fails }

        func holdFirstRead() async throws {
            guard !entered else { return }
            entered = true
            start?.resume()
            start = nil
            await withCheckedContinuation { read = $0 }
            if fails { throw MockError.unimplemented }
        }

        func waitForRead() async {
            if !entered {
                await withCheckedContinuation { start = $0 }
            }
        }

        func release() {
            read?.resume()
            read = nil
        }
    }

    private final class MockPlaylistRepository: PlaylistRepositoryProtocol, @unchecked Sendable {
        var playlists: [String: CDPlaylist] = [:]
        var fetchPlaylistCallCount = 0
        var fetchPlaylistsCallCount = 0
        var fetchPlaylistBodiesCallCount = 0

        func fetchPlaylists() async throws -> [CDPlaylist] {
            fetchPlaylistsCallCount += 1
            return Array(playlists.values)
        }

        func fetchPlaylists(sourceCompositeKey: String?) async throws -> [CDPlaylist] {
            fetchPlaylistsCallCount += 1
            guard let sourceCompositeKey else { return Array(playlists.values) }
            return playlists.values.filter { $0.sourceCompositeKey == sourceCompositeKey }
        }

        func fetchPlaylist(ratingKey: String) async throws -> CDPlaylist? {
            playlists[ratingKey]
        }

        func fetchPlaylist(ratingKey: String, sourceCompositeKey: String?) async throws -> CDPlaylist? {
            fetchPlaylistCallCount += 1
            return playlists[playlistKey(ratingKey: ratingKey, sourceCompositeKey: sourceCompositeKey)] ?? playlists[ratingKey]
        }

        func fetchPlaylistBodies(forReferences references: [SourceScopedArtworkReference]) async throws -> [String: CDPlaylist] {
            fetchPlaylistBodiesCallCount += 1
            var result: [String: CDPlaylist] = [:]
            result.reserveCapacity(references.count)
            for reference in references {
                let key = playlistKey(ratingKey: reference.ratingKey, sourceCompositeKey: reference.sourceCompositeKey)
                if let playlist = playlists[key] {
                    result[reference.lookupKey] = playlist
                }
            }
            return result
        }

        func searchPlaylists<Value: Sendable>(query: String, map: @escaping @Sendable ([CDPlaylist]) -> [Value]) async throws -> [Value] { [] }
        func findPlaylistsByTitle(_ title: String, sourceCompositeKeys: Set<String>?) async throws -> [CDPlaylist] { [] }
        func upsertPlaylist(ratingKey: String, key: String, title: String, summary: String?, compositePath: String?, isSmart: Bool, duration: Int?, trackCount: Int?, dateAdded: Date?, dateModified: Date?, lastPlayed: Date?, sourceCompositeKey: String?) async throws -> CDPlaylist { throw MockError.unimplemented }
        func setPlaylistTracks(_ trackRatingKeys: [String], forPlaylist playlistRatingKey: String, sourceCompositeKey: String?) async throws {}
        func deletePlaylists(sourceCompositeKey: String) async throws {}
        func deletePlaylist(ratingKey: String, sourceCompositeKey: String) async throws -> Bool { false }
        func removeOrphanedPlaylists(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int { 0 }

        func playlistKey(ratingKey: String, sourceCompositeKey: String?) -> String {
            "\(sourceCompositeKey ?? "")|\(ratingKey)"
        }
    }

    private final class MockPendingMutationRepository: PendingMutationRepositoryProtocol, @unchecked Sendable {
        func fetchPendingMutations() async throws -> [CDPendingMutation] { [] }
        func fetchAllMutations() async throws -> [CDPendingMutation] { [] }
        func enqueueMutation(id: String, type: CDPendingMutation.MutationType, payload: Data, sourceCompositeKey: String?) async throws {}
        func incrementRetryCount(id: String) async throws {}
        func markFailed(id: String) async throws {}
        func resetToRetry(id: String) async throws {}
        func deleteMutation(id: String) async throws {}
        func deleteAllMutations() async throws {}
        func countPendingMutations() async throws -> Int { 0 }
    }

    private final class RecordingPendingMutationRepository: PendingMutationRepositoryProtocol, @unchecked Sendable {
        var pending: [CDPendingMutation]
        var enqueueError: Error?
        private(set) var deletedIDs: [String] = []
        private(set) var enqueued: [(type: CDPendingMutation.MutationType, sourceCompositeKey: String?)] = []

        init(pending: [CDPendingMutation]) {
            self.pending = pending
        }

        func fetchPendingMutations() async throws -> [CDPendingMutation] { pending }
        func fetchAllMutations() async throws -> [CDPendingMutation] { pending }

        func enqueueMutation(
            id _: String,
            type: CDPendingMutation.MutationType,
            payload _: Data,
            sourceCompositeKey: String?
        ) async throws {
            if let enqueueError { throw enqueueError }
            enqueued.append((type: type, sourceCompositeKey: sourceCompositeKey))
        }

        func incrementRetryCount(id _: String) async throws {}
        func markFailed(id _: String) async throws {}
        func resetToRetry(id _: String) async throws {}

        func deleteMutation(id: String) async throws {
            deletedIDs.append(id)
            pending.removeAll { $0.id == Optional(id) }
        }

        func deleteAllMutations() async throws {
            pending.removeAll()
        }

        func countPendingMutations() async throws -> Int { pending.count }
    }

    private actor RecordingPlaylistProvider: MusicSourceConnector, MusicSourcePlaylistMutating, MusicSourceCollectionRatingMutating {
        enum Event: Equatable {
            case create(title: String, trackIDs: [String])
            case add(playlistID: String, trackIDs: [String])
            case rename(playlistID: String, title: String)
            case delete(playlistID: String)
            case replace(playlistID: String, trackIDs: [String])
            case edit(playlistID: String, originalItemIDs: [String?], editedItemIDs: [String?])
            case rateCollection(ratingKey: String, rating: Int?)
        }

        nonisolated let sourceIdentifier: MusicSourceIdentifier
        private var events: [Event] = []
        private var mutationError: Error?

        func setMutationError(_ error: Error?) { mutationError = error }

        init(accountID: String, serverID: String, libraryID: String) {
            sourceIdentifier = MusicSourceIdentifier(
                type: .plex,
                accountId: accountID,
                serverId: serverID,
                libraryId: libraryID
            )
        }

        func eventsSnapshot() -> [Event] { events }

        func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch { LibraryBatch(queryStartedAt: Date()) }

        func fetchPlaylistHeaders() async throws -> PlaylistHeaderList { PlaylistHeaderList(headers: [], inventory: nil, queryStartedAt: Date()) }
        func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { [] }
        func getArtworkURL(path: String?, size: Int) async throws -> URL? { nil }

        func createPlaylist(title: String, tracks: [Track]) async throws -> Playlist? {
            if let mutationError { throw mutationError }
            events.append(.create(title: title, trackIDs: tracks.map(\.id)))
            return nil
        }

        func addTracks(_ tracks: [Track], to playlistID: String) async throws -> Int {
            events.append(.add(playlistID: playlistID, trackIDs: tracks.map(\.id)))
            return tracks.count
        }

        func renamePlaylist(_ playlistID: String, title: String) async throws {
            if let mutationError { throw mutationError }
            events.append(.rename(playlistID: playlistID, title: title))
        }

        func deletePlaylist(_ playlistID: String) async throws {
            if let mutationError { throw mutationError }
            events.append(.delete(playlistID: playlistID))
        }

        func replacePlaylistContents(_ playlistID: String, tracks: [Track]) async throws {
            events.append(.replace(playlistID: playlistID, trackIDs: tracks.map(\.id)))
        }

        func editPlaylistItems(
            _ playlistID: String,
            originalItems: [PlaylistItem],
            editedItems: [PlaylistItem]
        ) async throws {
            guard originalItems.allSatisfy({ $0.playlistItemID != nil }),
                  editedItems.allSatisfy({ $0.playlistItemID != nil }) else {
                throw PlaylistMutationError.incompletePlaylistContents
            }
            events.append(.edit(
                playlistID: playlistID,
                originalItemIDs: originalItems.map(\.playlistItemID),
                editedItemIDs: editedItems.map(\.playlistItemID)
            ))
        }

        func rateCollection(ratingKey: String, rating: Int?) async throws {
            if let mutationError { throw mutationError }
            events.append(.rateCollection(ratingKey: ratingKey, rating: rating))
        }
    }

    private actor RecordingRatingProvider: MusicSourceConnector, MusicSourceRatingMutating {
        struct Invocation: Sendable {
            let track: Track
            let rating: Int?
        }

        nonisolated let sourceIdentifier: MusicSourceIdentifier
        private let effects: MusicSourceRatingMutationEffects
        private var invocation: Invocation?

        init(
            sourceIdentifier: MusicSourceIdentifier,
            effects: MusicSourceRatingMutationEffects
        ) {
            self.sourceIdentifier = sourceIdentifier
            self.effects = effects
        }

        func invocationSnapshot() -> Invocation? { invocation }

        func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch { LibraryBatch(queryStartedAt: Date()) }

        func fetchPlaylistHeaders() async throws -> PlaylistHeaderList { PlaylistHeaderList(headers: [], inventory: nil, queryStartedAt: Date()) }
        func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { [] }
        func getArtworkURL(path: String?, size: Int) async throws -> URL? { nil }

        func rateTrack(
            _ track: Track,
            rating: Int?
        ) async throws -> MusicSourceRatingMutationEffects {
            invocation = Invocation(track: track, rating: rating)
            return effects
        }
    }

    private enum MockError: Error {
        case unimplemented
    }

    private func makeSyncCoordinator(
        providers: [MusicSourceConnector]? = nil
    ) -> SyncCoordinator {
        let accountManager = AccountManager(keychain: TestKeychain())
        accountManager.addPlexAccount(
            PlexAccountConfig(
                id: "account-1",
                displayTitle: "tester",
                authToken: "auth",
                servers: [
                    PlexServerConfig(
                        id: "server-1",
                        name: "Server",
                        url: "https://example.com",
                        token: "token",
                        libraries: [
                            PlexLibraryConfig(id: "lib-1", key: "lib-1", title: "Music", isEnabled: true)
                        ]
                    )
                ]
            )
        )
        accountManager.addPlexAccount(
            PlexAccountConfig(
                id: "account-2",
                displayTitle: "tester-2",
                authToken: "auth-2",
                servers: [
                    PlexServerConfig(
                        id: "server-2",
                        name: "Server 2",
                        url: "https://example-two.com",
                        token: "token-2",
                        libraries: [
                            PlexLibraryConfig(id: "lib-2", key: "lib-2", title: "Music", isEnabled: true)
                        ]
                    )
                ]
            )
        )

        let networkMonitor = makeOnlineNetworkMonitor()
        let networkMonitorRef = networkMonitor
        let coordinator = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: MockLibraryRepository(),
            playlistRepository: MockPlaylistRepository(),
            artworkDownloadManager: EmptyArtworkDownloadManager(),
            networkMonitor: networkMonitorRef,
            serverHealthChecker: ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitorRef)
        )
        if let providers {
            coordinator.setSyncProvidersForTesting(
                Dictionary(uniqueKeysWithValues: providers.map {
                    ($0.sourceIdentifier.compositeKey, $0)
                })
            )
        } else {
            coordinator.refreshProviders()
        }
        return coordinator
    }

    private func makeRecordingPlaylistProvider(
        accountID: String = "account-1",
        serverID: String = "server-1",
        libraryID: String = "1"
    ) -> RecordingPlaylistProvider {
        RecordingPlaylistProvider(
            accountID: accountID,
            serverID: serverID,
            libraryID: libraryID
        )
    }

    private func makeOnlineNetworkMonitor() -> NetworkMonitor {
        let monitor = NetworkMonitor(defaults: .isolated())
        monitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        return monitor
    }

    private func makeMutationCoordinator(syncCoordinator: SyncCoordinator) -> MutationCoordinator {
        let nm = makeOnlineNetworkMonitor()
        return MutationCoordinator(
            repository: MockPendingMutationRepository(),
            coreDataStack: .inMemory(),
            toastCenter: ToastCenter(),
            networkMonitor: nm,
            syncCoordinator: syncCoordinator
        )
    }

    private func makePlaylist(
        id: String = "playlist-1",
        title: String? = nil,
        isSmart: Bool = false,
        sourceCompositeKey: String = "plex:account-1:server-1",
        actionCapabilities: PlaylistActionCapabilities? = nil
    ) -> Playlist {
        Playlist(
            id: id,
            key: "/playlists/\(id)",
            title: title ?? (isSmart ? "Smart" : "Regular"),
            summary: nil,
            isSmart: isSmart,
            trackCount: 2,
            duration: 200,
            compositePath: nil,
            dateAdded: nil,
            dateModified: nil,
            lastPlayed: nil,
            sourceCompositeKey: sourceCompositeKey,
            actionCapabilities: actionCapabilities
        )
    }

    private func makePlaylistAccount(libraryEnabled: Bool, includesSecondLibrary: Bool = false) -> PlexAccountConfig {
        var libraries = [PlexLibraryConfig(id: "lib-1", key: "lib-1", title: "Music", isEnabled: libraryEnabled)]
        if includesSecondLibrary {
            libraries.append(PlexLibraryConfig(id: "lib-2", key: "lib-2", title: "Other", isEnabled: true))
        }
        return PlexAccountConfig(
            id: "account-1",
            email: "user@example.com",
            plexUsername: "felicity",
            displayTitle: "Felicity",
            authToken: "token",
            servers: [
                PlexServerConfig(
                    id: "server-1",
                    name: "Server One",
                    url: "https://server.example.com",
                    connections: [
                        PlexConnectionConfig(uri: "https://server.example.com", local: false, relay: false, protocol: "https")
                    ],
                    token: "server-token",
                    platform: "Linux",
                    libraries: libraries
                )
            ]
        )
    }

    private func makeTrack(
        id: String,
        duration: TimeInterval = 100,
        sourceCompositeKey: String = "plex:account-1:server-1:lib-1"
    ) -> Track {
        Track(
            id: id,
            key: "/library/metadata/\(id)",
            title: id,
            duration: duration,
            sourceCompositeKey: sourceCompositeKey
        )
    }

    private func makePlaylistItem(_ track: Track, itemID: String) -> PlaylistItem {
        PlaylistItem(
            id: itemID,
            playlistItemID: itemID,
            track: track
        )
    }

    private func makeCachedFavoriteTrack(
        id: String,
        title: String,
        context: NSManagedObjectContext
    ) -> CDTrack {
        let cdTrack = NSEntityDescription.insertNewObject(
            forEntityName: "CDTrack",
            into: context
        ) as! CDTrack
        cdTrack.ratingKey = id
        cdTrack.key = "/library/metadata/\(id)"
        cdTrack.title = title
        cdTrack.artistName = "Artist"
        cdTrack.albumName = "Album"
        cdTrack.duration = 100_000
        cdTrack.rating = 10
        cdTrack.lastRatedAt = Date()
        cdTrack.sourceCompositeKey = "plex:account-1:server-1:lib-1"
        return cdTrack
    }

    private func makeCachedPlaylist(
        _ playlist: Playlist,
        tracks: [Track],
        serverTrackCount: Int? = nil,
        includesPlaylistItemIDs: Bool = false,
        context: NSManagedObjectContext
    ) -> CDPlaylist {
        let cdPlaylist = NSEntityDescription.insertNewObject(
            forEntityName: "CDPlaylist",
            into: context
        ) as! CDPlaylist
        cdPlaylist.ratingKey = playlist.id
        cdPlaylist.key = playlist.key
        cdPlaylist.title = playlist.title
        cdPlaylist.summary = playlist.summary
        cdPlaylist.compositePath = playlist.compositePath
        cdPlaylist.isSmart = playlist.isSmart
        cdPlaylist.duration = Int64(playlist.duration * 1000)
        cdPlaylist.trackCount = Int32(serverTrackCount ?? tracks.count)
        cdPlaylist.dateAdded = playlist.dateAdded
        cdPlaylist.dateModified = playlist.dateModified
        cdPlaylist.lastPlayed = playlist.lastPlayed
        cdPlaylist.sourceCompositeKey = playlist.sourceCompositeKey

        let playlistTracks = tracks.enumerated().map { index, track in
            let cdTrack = NSEntityDescription.insertNewObject(
                forEntityName: "CDTrack",
                into: context
            ) as! CDTrack
            cdTrack.ratingKey = track.id
            cdTrack.key = track.key
            cdTrack.title = track.title
            cdTrack.artistName = track.artistName
            cdTrack.albumName = track.albumName
            cdTrack.trackNumber = Int32(track.trackNumber)
            cdTrack.discNumber = Int32(track.discNumber)
            cdTrack.duration = Int64(track.duration * 1000)
            cdTrack.rating = Int16(track.rating)
            cdTrack.playCount = Int32(track.playCount)
            cdTrack.sourceCompositeKey = track.sourceCompositeKey

            let playlistTrack = NSEntityDescription.insertNewObject(
                forEntityName: "CDPlaylistTrack",
                into: context
            ) as! CDPlaylistTrack
            playlistTrack.order = Int32(index)
            if includesPlaylistItemIDs {
                playlistTrack.playlistItemID = "item-\(playlist.id)-\(index)"
            }
            playlistTrack.playlist = cdPlaylist
            playlistTrack.track = cdTrack
            return playlistTrack
        }
        cdPlaylist.playlistTracks = NSSet(array: playlistTracks)
        return cdPlaylist
    }

    private func waitForPlaylistIDs(
        viewModel: PlaylistViewModel,
        expectedIDs: [String]
    ) async throws {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if viewModel.playlists.map(\.id) == expectedIDs {
                return
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertEqual(viewModel.playlists.map(\.id), expectedIDs)
    }

    private func makePendingPlaylistAddMutation(
        id: String,
        playlistRatingKey: String,
        playlistSourceCompositeKey: String,
        context: NSManagedObjectContext
    ) throws -> CDPendingMutation {
        let mutation = CDPendingMutation(context: context)
        mutation.id = id
        mutation.type = CDPendingMutation.MutationType.playlistAdd.rawValue
        mutation.status = CDPendingMutation.MutationStatus.pending.rawValue
        mutation.createdAt = Date()
        mutation.payload = try JSONEncoder().encode(
            PlaylistMutationPayload(
                playlistRatingKey: playlistRatingKey,
                playlistSourceCompositeKey: playlistSourceCompositeKey,
                trackReferences: [
                    OfflineTrackReference(
                        trackRatingKey: "track-1",
                        trackSourceCompositeKey: "\(playlistSourceCompositeKey):lib-1"
                    )
                ]
            )
        )
        mutation.sourceCompositeKey = playlistSourceCompositeKey
        return mutation
    }

    func testBackgroundPlaylistReadKeepsDuplicateMembershipsAroundUnavailableTrack() async throws {
        let stack = CoreDataStack.inMemory()
        let playlist = makePlaylist()
        let track = makeTrack(id: "repeat")
        let row = makeCachedPlaylist(
            playlist, tracks: [track, makeTrack(id: "missing"), makeTrack(id: "last")],
            includesPlaylistItemIDs: true, context: stack.viewContext
        )
        let memberships = row.playlistItemsArray
        memberships[1].trackRatingKey = "missing"
        memberships[1].track = nil
        memberships[2].track = memberships[0].track
        try stack.viewContext.save()
        let sync = makeSyncCoordinator()
        let model = PlaylistDetailViewModel(
            playlist: playlist, playlistRepository: PlaylistRepository(coreDataStack: stack),
            syncCoordinator: sync, mutationCoordinator: makeMutationCoordinator(syncCoordinator: sync)
        )
        await model.loadTracks()
        XCTAssertEqual(model.tracks.map(\.id), ["repeat", "missing", "repeat"])
        XCTAssertEqual(model.tracks.map(\.isLibraryAvailable), [true, false, true])
        XCTAssertTrue(model.hasUnavailableTracks)
        XCTAssertEqual(Set(model.filteredRowIDs ?? []).count, 3)
    }

    func testDeletePlaylistSuccessReturnsTrue() async {
        let provider = makeRecordingPlaylistProvider()
        let syncCoordinator = makeSyncCoordinator(providers: [provider])
        syncCoordinator.refreshServerPlaylistsHandlerForTesting = { _ in }

        let playlist = makePlaylist()

        let viewModel = PlaylistDetailViewModel(
            playlist: playlist,
            playlistRepository: MockPlaylistRepository(),
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator)
        )

        viewModel.start()

        let didDelete = await viewModel.deletePlaylist()
        XCTAssertTrue(didDelete)
        XCTAssertNil(viewModel.error)
        let events = await provider.eventsSnapshot()
        XCTAssertEqual(events, [.delete(playlistID: "playlist-1")])
    }

    func testDeletePlaylistFailureSetsErrorAndReturnsFalse() async {
        let syncCoordinator = makeSyncCoordinator()
        let smartPlaylist = makePlaylist(isSmart: true)

        let viewModel = PlaylistDetailViewModel(
            playlist: smartPlaylist,
            playlistRepository: MockPlaylistRepository(),
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator)
        )

        viewModel.start()

        let didDelete = await viewModel.deletePlaylist()
        XCTAssertFalse(didDelete)
        XCTAssertEqual(viewModel.error, PlaylistMutationError.smartPlaylistReadOnly.localizedDescription)
    }

    func testOfflinePlaylistDeletePurgesPendingMutationsForMatchingSourceOnly() async throws {
        let syncCoordinator = makeSyncCoordinator()
        syncCoordinator.networkMonitor.injectNetworkStateForTesting(.offline, debounced: false)
        await syncCoordinator.handleAppWillEnterForeground()

        let context = CoreDataStack.inMemory().viewContext
        let matchingMutation = try makePendingPlaylistAddMutation(
            id: "matching",
            playlistRatingKey: "playlist-1",
            playlistSourceCompositeKey: "plex:account-1:server-1",
            context: context
        )
        let otherSourceMutation = try makePendingPlaylistAddMutation(
            id: "other-source",
            playlistRatingKey: "playlist-1",
            playlistSourceCompositeKey: "plex:account-2:server-2",
            context: context
        )
        let repository = RecordingPendingMutationRepository(
            pending: [matchingMutation, otherSourceMutation]
        )
        let mutationCoordinator = MutationCoordinator(
            repository: repository,
            coreDataStack: .inMemory(),
            toastCenter: ToastCenter(),
            networkMonitor: syncCoordinator.networkMonitor,
            syncCoordinator: syncCoordinator
        )

        let outcome = try await mutationCoordinator.deletePlaylist(
            makePlaylist(id: "playlist-1", sourceCompositeKey: "plex:account-1:server-1")
        )

        XCTAssertEqual(outcome, .queued)
        XCTAssertEqual(repository.deletedIDs, ["matching"])
        XCTAssertEqual(repository.pending.map(\.id), ["other-source"])
        XCTAssertEqual(repository.enqueued.map(\.type), [.playlistDelete])
        XCTAssertEqual(repository.enqueued.map(\.sourceCompositeKey), ["plex:account-1:server-1"])
    }

    func testPlaylistViewModelPreservesVisiblePlaylistsWhenReloadTemporarilyEmpty() async {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        let playlist = makePlaylist(id: "playlist-a", title: "Road")
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey
        )] = makeCachedPlaylist(playlist, tracks: [], context: context)

        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter()
        )

        viewModel.start()

        await viewModel.loadPlaylists()
        XCTAssertEqual(viewModel.playlists.map(\.id), ["playlist-a"])

        playlistRepository.playlists.removeAll()
        await viewModel.loadPlaylists()

        XCTAssertEqual(viewModel.playlists.map(\.id), ["playlist-a"])
        XCTAssertNil(viewModel.error)
    }

    /// Launch sequence: the sidebar loads playlists without starting the view model, the user
    /// toggles Merging > Playlists, and only later does the Playlists screen call `start()`.
    func testPlaylistMergeToggleBeforeStartRegroupsOnceStarted() async throws {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let suite = "PlaylistMergeToggleBeforeStart-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        settings.setMergingPreferences(EnsembleMergingPreferences(isEnabled: true))

        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        for sourceKey in ["plex:account-1:server-1", "plex:account-1:server-2"] {
            let playlist = makePlaylist(id: "focus", title: "focus", sourceCompositeKey: sourceKey)
            playlistRepository.playlists[playlistRepository.playlistKey(
                ratingKey: playlist.id,
                sourceCompositeKey: sourceKey
            )] = makeCachedPlaylist(playlist, tracks: [], context: context)
        }
        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            settingsManager: settings,
            observesExternalChanges: false
        )
        await viewModel.loadPlaylists()
        try await waitForDisplayCount(1, in: viewModel)

        settings.updateMergingPreferences { $0.mergePlaylists = false }
        viewModel.start()

        try await waitForDisplayCount(2, in: viewModel)
        XCTAssertFalse(viewModel.isMergeEnabled)
    }

    private func waitForDisplayCount(_ count: Int, in viewModel: PlaylistViewModel) async throws {
        for _ in 0..<100 where viewModel.displayPlaylists.count != count {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(viewModel.displayPlaylists.count, count)
    }

    func testPlaylistViewModelPersistentSeedFiltersAuthoritativeAppleButPreservesUnresolvedPlex() async throws {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let syncCoordinator = makeSyncCoordinator()
        let coreDataStack = CoreDataStack.inMemory()
        let playlistRepository = PlaylistRepository(coreDataStack: coreDataStack)
        let accountManager = AccountManager(keychain: TestKeychain())
        #if os(iOS)
        let wasAppleMusicEnabled = accountManager.isAppleMusicEnabled
        accountManager.setAppleMusicEnabled(false)
        defer { accountManager.setAppleMusicEnabled(wasAppleMusicEnabled) }
        #endif

        let applePlaylist = makePlaylist(
            id: "apple",
            title: "Apple",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        let plexPlaylist = makePlaylist(
            id: "plex",
            title: "Plex",
            sourceCompositeKey: "plex:account-1:server-1"
        )
        _ = makeCachedPlaylist(applePlaylist, tracks: [], context: coreDataStack.viewContext)
        _ = makeCachedPlaylist(plexPlaylist, tracks: [], context: coreDataStack.viewContext)

        try coreDataStack.viewContext.save()
        let unfilteredViewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            observesExternalChanges: false
        )

        unfilteredViewModel.start()
        await unfilteredViewModel.loadPlaylistsIfNeeded()
        XCTAssertEqual(unfilteredViewModel.playlists.map(\.id).sorted(), ["apple", "plex"])

        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            accountManager: accountManager,
            observesExternalChanges: false
        )

        viewModel.start()
        await viewModel.loadPlaylistsIfNeeded()

        XCTAssertFalse(accountManager.sourceConfigurationSnapshot.isAuthoritative)
        XCTAssertEqual(accountManager.sourceConfigurationSnapshot.authoritativeSourceTypes, [.appleMusic])
        XCTAssertEqual(viewModel.playlists.map(\.id), ["plex"])

        accountManager.loadAccounts()
        let settledEmptyViewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            accountManager: accountManager,
            observesExternalChanges: false
        )
        settledEmptyViewModel.start()
        XCTAssertEqual(settledEmptyViewModel.playlists.map(\.id), ["plex"])
    }

    func testPlaylistViewModelSourceAuthorityChangeHidesUnconfiguredPlexWithoutManualReload() async throws {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let accountManager = AccountManager(keychain: TestKeychain())
        let context = CoreDataStack.inMemory().viewContext
        let enabledPlaylist = makePlaylist(
            id: "enabled",
            title: "Enabled",
            sourceCompositeKey: "plex:account-1:server-1"
        )
        let unconfiguredPlaylist = makePlaylist(
            id: "unconfigured",
            title: "Unconfigured",
            sourceCompositeKey: "plex:account-1:server-2"
        )
        for playlist in [enabledPlaylist, unconfiguredPlaylist] {
            playlistRepository.playlists[playlistRepository.playlistKey(
                ratingKey: playlist.id,
                sourceCompositeKey: playlist.sourceCompositeKey
            )] = makeCachedPlaylist(playlist, tracks: [], context: context)
        }

        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            accountManager: accountManager
        )

        viewModel.start()

        await viewModel.loadPlaylists()
        XCTAssertEqual(viewModel.playlists.map(\.id).sorted(), ["enabled", "unconfigured"])

        accountManager.addPlexAccount(makePlaylistAccount(libraryEnabled: true))

        try await waitForPlaylistIDs(viewModel: viewModel, expectedIDs: ["enabled"])
    }

    func testPlaylistViewModelPreservesLastGoodForAuthoritativeEmptyCredentialSnapshot() async {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        let playlist = makePlaylist(id: "playlist-a", title: "Road")
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey
        )] = makeCachedPlaylist(playlist, tracks: [], context: context)

        let firstViewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter()
        )

        firstViewModel.start()
        await firstViewModel.loadPlaylists()
        playlistRepository.playlists.removeAll()

        let accountManager = AccountManager(keychain: TestKeychain())
        #if os(iOS)
        let wasAppleMusicEnabled = accountManager.isAppleMusicEnabled
        accountManager.setAppleMusicEnabled(false)
        defer { accountManager.setAppleMusicEnabled(wasAppleMusicEnabled) }
        #endif
        accountManager.loadAccounts()
        let secondViewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            accountManager: accountManager
        )
        secondViewModel.start()

        XCTAssertTrue(accountManager.sourceConfigurationSnapshot.isAuthoritative)
        XCTAssertFalse(accountManager.sourceConfigurationSnapshot.hasAnySources)
        XCTAssertEqual(secondViewModel.playlists.map(\.id), ["playlist-a"])

        await secondViewModel.loadPlaylists()

        XCTAssertEqual(secondViewModel.playlists.map(\.id), ["playlist-a"])
        XCTAssertTrue(secondViewModel.isShowingStaleSnapshot)
    }

    func testPlaylistViewModelCanOptOutOfExternalReloads() async throws {
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            observesExternalChanges: false
        )
        viewModel.start()

        syncCoordinator.emit(.playlistsRefreshed(serverSourceKey: "plex:account-1:server-1"))
        try await Task.sleep(for: .milliseconds(600))

        XCTAssertEqual(playlistRepository.fetchPlaylistsCallCount, 0)
        _ = viewModel
    }

    func testPlaylistViewModelLoadsOnlyOnceForRepeatedAppearances() async {
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            observesExternalChanges: false
        )
        viewModel.start()

        await viewModel.loadPlaylistsIfNeeded()
        await viewModel.loadPlaylistsIfNeeded()

        XCTAssertEqual(playlistRepository.fetchPlaylistsCallCount, 1)
    }

    func testPlaylistViewModelClearsVisiblePlaylistsAfterLibraryDataClearNotification() async throws {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let accountManager = AccountManager(keychain: TestKeychain())
        accountManager.addPlexAccount(makePlaylistAccount(libraryEnabled: true))
        let context = CoreDataStack.inMemory().viewContext
        let playlist = makePlaylist(id: "playlist-a", title: "Road", sourceCompositeKey: "plex:account-1:server-1")
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey
        )] = makeCachedPlaylist(playlist, tracks: [], context: context)
        let libraryChanges = LibraryChanges()

        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            accountManager: accountManager,
            libraryChanges: libraryChanges
        )

        viewModel.start()

        await viewModel.loadPlaylists()
        XCTAssertEqual(viewModel.playlists.map(\.id), ["playlist-a"])

        playlistRepository.playlists.removeAll()
        await viewModel.loadPlaylists()
        XCTAssertEqual(viewModel.playlists.map(\.id), ["playlist-a"])

        libraryChanges.send(.libraryDataCleared)
        try await waitForPlaylistIDs(viewModel: viewModel, expectedIDs: [])

        XCTAssertTrue(viewModel.displayPlaylists.isEmpty)
        XCTAssertFalse(viewModel.isShowingStaleSnapshot)
    }

    #if DEBUG
    func testSharedPlaylistDropsLateResolutionAcrossRevisionAccountAndDisappearance() async throws {
        enum Change: CaseIterable { case revision, account, disappearance }
        for change in Change.allCases {
            try await withSharedPlaylist { model, cloud, repository, _, _, _, _, _ in
                let gate = CandidateReadGate(fails: change == .account)
                repository.candidateRead = gate
                let appearance = Task { await model.appeared() }
                await gate.waitForRead()
                let read = await model.service.playlist(id: model.playlistID)
                let saved = try XCTUnwrap(read)

                switch change {
                case .revision:
                    let item = try XCTUnwrap(saved.snapshot.items.first)
                    _ = try await model.service.remove([item.recordName], from: model.playlistID, generation: saved.generation)
                case .account:
                    await cloud.switchUser("other")
                    await model.service.refresh(.account)
                case .disappearance:
                    model.disappeared()
                }
                // Let the old read complete before asking for a new presentation.
                XCTAssertNil(model.generation, "Partial publication during \(change)")
                XCTAssertTrue(model.items.isEmpty, "Partial publication during \(change)")
                await gate.release()
                await appearance.value

                XCTAssertTrue(model.items.isEmpty, "Late rows published during \(change)")
                XCTAssertEqual(model.generation, change == .revision ? saved.generation : nil, "\(change)")
            }
        }
    }

    func testSharedPlaylistPlaybackRechoosesWithCurrentSourcesAndRows() async throws {
        try await withSharedPlaylist { model, cloud, repository, account, visibility, changes, _, _ in
            await model.appeared()
            let preferred = "plex:account-1:server-1:lib-1"
            let fallback = "plex:account-1:server-1:lib-2"
            let selected = try XCTUnwrap(model.tracks.first)
            XCTAssertEqual(selected.sourceCompositeKey, preferred)
            let request = try XCTUnwrap(model.playbackRequest(for: selected))

            func assertChoice(_ expected: String?, _ reason: String) async {
                var chosen: String?
                await model.withFreshPlayback(request, onUnavailable: { _, _ in }) { tracks, _, index in
                    chosen = tracks[index].sourceCompositeKey
                }?.value
                XCTAssertEqual(chosen, expected, reason)
            }

            await assertChoice(preferred, "Before queue replacement")
            visibility.setFocusVisibleSourceCompositeKeys([fallback])
            await assertChoice(fallback, "Focus changed while queue replacement was pending")
            visibility.setFocusVisibleSourceCompositeKeys(nil)
            account.updatePlexAccount(makePlaylistAccount(libraryEnabled: false, includesSecondLibrary: true))
            await assertChoice(fallback, "Preferred library disabled")
            account.updatePlexAccount(makePlaylistAccount(libraryEnabled: true, includesSecondLibrary: true))
            await model.loadTracks()

            let savedPreferredRows = repository.sourceTracks.removeValue(forKey: preferred)
            changes.send(.downloadsChanged)
            await model.loadTracks()
            XCTAssertEqual(model.tracks.first?.sourceCompositeKey, fallback, "Downloads must invalidate cached candidates")
            repository.sourceTracks[preferred] = savedPreferredRows

            repository.sourceTracks = [:]
            await assertChoice(nil, "Library rows cleared before the completion notification")
            changes.send(.libraryDataCleared)
            await cloud.switchUser("other")
            await assertChoice(nil, "Request belongs to the previous iCloud account")
        }
    }

    func testSharedPlaylistMenuTracksMatchThePagePlayPath() async throws {
        let titles = ["Song", "Missing", "Song"]
        try await withSharedPlaylist(titles: titles) { model, _, _, _, _, changes, _, context in
            await model.appeared()
            XCTAssertEqual(model.tracks.map(\.title), titles)
            var pageTracks: [Track] = []
            let request = try XCTUnwrap(model.playbackRequest(for: nil))
            await model.withFreshPlayback(request, onUnavailable: { _, _ in }) { tracks, _, _ in
                pageTracks = tracks
            }?.value

            let menuTracks = await context.playableTracks(
                of: model.playlistID, service: model.service, preferences: .default, libraryChanges: changes
            )
            XCTAssertEqual(pageTracks.map(\.title), ["Song", "Song"])
            XCTAssertEqual(menuTracks, pageTracks)
        }
    }

    /// Add to Playlist from a Shared Playlist: another Shared Playlist gets every saved song as it is, in order, even
    /// one this device has no copy of; source playlists get this device's copies only.
    func testSharedPlaylistCopiesItsSavedSongsToAnotherSharedPlaylist() async throws {
        try await withSharedPlaylist(titles: ["Song", "Missing"]) { model, cloud, _, _, _, changes, _, context in
            let songs = await context.songsForAdding(
                of: model.playlistID, service: model.service, preferences: .default, libraryChanges: changes
            )
            XCTAssertEqual(songs.tracks.map(\.title), ["Song"])

            let target = await cloud.seed(user: "test", title: "Copy", items: [])
            await model.service.refresh(.listOpened)
            let generation = try XCTUnwrap(model.service.generation)
            let stack = CoreDataStack.inMemory()
                let network = NetworkMonitor(defaults: .isolated())
            let accounts = AccountManager(keychain: TestKeychain())
            let mutations = MutationCoordinator(
                repository: PendingMutationRepository(coreDataStack: stack), coreDataStack: stack, toastCenter: ToastCenter(),
                networkMonitor: network, syncCoordinator: SyncCoordinator(
                    accountManager: accounts, libraryRepository: EmptyLibraryRepository(),
                    playlistRepository: EmptyPlaylistRepository(), artworkDownloadManager: EmptyArtworkDownloadManager(),
                    networkMonitor: network, serverHealthChecker: ServerHealthChecker(accountManager: accounts, networkMonitor: network)
                )
            )
            let added = await mutations.addToCloudPlaylist(
                items: CloudPlaylistItem.copies(of: songs.items), id: target, title: "Copy",
                service: model.service, generation: generation
            )
            XCTAssertTrue(added)
            let read = await model.service.playlist(id: target)
            let copied = try XCTUnwrap(read).snapshot.items.map(\.value)
            XCTAssertEqual(copied.map(\.title), ["Song", "Missing"])
            XCTAssertEqual(copied.map(\.album), songs.items.map(\.album))
        }
    }

    /// The recent-playlist shortcut: today's saved targets still decode, a Shared Playlist becomes the target for
    /// any server's songs, resolves with its current name, and is not offered when gone or offline.
    func testRecentSharedPlaylistTargetDecodesOldValuesResolvesAndIsDroppedWhenGone() async throws {
        let saved = try JSONDecoder().decode(
            [String: LastPlaylistTarget].self,
            from: Data(#"{"plex:a":{"id":"42","title":"Mix","sourceCompositeKey":"plex:a"}}"#.utf8)
        )
        XCTAssertEqual(saved["plex:a"]?.title, "Mix")
        XCTAssertNil(saved["plex:a"]?.cloudPlaylistID)
        XCTAssertNil(LastPlaylistTarget(id: "42", title: "Mix", sourceCompositeKey: nil).cloudPlaylistID)

        try await withSharedPlaylist { model, _, _, _, _, _, _, _ in
            let id = model.playlistID
            let syncCoordinator = makeSyncCoordinator()
            let server = makePlaylist(id: "server", title: "Server")
            syncCoordinator.rememberLastPlaylistTarget(server)
            syncCoordinator.rememberLastPlaylistTarget(Playlist(id: id.playlistRowID, key: Playlist.cloudPlaylistKey, title: "Old name"))
            let target = try XCTUnwrap(syncCoordinator.lastPlaylistTarget(forServerSourceKey: server.sourceCompositeKey))
            XCTAssertEqual(target.cloudPlaylistID, id)
            // The server's own target stays underneath, for when the Shared one can't take songs.
            XCTAssertEqual(syncCoordinator.lastServerPlaylistTarget(forServerSourceKey: server.sourceCompositeKey)?.id, "server")

            let resolved = NowPlayingViewModel.currentSharedTarget(target, service: model.service, isOffline: false)
            XCTAssertEqual(resolved?.cloudPlaylistID, id)
            XCTAssertEqual(resolved?.title, "Shared")
            XCTAssertNil(NowPlayingViewModel.currentSharedTarget(target, service: model.service, isOffline: true))
            let gone = LastPlaylistTarget(id: UUID().uuidString, title: "Gone", sourceCompositeKey: nil)
            XCTAssertNil(NowPlayingViewModel.currentSharedTarget(gone, service: model.service, isOffline: false))
            syncCoordinator.rememberLastPlaylistTarget(server) // Leave no Shared target in the shared defaults.
        }
    }

    /// Undo after removing a Shared Playlist song puts the same saved song back with its original date, in its place.
    func testUndoPutsARemovedSharedSongBackInItsPlace() async throws {
        try await withSharedPlaylist(titles: ["A", "B", "C"]) { model, _, _, _, _, _, _, _ in
            let id = model.playlistID
            let generation = try XCTUnwrap(model.service.generation)
            let read = await model.service.playlist(id: id)
            let before = try XCTUnwrap(read).snapshot.items
            let removed = before[1]
            let stack = CoreDataStack.inMemory()
                let network = NetworkMonitor(defaults: .isolated())
            let accounts = AccountManager(keychain: TestKeychain())
            let mutations = MutationCoordinator(
                repository: PendingMutationRepository(coreDataStack: stack), coreDataStack: stack, toastCenter: ToastCenter(),
                networkMonitor: network, syncCoordinator: SyncCoordinator(
                    accountManager: accounts, libraryRepository: EmptyLibraryRepository(),
                    playlistRepository: EmptyPlaylistRepository(), artworkDownloadManager: EmptyArtworkDownloadManager(),
                    networkMonitor: network, serverHealthChecker: ServerHealthChecker(accountManager: accounts, networkMonitor: network)
                )
            )
            let didRemove = await mutations.removeFromCloudPlaylist(
                recordName: removed.recordName, trackTitle: "B", id: id, service: model.service, generation: generation
            )
            XCTAssertTrue(didRemove)
            let didRestore = await mutations.undoCloudRemoval(
                removed.value, trackTitle: "B", id: id, service: model.service, generation: generation
            )
            XCTAssertTrue(didRestore)

            let reread = await model.service.playlist(id: id)
            let after = try XCTUnwrap(reread).snapshot.items.map(\.value)
            XCTAssertEqual(after.map(\.title), ["A", "B", "C"])
            XCTAssertEqual(after[1].addedAt, removed.value.addedAt)

            // A song that is already back is not added a second time.
            _ = await mutations.undoCloudRemoval(
                removed.value, trackTitle: "B", id: id, service: model.service, generation: generation
            )
            let again = await model.service.playlist(id: id)
            XCTAssertEqual(try XCTUnwrap(again).snapshot.items.count, 3)
        }
    }

    func testSharedPlaylistPinResolvesUnmergedAndAnUnknownOneStaysSaved() async throws {
        try await withSharedPlaylist { model, _, _, account, visibility, _, _, _ in
            let sourceKey = "plex:account-1:server-1:lib-1"
            let playlists = PlaylistRepository(coreDataStack: CoreDataStack.inMemory())
            _ = try await playlists.upsertPlaylist(PlaylistUpsertInput(
                ratingKey: "regular", key: "/playlists/regular", title: "Shared", summary: nil, compositePath: nil,
                isSmart: false, duration: nil, trackCount: 0, dateAdded: nil, dateModified: nil, lastPlayed: nil
            ), sourceCompositeKey: sourceKey)
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = SettingsManager(defaults: defaults)
            settings.setMergingPreferences(EnsembleMergingPreferences(isEnabled: true, mergePlaylists: true))

            let sharedID = model.playlistID.playlistRowID
            let pins = [
                PinnedItem(id: "regular", sourceCompositeKey: sourceKey, type: .playlist, title: "Shared"),
                PinnedItem(id: sharedID, sourceCompositeKey: "", type: .playlist, title: "Old title"),
                PinnedItem(id: UUID().uuidString, sourceCompositeKey: "", type: .playlist, title: "Not listed")
            ]
            let manager = PinManager()
            let previous = manager.pinnedItems
            manager.applyRemotePins(pins)
            defer { manager.applyRemotePins(previous) }
            let pinned = PinnedViewModel(
                pinManager: manager, libraryRepository: EmptyLibraryRepository(), playlistRepository: playlists,
                accountManager: account, visibilityStore: visibility, settingsManager: settings,
                cloudPlaylistService: model.service
            )
            await pinned.loadPinnedItems()

            XCTAssertEqual(pinned.resolvedPins.map(\.id), [pins[0].sourceScopedID, sharedID])
            guard case let .playlist(shared, _)? = pinned.resolvedPins.last else { return XCTFail("No Shared Playlist pin") }
            XCTAssertEqual(shared.cloudPlaylistID, model.playlistID)
            XCTAssertEqual(shared.title, "Shared")
            XCTAssertEqual(manager.pinnedItems, pins)
        }
    }

    private func withSharedPlaylist(
        titles: [String] = ["Song"],
        _ body: (
            CloudPlaylistDetailViewModel, CloudPlaylistMemoryCloud, MockLibraryRepository,
            AccountManager, LibraryVisibilityStore, LibraryChanges, CloudPlaylistStore, CloudPlaylistResolverContext
        ) async throws -> Void
    ) async throws {
        let name = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let syncSettings = SyncSettingsManager()
        let previousSyncSetting = syncSettings.isMasterSyncEnabled
        syncSettings.isMasterSyncEnabled = true
        defer {
            syncSettings.isMasterSyncEnabled = previousSyncSetting
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        let cloud = CloudPlaylistMemoryCloud(user: "test")
        let store = cloud.makeStore(directory: folder, isSyncAllowed: { true })
        let service = CloudPlaylistService(store: store, syncSettings: syncSettings)
        let id = await cloud.seed(user: "test", title: "Shared", items: titles.enumerated().map { index, title in
            CloudPlaylistItem(
                addedAt: Date(timeIntervalSinceReferenceDate: TimeInterval(index)), title: title, artist: "Artist",
                album: "Album", trackNumber: 1, discNumber: 1, durationMs: 100_000
            )
        })
        await service.refresh(.launch)

        let account = AccountManager(keychain: TestKeychain())
        account.addPlexAccount(makePlaylistAccount(libraryEnabled: true, includesSecondLibrary: true))
        let stack = CoreDataStack.inMemory()
        let repository = MockLibraryRepository()
        for (index, source) in account.enabledSources().enumerated() {
            let row = makeCachedFavoriteTrack(id: String(index), title: "Song", context: stack.viewContext)
            row.sourceCompositeKey = source.compositeKey
            row.trackNumber = 1
            row.discNumber = 1
            repository.sourceTracks[source.compositeKey] = [row]
        }
        let visibility = LibraryVisibilityStore(userDefaults: defaults)
        let settings = SettingsManager(defaults: defaults)
        let network = makeOnlineNetworkMonitor()
        let changes = LibraryChanges()
        let availability = TrackAvailabilityResolver(
            networkMonitor: network,
            serverHealthChecker: ServerHealthChecker(accountManager: account, networkMonitor: network)
        )
        let context = CloudPlaylistResolverContext(
            accountManager: account, visibilityStore: visibility,
            libraryRepository: repository, availabilityResolver: availability,
            lookups: CloudPlaylistLookups(store: .init(defaults: defaults))
        )
        let model = CloudPlaylistDetailViewModel(
            playlistID: id, service: service,
            context: context, accountManager: account, visibilityStore: visibility,
            settingsManager: settings, availabilityResolver: availability, libraryChanges: changes
        )
        defer { model.disappeared() }
        try await body(model, cloud, repository, account, visibility, changes, store, context)
    }

    func testPlaylistViewModelKeepsSharedPlaylistsAfterLibraryDataClearNotification() async throws {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let syncSettings = SyncSettingsManager()
        let previousSyncSetting = syncSettings.isMasterSyncEnabled
        syncSettings.isMasterSyncEnabled = true
        defer { syncSettings.isMasterSyncEnabled = previousSyncSetting }
        let cloud = CloudPlaylistMemoryCloud(user: "test")
        let store = cloud.makeStore(directory: folder, isSyncAllowed: { true })
        let service = CloudPlaylistService(store: store, syncSettings: syncSettings)
        await cloud.seed(user: "test", title: "Shared", items: [])
        await service.refresh(.launch)

        let syncCoordinator = makeSyncCoordinator()
        let repository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        let playlist = makePlaylist(id: "playlist-a", sourceCompositeKey: "plex:account-1:server-1")
        repository.playlists[repository.playlistKey(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey
        )] = makeCachedPlaylist(playlist, tracks: [], context: context)
        let libraryChanges = LibraryChanges()
        let viewModel = PlaylistViewModel(
            playlistRepository: repository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            libraryChanges: libraryChanges,
            cloudPlaylistService: service
        )
        viewModel.start()
        await viewModel.loadPlaylists()
        XCTAssertEqual(viewModel.playlists.map(\.id), [playlist.id])
        let sharedID = try XCTUnwrap(viewModel.sortedDisplayPlaylists.compactMap(\.cloudPlaylistID).first)

        repository.playlists.removeAll()
        libraryChanges.send(.libraryDataCleared)
        try await waitForPlaylistIDs(viewModel: viewModel, expectedIDs: [])
        XCTAssertEqual(viewModel.sortedDisplayPlaylists.map(\.cloudPlaylistID), [sharedID])
        XCTAssertEqual(viewModel.displayPlaylists.map(\.cloudPlaylistID), [sharedID])
    }
    #endif

    func testPlaylistViewModelReloadsAfterSourceCleanupCompletion() async throws {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let accountManager = AccountManager(keychain: TestKeychain())
        accountManager.addPlexAccount(makePlaylistAccount(libraryEnabled: true))
        let context = CoreDataStack.inMemory().viewContext
        let playlist = makePlaylist(
            id: "playlist-a",
            title: "Road",
            sourceCompositeKey: "plex:account-1:server-1"
        )
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey
        )] = makeCachedPlaylist(playlist, tracks: [], context: context)
        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            accountManager: accountManager
        )
        viewModel.start()
        await viewModel.loadPlaylists()
        XCTAssertEqual(viewModel.playlists.map(\.id), ["playlist-a"])
        accountManager.updatePlexAccount(makePlaylistAccount(libraryEnabled: false))
        try await waitForPlaylistIDs(viewModel: viewModel, expectedIDs: [])
        let reloadCountBeforeCleanup = viewModel.sourceCleanupReloadCountForTesting

        playlistRepository.playlists.removeAll()
        syncCoordinator.emit(.sourceCleanedUp(sourceKey: "plex:account-1:server-1:music"))

        let deadline = Date().addingTimeInterval(2)
        while viewModel.sourceCleanupReloadCountForTesting == reloadCountBeforeCleanup,
              Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertGreaterThan(viewModel.sourceCleanupReloadCountForTesting, reloadCountBeforeCleanup)
        XCTAssertTrue(viewModel.displayPlaylists.isEmpty)
        XCTAssertFalse(viewModel.isShowingStaleSnapshot)
    }

    func testBatchCreationKeepsSuccessfulPlaceholderAndRollsBackFailedSource() async {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let provider = makeRecordingPlaylistProvider()
        let syncCoordinator = makeSyncCoordinator(providers: [provider])
        syncCoordinator.refreshServerPlaylistsHandlerForTesting = { _ in }
        let repository = MockPlaylistRepository()
        let viewModel = PlaylistViewModel(
            playlistRepository: repository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            observesExternalChanges: false
        )
        viewModel.start()
        let successfulSource = "plex:account-1:server-1"
        let failedSource = "plex:account-2:server-2"

        let result = await viewModel.createPlaylists(
            title: "Batch Audit",
            serverSourceKeys: [successfulSource, failedSource]
        )

        XCTAssertEqual(result.succeededCount, 1)
        XCTAssertEqual(result.failedSourceKeys, [failedSource])
        XCTAssertEqual(result.resultToast.style, .warning)
        XCTAssertNil(result.resultToast.action)
        XCTAssertEqual(viewModel.playlists.map(\.sourceCompositeKey), [successfulSource])
        XCTAssertTrue(viewModel.playlists.allSatisfy(viewModel.isPlaylistPendingCreation))

        let materialized = makePlaylist(id: "created", title: "Batch Audit", sourceCompositeKey: successfulSource)
        let stack = CoreDataStack.inMemory()
        repository.playlists[repository.playlistKey(ratingKey: materialized.id, sourceCompositeKey: successfulSource)] =
            makeCachedPlaylist(materialized, tracks: [], context: stack.viewContext)
        await viewModel.loadPlaylists()

        XCTAssertEqual(viewModel.playlists.map(\.id), ["created"])
        XCTAssertFalse(viewModel.playlists.contains(where: viewModel.isPlaylistPendingCreation))
    }

    func testPlaylistViewModelKeepsCompletedDeleteHiddenWhenCacheReloadIsStale() async {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let provider = makeRecordingPlaylistProvider()
        let syncCoordinator = makeSyncCoordinator(providers: [provider])
        syncCoordinator.refreshServerPlaylistsHandlerForTesting = { _ in }
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        let deletedPlaylist = makePlaylist(id: "playlist-a", title: "Audit")
        let sameIDApplePlaylist = makePlaylist(
            id: deletedPlaylist.id,
            title: "Apple Audit",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        let remainingPlaylist = makePlaylist(id: "playlist-b", title: "Road")
        for playlist in [deletedPlaylist, sameIDApplePlaylist] {
            playlistRepository.playlists[playlistRepository.playlistKey(
                ratingKey: playlist.id,
                sourceCompositeKey: playlist.sourceCompositeKey
            )] = makeCachedPlaylist(playlist, tracks: [], context: context)
        }
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: remainingPlaylist.id,
            sourceCompositeKey: remainingPlaylist.sourceCompositeKey
        )] = makeCachedPlaylist(remainingPlaylist, tracks: [], context: context)

        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter()
        )

        viewModel.start()

        await viewModel.loadPlaylists()
        XCTAssertEqual(
            Set(viewModel.playlists.map(\.sourceScopedID)),
            [deletedPlaylist.sourceScopedID, sameIDApplePlaylist.sourceScopedID, remainingPlaylist.sourceScopedID]
        )

        let didDelete = await viewModel.deletePlaylist(deletedPlaylist)

        XCTAssertTrue(didDelete)
        XCTAssertEqual(
            Set(viewModel.playlists.map(\.sourceScopedID)),
            [sameIDApplePlaylist.sourceScopedID, remainingPlaylist.sourceScopedID]
        )

        await viewModel.loadPlaylists()

        XCTAssertEqual(
            Set(viewModel.playlists.map(\.sourceScopedID)),
            [sameIDApplePlaylist.sourceScopedID, remainingPlaylist.sourceScopedID]
        )
        let events = await provider.eventsSnapshot()
        XCTAssertEqual(events, [.delete(playlistID: "playlist-a")])
    }

    func testPlaylistViewModelOptimisticRenameUsesSourceScopedIdentity() async {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        let plexPlaylist = makePlaylist(
            id: "shared-id",
            title: "Plex Road",
            sourceCompositeKey: "plex:account-1:server-1"
        )
        let applePlaylist = makePlaylist(
            id: "shared-id",
            title: "Apple Road",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        let plexCached = makeCachedPlaylist(plexPlaylist, tracks: [], context: context)
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: plexPlaylist.id,
            sourceCompositeKey: plexPlaylist.sourceCompositeKey
        )] = plexCached
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: applePlaylist.id,
            sourceCompositeKey: applePlaylist.sourceCompositeKey
        )] = makeCachedPlaylist(applePlaylist, tracks: [], context: context)
        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter()
        )
        viewModel.start()

        await viewModel.loadPlaylists()
        viewModel.applyOptimisticRename(for: plexPlaylist, newTitle: "Plex Renamed")
        viewModel.applyOptimisticRename(for: applePlaylist, newTitle: "Apple Renamed")
        plexCached.title = "Plex Renamed"

        await viewModel.awaitRenamedPlaylistMaterialization(
            forPlaylistIdentity: plexPlaylist.sourceScopedID,
            expectedTitle: "Plex Renamed"
        )

        let titles = Dictionary(uniqueKeysWithValues: viewModel.playlists.map { ($0.sourceScopedID, $0.title) })
        XCTAssertEqual(titles[plexPlaylist.sourceScopedID], "Plex Renamed")
        XCTAssertEqual(titles[applePlaylist.sourceScopedID], "Apple Renamed")
    }

    func testPlaylistViewModelClearsVisiblePlaylistsWhenAllLibrariesAreDisabled() async throws {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let accountManager = AccountManager(keychain: TestKeychain())
        accountManager.addPlexAccount(makePlaylistAccount(libraryEnabled: true))
        let context = CoreDataStack.inMemory().viewContext
        let playlist = makePlaylist(id: "playlist-a", title: "Road", sourceCompositeKey: "plex:account-1:server-1")
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey
        )] = makeCachedPlaylist(playlist, tracks: [], context: context)

        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            accountManager: accountManager
        )

        viewModel.start()

        await viewModel.loadPlaylists()
        XCTAssertEqual(viewModel.playlists.map(\.id), ["playlist-a"])

        accountManager.updatePlexAccount(makePlaylistAccount(libraryEnabled: false))
        try await waitForPlaylistIDs(viewModel: viewModel, expectedIDs: [])

        XCTAssertTrue(viewModel.playlists.isEmpty)
        XCTAssertTrue(viewModel.displayPlaylists.isEmpty)
        XCTAssertFalse(viewModel.isShowingStaleSnapshot)
    }

    /// Switching only "Playlists" off and on (as the Merging settings page does, and as a remote iCloud change
    /// applies it) re-groups the list and the sidebar's sorted list without a relaunch, even when the two changes
    /// arrive back to back.
    func testPlaylistListRegroupsWhenOnlyThePlaylistMergeSwitchChanges() async throws {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let suiteName = "PlaylistRegroup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsManager(defaults: defaults)
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        for (id, server) in [("a", "server-1"), ("b", "server-2")] {
            let playlist = makePlaylist(id: id, title: "focus", sourceCompositeKey: "plex:account-1:\(server)")
            playlistRepository.playlists[playlistRepository.playlistKey(
                ratingKey: id, sourceCompositeKey: playlist.sourceCompositeKey
            )] = makeCachedPlaylist(playlist, tracks: [], context: context)
        }
        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            settingsManager: settings
        )
        viewModel.start()
        await viewModel.loadPlaylists()

        func settle(merged: Bool) async throws {
            let deadline = Date().addingTimeInterval(3)
            let expected = merged ? 1 : 2
            while (viewModel.displayPlaylists.count != expected || viewModel.sortedDisplayPlaylists.count != expected),
                  Date() < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertEqual(viewModel.displayPlaylists.count, expected)
            XCTAssertEqual(viewModel.sortedDisplayPlaylists.count, expected)
            XCTAssertEqual(viewModel.isMergeEnabled, merged)
        }
        try await settle(merged: true)

        settings.updateMergingPreferences { $0.mergePlaylists = false }
        try await settle(merged: false)
        settings.updateMergingPreferences { $0.mergePlaylists = true }
        try await settle(merged: true)

        settings.updateMergingPreferences { $0.mergePlaylists = false }
        settings.updateMergingPreferences { $0.mergePlaylists = true }
        settings.updateMergingPreferences { $0.mergePlaylists = false }
        try await settle(merged: false)
    }

    func testPlaylistVisibilityFiltersBeforeCrossProviderMerging() async throws {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let suiteName = "PlaylistVisibility.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsManager(defaults: defaults)
        let visibilityStore = LibraryVisibilityStore(userDefaults: defaults)
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        let plexPlaylist = makePlaylist(
            id: "plex",
            title: "Road",
            sourceCompositeKey: "plex:account-1:server-1"
        )
        let applePlaylist = makePlaylist(
            id: "apple",
            title: "Road",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        for playlist in [plexPlaylist, applePlaylist] {
            playlistRepository.playlists[playlistRepository.playlistKey(
                ratingKey: playlist.id,
                sourceCompositeKey: playlist.sourceCompositeKey
            )] = makeCachedPlaylist(playlist, tracks: [], context: context)
        }
        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter(),
            visibilityStore: visibilityStore,
            settingsManager: settings
        )
        viewModel.start()
        await viewModel.loadPlaylists()
        XCTAssertEqual(Set(viewModel.playlists.map(\.id)), ["apple", "plex"])
        XCTAssertEqual(viewModel.displayPlaylists.first?.playlists.count, 2)
        XCTAssertTrue(viewModel.hasNameCollision("Road"))

        settings.setMergingPreferences(EnsembleMergingPreferences(isEnabled: false))
        let unmergedDeadline = Date().addingTimeInterval(2)
        while viewModel.displayPlaylists.count != 2, Date() < unmergedDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(viewModel.displayPlaylists.allSatisfy { !$0.isMerged })

        settings.setMergingPreferences(.default)
        let mergedDeadline = Date().addingTimeInterval(2)
        while viewModel.displayPlaylists.first?.playlists.count != 2, Date() < mergedDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(viewModel.displayPlaylists.first?.playlists.count, 2)

        visibilityStore.setSourceVisibility(
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey,
            isVisible: false
        )
        try await waitForPlaylistIDs(viewModel: viewModel, expectedIDs: ["plex"])
        XCTAssertEqual(viewModel.displayPlaylists.first?.playlists.map(\.id), ["plex"])
        XCTAssertFalse(viewModel.displayPlaylists.first?.isMerged ?? true)
        XCTAssertFalse(viewModel.hasNameCollision("Road"))

        visibilityStore.setSourceVisibility(
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey,
            isVisible: true
        )
        visibilityStore.setSourceVisibility(
            sourceCompositeKey: "plex:account-1:server-1",
            isVisible: false
        )
        try await waitForPlaylistIDs(viewModel: viewModel, expectedIDs: ["apple"])
        XCTAssertEqual(viewModel.displayPlaylists.first?.playlists.map(\.id), ["apple"])
        XCTAssertFalse(viewModel.displayPlaylists.first?.isMerged ?? true)

        visibilityStore.setSourceVisibility(
            sourceCompositeKey: "plex:account-1:server-1",
            isVisible: true
        )
        let deadline = Date().addingTimeInterval(2)
        while viewModel.displayPlaylists.first?.playlists.count != 2, Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(Set(viewModel.displayPlaylists.first?.playlists.map(\.id) ?? []), ["apple", "plex"])
        XCTAssertTrue(viewModel.hasNameCollision("Road"))
    }

    func testPlaylistViewModelSeedsNewInstanceFromLastGoodSnapshot() async {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        let playlist = makePlaylist(id: "playlist-a", title: "Road")
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey
        )] = makeCachedPlaylist(playlist, tracks: [], context: context)

        let firstViewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter()
        )

        firstViewModel.start()
        await firstViewModel.loadPlaylists()
        XCTAssertEqual(firstViewModel.displayPlaylists.map(\.primaryPlaylist.id), ["playlist-a"])

        let secondViewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter()
        )

        secondViewModel.start()

        XCTAssertEqual(secondViewModel.playlists.map(\.id), ["playlist-a"])
        XCTAssertEqual(secondViewModel.displayPlaylists.map(\.primaryPlaylist.id), ["playlist-a"])
        XCTAssertTrue(secondViewModel.isShowingStaleSnapshot)

        await secondViewModel.loadPlaylists()
        XCTAssertFalse(secondViewModel.isShowingStaleSnapshot)
    }

    func testPlaylistViewModelSeedsInitialInstanceFromPersistentCache() async throws {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let syncCoordinator = makeSyncCoordinator()
        let coreDataStack = CoreDataStack.inMemory()
        let playlistRepository = PlaylistRepository(coreDataStack: coreDataStack)
        let playlist = makePlaylist(id: "playlist-a", title: "Road")
        _ = makeCachedPlaylist(playlist, tracks: [], context: coreDataStack.viewContext)

        try coreDataStack.viewContext.save()
        let viewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter()
        )

        viewModel.start()
        await viewModel.loadPlaylistsIfNeeded()

        XCTAssertEqual(viewModel.playlists.map(\.id), ["playlist-a"])
        XCTAssertEqual(viewModel.displayPlaylists.map(\.primaryPlaylist.id), ["playlist-a"])
    }

    func testPlaylistViewModelClearsStaleSeedWhenCacheIsActuallyEmpty() async {
        PlaylistViewModel.resetLastGoodSnapshotForTesting()
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        let playlist = makePlaylist(id: "playlist-a", title: "Road")
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey
        )] = makeCachedPlaylist(playlist, tracks: [], context: context)

        let firstViewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter()
        )

        firstViewModel.start()
        await firstViewModel.loadPlaylists()
        playlistRepository.playlists.removeAll()

        let secondViewModel = PlaylistViewModel(
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            toastCenter: ToastCenter()
        )

        secondViewModel.start()
        XCTAssertEqual(secondViewModel.playlists.map(\.id), ["playlist-a"])

        await secondViewModel.loadPlaylists()

        XCTAssertTrue(secondViewModel.playlists.isEmpty)
        XCTAssertFalse(secondViewModel.isShowingStaleSnapshot)
    }

    func testFavoritesViewModelIgnoresOlderSuccessAndFailureAfterNewerLoad() async {
        defer { FavoritesViewModel.resetLastGoodSnapshotForTesting() }
        let context = CoreDataStack.inMemory().viewContext
        let accounts = AccountManager(keychain: TestKeychain())
        for fails in [false, true] {
            FavoritesViewModel.resetLastGoodSnapshotForTesting()
            let repository = MockLibraryRepository()
            let gate = CandidateReadGate(fails: fails)
            repository.candidateRead = gate
            repository.favoriteTracks = [makeCachedFavoriteTrack(id: "old", title: "Old", context: context)]
            let model = FavoritesViewModel(libraryRepository: repository, accountManager: accounts)
            let older = Task { await model.loadTracks() }
            await gate.waitForRead()
            repository.favoriteTracks = [makeCachedFavoriteTrack(id: "new", title: "New", context: context)]
            await model.loadTracks()
            await gate.release()
            await older.value

            XCTAssertEqual(model.tracks.map(\.id), ["new"])
            XCTAssertEqual(model.filteredTracks.map(\.id), ["new"])
            XCTAssertTrue(model.hasLoadedTracks)
            XCTAssertFalse(model.isLoading)
            XCTAssertNil(model.error)
            let next = FavoritesViewModel(libraryRepository: repository, accountManager: accounts)
            XCTAssertEqual(next.tracks.map(\.id), ["new"])
        }
    }

    func testFavoritesViewModelSeedsNewInstanceFromLastGoodSnapshot() async {
        FavoritesViewModel.resetLastGoodSnapshotForTesting()
        let libraryRepository = MockLibraryRepository()
        let context = CoreDataStack.inMemory().viewContext
        libraryRepository.favoriteTracks = [
            makeCachedFavoriteTrack(id: "track-a", title: "Favorite A", context: context)
        ]

        let firstViewModel = FavoritesViewModel(
            libraryRepository: libraryRepository,
            accountManager: AccountManager(keychain: TestKeychain())
        )

        firstViewModel.start()
        await firstViewModel.loadTracks()

        XCTAssertEqual(firstViewModel.tracks.map(\.id), ["track-a"])
        XCTAssertEqual(firstViewModel.filteredTracks.map(\.id), ["track-a"])

        libraryRepository.favoriteTracks = []
        let secondViewModel = FavoritesViewModel(
            libraryRepository: libraryRepository,
            accountManager: AccountManager(keychain: TestKeychain())
        )
        secondViewModel.start()

        XCTAssertEqual(secondViewModel.tracks.map(\.id), ["track-a"])
        XCTAssertEqual(secondViewModel.filteredTracks.map(\.id), ["track-a"])

        await secondViewModel.loadTracks()

        XCTAssertTrue(secondViewModel.tracks.isEmpty)
        XCTAssertTrue(secondViewModel.filteredTracks.isEmpty)
    }

    func testFavoritesViewModelSeedsInitialInstanceFromPersistentCache() async throws {
        FavoritesViewModel.resetLastGoodSnapshotForTesting()
        let coreDataStack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: coreDataStack)
        _ = makeCachedFavoriteTrack(id: "track-a", title: "Favorite A", context: coreDataStack.viewContext)

        try coreDataStack.viewContext.save()
        let viewModel = FavoritesViewModel(
            libraryRepository: libraryRepository,
            accountManager: AccountManager(keychain: TestKeychain())
        )

        viewModel.start()
        await waitUntil { viewModel.hasLoadedTracks }

        XCTAssertEqual(viewModel.tracks.map(\.id), ["track-a"])
        XCTAssertEqual(viewModel.filteredTracks.map(\.id), ["track-a"])
        XCTAssertFalse(viewModel.isLoading)
    }

    func testFavoritesViewModelFiltersCachedAndLiveVisibility() async throws {
        FavoritesViewModel.resetLastGoodSnapshotForTesting()
        let coreDataStack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: coreDataStack)
        let visibleSource = "plex:account-1:server-1:visible"
        let hiddenSource = "plex:account-1:server-1:hidden"
        let visibleTrack = makeCachedFavoriteTrack(id: "visible", title: "Visible", context: coreDataStack.viewContext)
        visibleTrack.sourceCompositeKey = visibleSource
        let hiddenItemTrack = makeCachedFavoriteTrack(id: "hidden-item", title: "Hidden Item", context: coreDataStack.viewContext)
        hiddenItemTrack.sourceCompositeKey = visibleSource
        let hiddenSourceTrack = makeCachedFavoriteTrack(id: "hidden-source", title: "Hidden Source", context: coreDataStack.viewContext)
        hiddenSourceTrack.sourceCompositeKey = hiddenSource

        let visibilityDefaultsSuiteName = "FavoritesVisibility.\(UUID().uuidString)"
        let hiddenMediaDefaultsSuiteName = "FavoritesHiddenMedia.\(UUID().uuidString)"
        let visibilityDefaults = try XCTUnwrap(UserDefaults(suiteName: visibilityDefaultsSuiteName))
        let hiddenMediaDefaults = try XCTUnwrap(UserDefaults(suiteName: hiddenMediaDefaultsSuiteName))
        defer {
            visibilityDefaults.removePersistentDomain(forName: visibilityDefaultsSuiteName)
            hiddenMediaDefaults.removePersistentDomain(forName: hiddenMediaDefaultsSuiteName)
        }
        let visibilityStore = LibraryVisibilityStore(userDefaults: visibilityDefaults)
        visibilityStore.setHiddenSourceCompositeKeys([hiddenSource])
        let hiddenMediaStore = HiddenMediaStore(defaults: hiddenMediaDefaults)
        let hiddenIdentity = HiddenMediaIdentity(
            kind: .track,
            itemID: hiddenItemTrack.ratingKey,
            sourceCompositeKey: visibleSource
        )
        hiddenMediaStore.setHidden(true, identity: hiddenIdentity)

        try coreDataStack.viewContext.save()
        let viewModel = FavoritesViewModel(
            libraryRepository: libraryRepository,
            accountManager: AccountManager(keychain: TestKeychain()),
            visibilityStore: visibilityStore,
            hiddenMediaStore: hiddenMediaStore
        )
        viewModel.start()
        await waitUntil { viewModel.hasLoadedTracks }

        XCTAssertEqual(viewModel.tracks.map(\.id), [visibleTrack.ratingKey])

        visibilityStore.setSourceVisibility(sourceCompositeKey: hiddenSource, isVisible: true)
        await waitUntil {
            Set(viewModel.tracks.map(\.id)) == [visibleTrack.ratingKey, hiddenSourceTrack.ratingKey]
        }

        hiddenMediaStore.setHidden(false, identity: hiddenIdentity)
        await waitUntil {
            Set(viewModel.tracks.map(\.id)) == [visibleTrack.ratingKey, hiddenItemTrack.ratingKey, hiddenSourceTrack.ratingKey]
        }
    }

    func testFavoritesViewModelRefreshesBeforeMappingFavoriteMetadata() async {
        FavoritesViewModel.resetLastGoodSnapshotForTesting()
        let libraryRepository = MockLibraryRepository()
        let context = CoreDataStack.inMemory().viewContext
        libraryRepository.favoriteTracks = [
            makeCachedFavoriteTrack(id: "stale-track", title: "Stale placeholder", context: context)
        ]
        libraryRepository.refreshedFavoriteTracks = [
            makeCachedFavoriteTrack(id: "track-a", title: "Favorite A", context: context)
        ]

        let viewModel = FavoritesViewModel(
            libraryRepository: libraryRepository,
            accountManager: AccountManager(keychain: TestKeychain())
        )

        viewModel.start()
        await viewModel.loadTracks()

        XCTAssertGreaterThanOrEqual(libraryRepository.refreshContextCallCount, 1)
        XCTAssertEqual(viewModel.tracks.first?.title, "Favorite A")
        XCTAssertEqual(viewModel.tracks.first?.artistName, "Artist")
        XCTAssertEqual(viewModel.tracks.first?.duration, 100)
    }

    func testPlaylistDetailPreservesTracksDuringIntermediateEmptyRelationshipReload() async {
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        let playlist = makePlaylist(id: "playlist-a", title: "Road")
        let firstTracks = [makeTrack(id: "track-1"), makeTrack(id: "track-2")]
        let key = playlistRepository.playlistKey(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey
        )
        playlistRepository.playlists[key] = makeCachedPlaylist(playlist, tracks: firstTracks, context: context)

        let viewModel = PlaylistDetailViewModel(
            playlist: playlist,
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator)
        )

        viewModel.start()

        await viewModel.loadTracks()
        XCTAssertEqual(viewModel.tracks.map(\.id), ["track-1", "track-2"])

        let intermediate = makeCachedPlaylist(playlist, tracks: [], context: context)
        intermediate.trackCount = 2
        playlistRepository.playlists[key] = intermediate

        await viewModel.loadTracks()

        XCTAssertEqual(viewModel.tracks.map(\.id), ["track-1", "track-2"])
    }

    func testPlaylistDetailLoadsBodyAfterStartingFromHeaderOnlyState() async {
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        let playlist = makePlaylist(id: "playlist-a", title: "Road")
        let key = playlistRepository.playlistKey(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey
        )
        playlistRepository.playlists[key] = makeCachedPlaylist(
            playlist,
            tracks: [makeTrack(id: "track-1"), makeTrack(id: "track-2")],
            context: context
        )

        let viewModel = PlaylistDetailViewModel(
            playlist: playlist,
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator)
        )

        viewModel.start()

        XCTAssertEqual(viewModel.playlist.title, "Road")
        XCTAssertTrue(viewModel.isLoading)
        XCTAssertFalse(viewModel.hasLoadedTracks)
        XCTAssertTrue(viewModel.tracks.isEmpty)

        await viewModel.loadTracks()

        XCTAssertFalse(viewModel.isLoading)
        XCTAssertTrue(viewModel.hasLoadedTracks)
        XCTAssertEqual(viewModel.tracks.map(\.id), ["track-1", "track-2"])
        XCTAssertEqual(playlistRepository.fetchPlaylistCallCount, 1)
    }

    func testPlaylistDetailDoesNotRepublishUnchangedTracks() async {
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let context = CoreDataStack.inMemory().viewContext
        let playlist = makePlaylist(id: "playlist-a", title: "Road")
        let key = playlistRepository.playlistKey(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey
        )
        playlistRepository.playlists[key] = makeCachedPlaylist(
            playlist,
            tracks: [makeTrack(id: "track-1"), makeTrack(id: "track-2")],
            context: context
        )
        let viewModel = PlaylistDetailViewModel(
            playlist: playlist,
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            observesExternalChanges: false
        )
        viewModel.start()
        await viewModel.loadTracks()

        var tracksChanged = false
        withObservationTracking { _ = viewModel.tracks } onChange: { tracksChanged = true }
        await viewModel.loadTracks()

        XCTAssertFalse(tracksChanged)
    }

    func testPlaylistDetailCanOptOutOfExternalReloads() async throws {
        let syncCoordinator = makeSyncCoordinator()
        let playlistRepository = MockPlaylistRepository()
        let viewModel = PlaylistDetailViewModel(
            playlist: makePlaylist(),
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            observesExternalChanges: false
        )
        viewModel.start()

        syncCoordinator.emit(.playlistsRefreshed(serverSourceKey: "plex:account-1:server-1"))
        try await Task.sleep(for: .milliseconds(600))

        XCTAssertEqual(playlistRepository.fetchPlaylistCallCount, 0)
        _ = viewModel
    }

    func testRemoveTrackFromPlaylistDeletesMembershipWithoutReplacingContents() async {
        let provider = makeRecordingPlaylistProvider()
        let syncCoordinator = makeSyncCoordinator(providers: [provider])
        var refreshedSourceKey: String?
        syncCoordinator.refreshServerPlaylistsHandlerForTesting = { sourceKey in
            refreshedSourceKey = sourceKey
        }

        let tracks = [makeTrack(id: "track-1"), makeTrack(id: "track-2")]
        let items = [
            makePlaylistItem(tracks[0], itemID: "item-1"),
            makePlaylistItem(tracks[1], itemID: "item-2")
        ]
        let viewModel = PlaylistDetailViewModel(
            playlist: makePlaylist(),
            playlistRepository: MockPlaylistRepository(),
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            initialItems: items
        )
        viewModel.start()

        let didRemove = await viewModel.removeTrackFromPlaylist(tracks[0], displayIndex: 0)

        XCTAssertTrue(didRemove)
        let events = await provider.eventsSnapshot()
        XCTAssertEqual(events, [
            .edit(
                playlistID: "playlist-1",
                originalItemIDs: ["item-1", "item-2"],
                editedItemIDs: ["item-2"]
            )
        ])
        XCTAssertEqual(refreshedSourceKey, "plex:account-1:server-1")
        XCTAssertEqual(viewModel.tracks.map(\.id), ["track-2"])
        XCTAssertEqual(viewModel.playlist.trackCount, 1)
    }

    func testRemoveTrackFromPlaylistRejectsIncompleteCachedContents() async {
        let provider = makeRecordingPlaylistProvider()
        let syncCoordinator = makeSyncCoordinator(providers: [provider])
        let playlist = makePlaylist(id: "playlist-a", title: "Mixed Libraries")
        let incompleteTrack = Track(
            id: "enabled-track",
            key: "/library/metadata/enabled-track",
            title: "enabled-track",
            sourceCompositeKey: "plex:account-1:server-1:lib-1",
            unavailableReason: "Library not synced"
        )
        let viewModel = PlaylistDetailViewModel(
            playlist: playlist,
            playlistRepository: MockPlaylistRepository(),
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            initialItems: [
                PlaylistItem(
                    id: "0:enabled-track",
                    playlistItemID: nil,
                    track: incompleteTrack
                )
            ],
            observesExternalChanges: false
        )
        viewModel.start()

        let didRemove = await viewModel.removeTrackFromPlaylist(incompleteTrack)

        XCTAssertTrue(viewModel.hasUnavailableTracks)
        XCTAssertFalse(didRemove)
        let events = await provider.eventsSnapshot()
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(viewModel.error, PlaylistMutationError.incompletePlaylistContents.localizedDescription)
        XCTAssertEqual(viewModel.tracks.map(\.id), ["enabled-track"])
    }

    func testRemoveTrackFromPlaylistWithoutDisplayIndexUsesSourceScopedIdentity() async {
        let provider = makeRecordingPlaylistProvider()
        let syncCoordinator = makeSyncCoordinator(providers: [provider])
        syncCoordinator.refreshServerPlaylistsHandlerForTesting = { _ in }

        let sharedLibraryTrack = makeTrack(
            id: "7551",
            sourceCompositeKey: "plex:account-1:server-1:lib-1"
        )
        let testLibraryTrack = makeTrack(
            id: "7551",
            sourceCompositeKey: "plex:account-1:server-1:lib-2"
        )
        let viewModel = PlaylistDetailViewModel(
            playlist: makePlaylist(),
            playlistRepository: MockPlaylistRepository(),
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            initialItems: [
                makePlaylistItem(sharedLibraryTrack, itemID: "item-shared"),
                makePlaylistItem(testLibraryTrack, itemID: "item-test")
            ]
        )
        viewModel.start()

        let didRemove = await viewModel.removeTrackFromPlaylist(testLibraryTrack)

        XCTAssertTrue(didRemove)
        XCTAssertEqual(viewModel.tracks.map(\.sourceScopedID), [sharedLibraryTrack.sourceScopedID])
        let events = await provider.eventsSnapshot()
        XCTAssertEqual(events, [
            .edit(
                playlistID: "playlist-1",
                originalItemIDs: ["item-shared", "item-test"],
                editedItemIDs: ["item-shared"]
            )
        ])
    }

    func testRemoveTrackFromSmartPlaylistFailsWithoutReplacingContents() async {
        let provider = makeRecordingPlaylistProvider()
        let syncCoordinator = makeSyncCoordinator(providers: [provider])

        let viewModel = PlaylistDetailViewModel(
            playlist: makePlaylist(isSmart: true),
            playlistRepository: MockPlaylistRepository(),
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            initialTracks: [makeTrack(id: "track-1")]
        )

        viewModel.start()

        let didRemove = await viewModel.removeTrackFromPlaylist(makeTrack(id: "track-1"), displayIndex: 0)

        XCTAssertFalse(didRemove)
        let events = await provider.eventsSnapshot()
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(viewModel.error, PlaylistMutationError.smartPlaylistReadOnly.localizedDescription)
        XCTAssertEqual(viewModel.tracks.map(\.id), ["track-1"])
    }

    func testMergedAlbumPlaybackRetainsSecondaryTracksAcrossAllQueueSources() async throws {
        let sources = ["plex:account-1:server-1:lib-1", "plex:account-2:server-2:lib-2"]
        let albums = sources.map { Album(id: "album", key: "/album", title: "Album", sourceCompositeKey: $0) }
        let tracks = sources.enumerated().flatMap { sourceIndex, source in
            (1...(sourceIndex == 0 ? 2 : 3)).map { index in
                Track(id: "track-\(index)", key: "/track/\(index)", title: "Track \(index)",
                      artistName: "Artist", albumName: "Album", albumRatingKey: "album",
                      trackNumber: index, duration: 180, sourceCompositeKey: source)
            }
        }
        let repository = MockLibraryRepository()
        let context = CoreDataStack.inMemory().viewContext
        for source in sources {
            repository.albumTracks["\(source)|album"] = makeCachedPlaylist(
                makePlaylist(), tracks: tracks.filter { $0.sourceCompositeKey == source }, context: context
            ).tracksArray
        }
        let settings = SettingsManager()
        let previous = settings.mergingPreferences
        defer { settings.setMergingPreferences(previous) }
        settings.setMergingPreferences(.init(preferredSourceKeys: sources))
        let viewModel = AlbumDetailViewModel(
            displayAlbum: DisplayAlbum(id: "merged", albums: albums),
            libraryRepository: repository,
            syncCoordinator: makeSyncCoordinator(),
            initialTracks: tracks,
            settingsManager: settings,
            includesHidden: true
        )
        viewModel.start()
        viewModel.filterOptions = FilterOptions()
        let detail: any MediaDetailViewModelProtocol = viewModel

        for mergeTracks in [false, true] {
            for preferredSources in [sources, Array(sources.reversed())] {
                let preferences = EnsembleMergingPreferences(mergeTracks: mergeTracks, preferredSourceKeys: preferredSources)
                settings.setMergingPreferences(preferences)
                await waitUntil {
                    detail.playableTracks.count == (mergeTracks ? 3 : 5)
                        && detail.playableTracks.first?.sourceCompositeKey == preferredSources[0]
                }
                let queue = detail.playableTracks
                for sourceTrack in tracks {
                    let displayed = try XCTUnwrap(queue.first {
                        mergeTracks ? $0.title == sourceTrack.title : $0.playbackIdentity == sourceTrack.playbackIdentity
                    })
                    XCTAssertEqual(viewModel.displayedTrackIdentity(for: sourceTrack.playbackIdentity), displayed.playbackIdentity)
                }
                XCTAssertEqual(queue.count, mergeTracks ? 3 : 5)
                XCTAssertTrue(queue.contains { $0.id == "track-3" && $0.sourceCompositeKey == sources[1] })
                XCTAssertEqual(queue.first?.sourceCompositeKey, preferredSources[0])
                let resolved = try await viewModel.displayAlbum.resolvedTracks(using: repository, preferences: preferences)
                XCTAssertEqual(resolved.map(\.sourceScopedID), queue.map(\.sourceScopedID))
                for track in detail.filteredTracks {
                    let selection = detail.playbackSelection(for: track)
                    XCTAssertEqual(selection?.tracks.map(\.sourceScopedID), queue.map(\.sourceScopedID))
                    XCTAssertEqual(selection.map { $0.tracks[$0.index].sourceScopedID }, track.sourceScopedID)
                }
            }
        }
    }

    func testOpenMergedPlaylistRefreshesConstituentsAndTheirOrder() async {
        let playlists = [
            makePlaylist(id: "a", title: "Mix", sourceCompositeKey: "plex:account-1:server-1"),
            makePlaylist(id: "b", title: "Mix", sourceCompositeKey: "plex:account-2:server-2")
        ]
        let context = CoreDataStack.inMemory().viewContext
        let repository = MockPlaylistRepository()
        for playlist in playlists {
            repository.playlists[repository.playlistKey(ratingKey: playlist.id, sourceCompositeKey: playlist.sourceCompositeKey)] = makeCachedPlaylist(
                playlist, tracks: [makeTrack(id: playlist.id, sourceCompositeKey: playlist.sourceCompositeKey! + ":lib-1")], context: context
            )
        }
        let syncCoordinator = makeSyncCoordinator()
        let viewModel = MergedPlaylistDetailViewModel(
            displayPlaylist: .single(playlists[0]),
            playlistRepository: repository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator)
        )
        viewModel.start()
        viewModel.filterOptions = FilterOptions()
        await viewModel.loadTracks()
        XCTAssertEqual(viewModel.filteredTracks.map(\.id), ["a"])

        for constituents in [playlists, Array(playlists.reversed()), [playlists[1]]] {
            let updated = DisplayPlaylist.merged(title: "Mix", isSmart: false, playlists: constituents)
            await viewModel.updateDisplayPlaylist(updated)
            XCTAssertEqual(viewModel.filteredTracks.map(\.id), constituents.map(\.id))
            XCTAssertEqual(viewModel.playableTracks.map(\.id), constituents.map(\.id))
            let fetchCount = repository.fetchPlaylistBodiesCallCount
            await viewModel.updateDisplayPlaylist(updated)
            XCTAssertEqual(repository.fetchPlaylistBodiesCallCount, fetchCount)
        }
    }

    func testRemoveTrackFromMergedPlaylistUsesMembershipIDsDespiteUnavailableTrackRows() async {
        let firstProvider = makeRecordingPlaylistProvider()
        let secondProvider = makeRecordingPlaylistProvider(
            accountID: "account-2",
            serverID: "server-2",
            libraryID: "lib-2"
        )
        let syncCoordinator = makeSyncCoordinator(providers: [firstProvider, secondProvider])
        var refreshedSourceKey: String?
        syncCoordinator.refreshServerPlaylistsHandlerForTesting = { sourceKey in
            refreshedSourceKey = sourceKey
        }

        let firstPlaylist = makePlaylist(
            id: "playlist-a",
            title: "Road",
            sourceCompositeKey: "plex:account-1:server-1"
        )
        let secondPlaylist = makePlaylist(
            id: "playlist-b",
            title: "Road",
            sourceCompositeKey: "plex:account-2:server-2"
        )
        let editorialPlaylist = makePlaylist(
            id: "apple-editorial",
            title: "Road",
            isSmart: true,
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        let firstTracks = [
            makeTrack(id: "server-1-track-1", sourceCompositeKey: "plex:account-1:server-1:lib-1"),
            makeTrack(id: "server-1-track-2", sourceCompositeKey: "plex:account-1:server-1:lib-1")
        ]
        let secondTracks = [
            makeTrack(id: "server-2-track-1", sourceCompositeKey: "plex:account-2:server-2:lib-2"),
            makeTrack(id: "server-2-track-2", sourceCompositeKey: "plex:account-2:server-2:lib-2")
        ]
        let context = CoreDataStack.inMemory().viewContext
        let playlistRepository = MockPlaylistRepository()
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: firstPlaylist.id,
            sourceCompositeKey: firstPlaylist.sourceCompositeKey
        )] = makeCachedPlaylist(
            firstPlaylist,
            tracks: firstTracks,
            serverTrackCount: 3,
            includesPlaylistItemIDs: true,
            context: context
        )
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: secondPlaylist.id,
            sourceCompositeKey: secondPlaylist.sourceCompositeKey
        )] = makeCachedPlaylist(
            secondPlaylist,
            tracks: secondTracks,
            includesPlaylistItemIDs: true,
            context: context
        )
        playlistRepository.playlists[playlistRepository.playlistKey(
            ratingKey: editorialPlaylist.id,
            sourceCompositeKey: editorialPlaylist.sourceCompositeKey
        )] = makeCachedPlaylist(editorialPlaylist, tracks: [], context: context)

        let viewModel = MergedPlaylistDetailViewModel(
            displayPlaylist: .merged(
                title: "Road",
                isSmart: true,
                playlists: [editorialPlaylist, firstPlaylist, secondPlaylist]
            ),
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator)
        )

        viewModel.start()
        await viewModel.loadTracks()

        XCTAssertEqual(playlistRepository.fetchPlaylistBodiesCallCount, 1)
        XCTAssertEqual(playlistRepository.fetchPlaylistCallCount, 0)
        XCTAssertTrue(viewModel.hasUnavailableTracks)
        XCTAssertEqual(viewModel.editAvailability(for: firstPlaylist), .available)
        XCTAssertEqual(viewModel.editAvailability(for: secondPlaylist), .available)
        XCTAssertEqual(
            viewModel.editAvailability(for: editorialPlaylist),
            .readOnly(reason: "Smart playlists are read-only.")
        )
        XCTAssertTrue(viewModel.canRemoveTrackFromPlaylist(firstTracks[0]))
        XCTAssertTrue(viewModel.canRemoveTrackFromPlaylist(secondTracks[0]))
        XCTAssertFalse(
            viewModel.canRemoveTrackFromPlaylist(
                makeTrack(
                    id: "apple-editorial-track",
                    sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
                )
            )
        )

        let didRemove = await viewModel.removeTrackFromPlaylist(firstTracks[0], displayIndex: 0)

        XCTAssertTrue(didRemove)
        let firstEvents = await firstProvider.eventsSnapshot()
        let secondEvents = await secondProvider.eventsSnapshot()
        XCTAssertEqual(firstEvents, [
            .edit(
                playlistID: "playlist-a",
                originalItemIDs: ["item-playlist-a-0", "item-playlist-a-1"],
                editedItemIDs: ["item-playlist-a-1"]
            )
        ])
        XCTAssertTrue(secondEvents.isEmpty)
        XCTAssertEqual(refreshedSourceKey, "plex:account-1:server-1")
        XCTAssertEqual(
            viewModel.tracks.map(\.id),
            ["server-2-track-1", "server-1-track-2", "server-2-track-2"]
        )

        // A row index captured before the list changed must not pick another track.
        let didRemoveStale = await viewModel.removeTrackFromPlaylist(secondTracks[1], displayIndex: 0)

        XCTAssertTrue(didRemoveStale)
        XCTAssertEqual(viewModel.tracks.map(\.id), ["server-2-track-1", "server-1-track-2"])
    }

    func testRemoveTrackFromMergedPlaylistRejectsUnknownSourceAcrossMultiplePlaylists() async {
        let firstProvider = makeRecordingPlaylistProvider()
        let secondProvider = makeRecordingPlaylistProvider(
            accountID: "account-2",
            serverID: "server-2",
            libraryID: "lib-2"
        )
        let syncCoordinator = makeSyncCoordinator(providers: [firstProvider, secondProvider])

        let viewModel = MergedPlaylistDetailViewModel(
            displayPlaylist: .merged(
                title: "Road",
                isSmart: false,
                playlists: [
                    makePlaylist(id: "playlist-a", title: "Road", sourceCompositeKey: "plex:account-1:server-1"),
                    makePlaylist(id: "playlist-b", title: "Road", sourceCompositeKey: "plex:account-2:server-2")
                ]
            ),
            playlistRepository: MockPlaylistRepository(),
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator)
        )

        viewModel.start()

        let didRemove = await viewModel.removeTrackFromPlaylist(
            Track(id: "unknown", key: "/library/metadata/unknown", title: "Unknown")
        )

        XCTAssertFalse(didRemove)
        let firstEvents = await firstProvider.eventsSnapshot()
        let secondEvents = await secondProvider.eventsSnapshot()
        XCTAssertTrue(firstEvents.isEmpty)
        XCTAssertTrue(secondEvents.isEmpty)
        XCTAssertEqual(viewModel.error, "Could not determine which server playlist owns this track.")
    }

    func testMergedPlaylistDetailFiltersHiddenMediaAndHiddenLibrariesWhileKeepingRowIDs() async throws {
        let suite = "MergedPlaylistVisibility.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let visibilityStore = LibraryVisibilityStore(userDefaults: defaults)
        let hiddenMediaStore = HiddenMediaStore(defaults: defaults)
        let hiddenLibrary = "plex:account-1:server-1:lib-hidden"
        let visibleLibrary = "plex:account-1:server-1:lib-visible"
        let secondLibrary = "plex:account-2:server-2:lib-2"
        visibilityStore.setHiddenSourceCompositeKeys([hiddenLibrary])

        let title = "Road-\(UUID().uuidString)"
        let firstPlaylist = makePlaylist(id: "pl-a", title: title, sourceCompositeKey: "plex:account-1:server-1")
        let secondPlaylist = makePlaylist(id: "pl-b", title: title, sourceCompositeKey: "plex:account-2:server-2")

        let context = CoreDataStack.inMemory().viewContext
        let repo = MockPlaylistRepository()
        repo.playlists[
            repo.playlistKey(ratingKey: firstPlaylist.id, sourceCompositeKey: firstPlaylist.sourceCompositeKey)] =
            makeCachedPlaylist(
                firstPlaylist,
                tracks: [
                    makeTrack(id: "t-vis", sourceCompositeKey: visibleLibrary),
                    makeTrack(id: "t-hidden-media", sourceCompositeKey: visibleLibrary),
                    makeTrack(id: "t-hidden-lib", sourceCompositeKey: hiddenLibrary),
                ],
                includesPlaylistItemIDs: true,
                context: context
            )
        repo.playlists[
            repo.playlistKey(ratingKey: secondPlaylist.id, sourceCompositeKey: secondPlaylist.sourceCompositeKey)] =
            makeCachedPlaylist(
                secondPlaylist,
                tracks: [
                    makeTrack(id: "t-s2", sourceCompositeKey: secondLibrary)
                ],
                includesPlaylistItemIDs: true,
                context: context
            )

        hiddenMediaStore.setHidden(
            true,
            identity: HiddenMediaIdentity(kind: .track, itemID: "t-hidden-media", sourceCompositeKey: visibleLibrary))

        let syncCoordinator = makeSyncCoordinator()
        let viewModel = MergedPlaylistDetailViewModel(
            displayPlaylist: .merged(title: title, isSmart: false, playlists: [firstPlaylist, secondPlaylist]),
            playlistRepository: repo,
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            visibilityStore: visibilityStore,
            hiddenMediaStore: hiddenMediaStore
        )
        viewModel.start()
        await viewModel.loadTracks()

        XCTAssertEqual(viewModel.tracks.map(\.id), ["t-vis", "t-s2", "t-hidden-media", "t-hidden-lib"])
        XCTAssertEqual(viewModel.filteredTracks.map(\.id), ["t-vis", "t-s2"])
        XCTAssertEqual(viewModel.filteredRowIDs?.count, 2)
    }

    func testPlaylistDetailFiltersHiddenLibraryTracksWhileKeepingUnsyncedPlaceholders() {
        let suite = "PlaylistDetailVisibility.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let visibilityStore = LibraryVisibilityStore(userDefaults: defaults)
        let hiddenMediaStore = HiddenMediaStore(defaults: defaults)
        let hiddenLibrary = "plex:account-1:server-1:lib-hidden"
        let visibleLibrary = "plex:account-1:server-1:lib-visible"
        visibilityStore.setHiddenSourceCompositeKeys([hiddenLibrary])

        let visibleTrack = Track(id: "t-vis", key: "/t/vis", title: "Visible", sourceCompositeKey: visibleLibrary)
        let hiddenLibTrack = Track(id: "t-hl", key: "/t/hl", title: "Hidden Lib", sourceCompositeKey: hiddenLibrary)
        let unsyncedPlaceholder = Track(
            id: "t-unsynced", key: "/t/u", title: "Unsynced",
            sourceCompositeKey: "plex:account-1:server-1:lib-unsynced",
            unavailableReason: "Library not synced"
        )
        let items = [
            PlaylistItem(id: "i1", playlistItemID: "i1", track: visibleTrack),
            PlaylistItem(id: "i2", playlistItemID: "i2", track: hiddenLibTrack),
            PlaylistItem(id: "i3", playlistItemID: "i3", track: unsyncedPlaceholder),
        ]

        let syncCoordinator = makeSyncCoordinator()
        let viewModel = PlaylistDetailViewModel(
            playlist: makePlaylist(id: "pl-1", title: "Mix", sourceCompositeKey: "plex:account-1:server-1"),
            playlistRepository: MockPlaylistRepository(),
            syncCoordinator: syncCoordinator,
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: syncCoordinator),
            initialItems: items,
            visibilityStore: visibilityStore,
            hiddenMediaStore: hiddenMediaStore
        )

        XCTAssertEqual(viewModel.filteredTracks.map(\.id), ["t-vis", "t-unsynced"])
    }

    func testOptimisticPlaylistAddImmediatelyRemembersItsTarget() async throws {
        let syncCoordinator = makeSyncCoordinator()
        let networkMonitor = NetworkMonitor(defaults: .isolated())
        networkMonitor.simulateOffline(true)
        let mutationCoordinator = MutationCoordinator(
            repository: MockPendingMutationRepository(),
            coreDataStack: .inMemory(),
            toastCenter: ToastCenter(),
            networkMonitor: networkMonitor,
            syncCoordinator: syncCoordinator
        )
        let playlist = makePlaylist(id: "recent", title: "Recent Playlist")
        let track = makeTrack(id: "track")

        let outcome = try await mutationCoordinator.enqueuePlaylistAddOptimistically(
            [track],
            playlist: playlist
        )

        XCTAssertEqual(outcome, .queued)
        XCTAssertEqual(syncCoordinator.lastPlaylistTarget?.id, playlist.id)
        XCTAssertEqual(syncCoordinator.lastPlaylistTarget?.title, playlist.title)

        syncCoordinator.rememberLastPlaylistTarget(
            makePlaylist(id: playlist.id, title: "", sourceCompositeKey: playlist.sourceCompositeKey ?? "")
        )
        XCTAssertEqual(syncCoordinator.lastPlaylistTarget?.title, playlist.title)
    }

    func testOfflinePlaylistMutationsQueueOnlyForSupportingSources() async throws {
        let syncCoordinator = makeSyncCoordinator()
        syncCoordinator.networkMonitor.injectNetworkStateForTesting(.offline, debounced: false)
        await syncCoordinator.handleAppWillEnterForeground()
        XCTAssertTrue(syncCoordinator.isOffline)

        let repository = RecordingPendingMutationRepository(pending: [])
        let mutationCoordinator = MutationCoordinator(
            repository: repository,
            coreDataStack: .inMemory(),
            toastCenter: ToastCenter(),
            networkMonitor: syncCoordinator.networkMonitor,
            syncCoordinator: syncCoordinator
        )
        let plexPlaylist = makePlaylist(id: "plex-playlist")
        let plexTrack = makeTrack(id: "plex-track")

        let (_, addOutcome) = try await mutationCoordinator.addTracksToPlaylist(
            [plexTrack],
            playlist: plexPlaylist
        )
        let renameOutcome = try await mutationCoordinator.renamePlaylist(plexPlaylist, to: "Renamed")

        XCTAssertEqual(addOutcome, .queued)
        XCTAssertEqual(renameOutcome, .queued)
        XCTAssertEqual(repository.enqueued.map(\.type), [.playlistAdd, .playlistRename])

        let applePlaylist = makePlaylist(
            id: "apple-playlist",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey,
            actionCapabilities: PlaylistActionCapabilities(
                canAddItems: true,
                canRename: true,
                canReorder: true,
                canDelete: false
            )
        )
        let appleTrack = makeTrack(
            id: "apple-track",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )

        do {
            _ = try await mutationCoordinator.addTracksToPlaylist([appleTrack], playlist: applePlaylist)
            XCTFail("Apple Music playlist additions must not enter the offline queue")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Add to playlist is not available while offline.")
        }

        do {
            _ = try await mutationCoordinator.renamePlaylist(applePlaylist, to: "Renamed")
            XCTFail("Apple Music playlist renames must not enter the offline queue")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Rename playlist is not available while offline.")
        }

        do {
            _ = try await mutationCoordinator.enqueuePlaylistAddOptimistically(
                [appleTrack],
                playlist: applePlaylist
            )
            XCTFail("Optimistic Apple Music additions must not enter the offline queue")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Add to playlist is not available while offline.")
        }

        do {
            _ = try await mutationCoordinator.addTracksToPlaylist([appleTrack], playlist: plexPlaylist)
            XCTFail("Cross-source tracks must not enter the offline queue")
        } catch let error as PlaylistMutationError {
            XCTAssertEqual(error, .emptySelection)
        }

        let sourceLessTrack = Track(id: "source-less", key: "/library/metadata/source-less", title: "")
        do {
            _ = try await mutationCoordinator.addTracksToPlaylist([sourceLessTrack], playlist: plexPlaylist)
            XCTFail("Source-less tracks must fail instead of entering the offline queue")
        } catch let error as MusicSourceRoutingError {
            XCTAssertEqual(error, .invalidSourceKey(nil))
        }

        let unknownPlaylist = makePlaylist(
            id: "unknown-playlist",
            sourceCompositeKey: "legacy-source"
        )
        do {
            _ = try await mutationCoordinator.addTracksToPlaylist([plexTrack], playlist: unknownPlaylist)
            XCTFail("Unknown sources must not inherit Plex offline queuing")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The music source is invalid.")
        }

        XCTAssertEqual(repository.enqueued.map(\.type), [.playlistAdd, .playlistRename])
    }

    func testQueuedPlaylistMutationCapabilityIsProviderSpecific() {
        XCTAssertTrue(MusicSourceType.plex.capabilities.supportsQueuedPlaylistMutations)
        XCTAssertFalse(MusicSourceType.appleMusic.capabilities.supportsQueuedPlaylistMutations)
    }

    func testOfflineRatingMutationsUseSourceQueueCapability() async throws {
        let syncCoordinator = makeSyncCoordinator()
        syncCoordinator.networkMonitor.injectNetworkStateForTesting(.offline, debounced: false)
        await syncCoordinator.handleAppWillEnterForeground()
        XCTAssertTrue(syncCoordinator.isOffline)

        let repository = RecordingPendingMutationRepository(pending: [])
        let mutationCoordinator = MutationCoordinator(
            repository: repository,
            coreDataStack: .inMemory(),
            toastCenter: ToastCenter(),
            networkMonitor: syncCoordinator.networkMonitor,
            syncCoordinator: syncCoordinator
        )

        let plexTrack = makeTrack(id: "plex-track")
        let plexOutcome = try await mutationCoordinator.rateTrack(plexTrack, rating: 10)
        XCTAssertEqual(plexOutcome, .queued)
        let favoriteToast = mutationCoordinator.ratingResultToast(
            itemTitle: plexTrack.title, itemID: plexTrack.sourceScopedID, from: .unrated, to: .favorite, outcome: plexOutcome
        )
        XCTAssertEqual(favoriteToast.style, .info)
        XCTAssertEqual(favoriteToast.title, "Saved — will sync when online")
        let albumOutcome = try await mutationCoordinator.rateAlbum(
            Album(
                id: "plex-album",
                key: "/library/metadata/plex-album",
                title: "Album",
                sourceCompositeKey: "plex:account-1:server-1:lib-1"
            ),
            rating: 10
        )
        let playlistOutcome = try await mutationCoordinator.ratePlaylist(
            makePlaylist(id: "plex-playlist"),
            rating: nil
        )
        XCTAssertEqual(albumOutcome, .queued)
        XCTAssertEqual(playlistOutcome, .queued)

        let appleTrack = makeTrack(
            id: "apple-track",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        do {
            _ = try await mutationCoordinator.rateTrack(appleTrack, rating: 10)
            XCTFail("Apple Music favorites must not enter the offline queue")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }

        XCTAssertEqual(
            repository.enqueued.map(\.type),
            [.trackRating, .collectionRating, .collectionRating]
        )
    }

    func testRatingProviderReceivesNormalizedTrackIdentity() async throws {
        let provider = RecordingRatingProvider(
            sourceIdentifier: .appleMusic,
            effects: .none
        )
        let syncCoordinator = makeSyncCoordinator(providers: [provider])
        let track = Track(
            id: "library-song",
            key: "apple-library-catalog:catalog-song",
            title: "Song",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )

        try await syncCoordinator.rateTrack(track: track, rating: 10)

        let invocation = await provider.invocationSnapshot()
        XCTAssertEqual(invocation?.track.id, "library-song")
        XCTAssertEqual(invocation?.track.appleMusicCatalogID, "catalog-song")
        XCTAssertEqual(invocation?.rating, 10)
    }

    func testCollectionRatingResolvesServerScopedPlaylistToLibraryProvider() async throws {
        let provider = makeRecordingPlaylistProvider()
        let syncCoordinator = makeSyncCoordinator(providers: [provider])

        try await syncCoordinator.rateCollection(
            ratingKey: "playlist-1",
            sourceCompositeKey: "plex:account-1:server-1",
            rating: 10
        )

        let events = await provider.eventsSnapshot()
        XCTAssertEqual(events, [.rateCollection(ratingKey: "playlist-1", rating: 10)])
    }

    func testQueuedRatingMutationCapabilityIsProviderSpecific() {
        XCTAssertTrue(MusicSourceType.plex.capabilities.supportsQueuedRatingMutations)
        XCTAssertFalse(MusicSourceType.appleMusic.capabilities.supportsQueuedRatingMutations)
    }

    func testRatingMutationRejectsSourceLessTrack() async {
        let mutationCoordinator = makeMutationCoordinator(syncCoordinator: makeSyncCoordinator())

        do {
            _ = try await mutationCoordinator.rateTrack(
                Track(id: "legacy", key: "/library/metadata/legacy", title: "Legacy"),
                rating: 10
            )
            XCTFail("Expected source-less rating mutation to throw")
        } catch let error as MusicSourceRoutingError {
            XCTAssertEqual(error, .invalidSourceKey(nil))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testTrackStreamingRejectsServerScopedSource() async {
        let provider = makeRecordingPlaylistProvider()
        let syncCoordinator = makeSyncCoordinator(providers: [provider])
        let sourceKey = "plex:account-1:server-1"

        do {
            _ = try await syncCoordinator.getStreamURL(
                for: Track(
                    id: "track-1",
                    key: "/library/metadata/track-1",
                    title: "Track",
                    sourceCompositeKey: sourceKey
                )
            )
            XCTFail("Server-scoped track ownership must fail closed")
        } catch let error as MusicSourceRoutingError {
            XCTAssertEqual(error, .invalidSourceKey(sourceKey))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
    #if DEBUG
    func testSharedPlaylistResolutionRespectsNewerPlaybackAndQueueConfirmation() async throws {
        enum Race: CaseIterable {
            case playOvertaken, additionOvertaken, confirmedPlayOvertaken, confirmedQueueChanged, confirmedAfterPlayheadMoved
            case confirmedAccountChangedDuringQueuePreparation
        }
        for race in Race.allCases {
            try await withSharedPlaylist { model, _, repository, account, _, _, store, _ in
                await model.appeared()
                let sourceTrack = makeTrack(
                    id: "source-track", sourceCompositeKey: try XCTUnwrap(account.enabledSources().first?.compositeKey)
                )
                let suite = UUID().uuidString
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                let queueFolder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
                let queueStore = PlaybackQueueStore(
                    defaults: defaults,
                    snapshotURL: queueFolder.appendingPathComponent("queue.json"),
                    progressURL: queueFolder.appendingPathComponent("progress.json")
                )
                defer {
                    queueStore.flush()
                    _ = try? queueStore.load()
                    defaults.removePersistentDomain(forName: suite)
                    try? FileManager.default.removeItem(at: queueFolder)
                }
                let accountChangesDuringPreparation = race == .confirmedAccountChangedDuringQueuePreparation
                let (nowPlaying, playback) = makeSharedPlaylistPlaybackHarness(
                    repository: repository, queueStore: queueStore, isOffline: !accountChangesDuringPreparation
                )
                let initialTrack = makeTrack(id: "initial-track", sourceCompositeKey: sourceTrack.sourceCompositeKey ?? "")
                playback.queue = [QueueItem(track: initialTrack, source: .upNext)]
                if race == .confirmedAfterPlayheadMoved { playback.queue.append(QueueItem(track: sourceTrack, source: .upNext)) }
                playback.currentQueueIndex = 0
                playback.playbackState = .playing
                playback.hasUserQueueEdits = true

                let needsConfirmation = race != .playOvertaken && race != .additionOvertaken
                if needsConfirmation {
                    let initial = try XCTUnwrap(nowPlaying.playSharedPlaylist(model, action: .play))
                    await initial.value
                    XCTAssertTrue(nowPlaying.isQueueReplacementConfirmationPresented, "\(race)")
                }

                if race == .confirmedAfterPlayheadMoved {
                    // The question was up while the queue played on: the answer still stands.
                    playback.next()
                    let confirmed = try XCTUnwrap(nowPlaying.confirmQueueReplacement())
                    await confirmed.value
                    XCTAssertFalse(nowPlaying.isQueueReplacementConfirmationPresented, "\(race)")
                    XCTAssertFalse(playback.queue.contains { $0.track.id == initialTrack.id }, "\(race)")
                    return
                }

                if accountChangesDuringPreparation {
                    let generation = try XCTUnwrap(model.generation)
                    let expectedQueue = playback.queue.map(\.id)
                    playback.setTrackPlayability { _ in
                        // Queue preparation has received the resolved tracks. Advance the account
                        // before the UI receives the account event and before the queue is installed.
                        store.accountDidChange()
                        return true
                    }
                    let confirmed = try XCTUnwrap(nowPlaying.confirmQueueReplacement())
                    await confirmed.value
                    XCTAssertFalse(store.isCurrent(generation: generation), "Reached playback queue preparation")
                    XCTAssertEqual(playback.queue.map(\.id), expectedQueue, "\(race)")
                    XCTAssertFalse(nowPlaying.isQueueReplacementConfirmationPresented, "\(race)")
                    return
                }

                let gate = CandidateReadGate(fails: false)
                repository.candidateRead = gate
                let resolution = try XCTUnwrap(needsConfirmation
                    ? nowPlaying.confirmQueueReplacement()
                    : nowPlaying.playSharedPlaylist(model, action: race == .additionOvertaken ? .playLast : .play))
                await gate.waitForRead()

                if race == .confirmedQueueChanged {
                    // A queue replacement without a newer start leaves the request current,
                    // but invalidates the approval for the original protected queue.
                    playback.queue = [QueueItem(track: sourceTrack, source: .upNext)]
                } else {
                    // Bypass the view model, as Siri and the watch do.
                    await playback.play(track: sourceTrack, context: PlaybackStartContext(origin: .siri))
                    XCTAssertEqual(playback.queue.map(\.track.sourceScopedID), [sourceTrack.sourceScopedID], "\(race)")
                }
                let expectedQueue = playback.queue.map(\.id)
                await gate.release()
                await resolution.value

                XCTAssertEqual(playback.queue.map(\.id), expectedQueue, "\(race)")
                XCTAssertEqual(nowPlaying.isQueueReplacementConfirmationPresented, race == .confirmedQueueChanged, "\(race)")
            }
        }
    }

    private func makeSharedPlaylistPlaybackHarness(
        repository: MockLibraryRepository, queueStore: PlaybackQueueStore, isOffline: Bool
    ) -> (NowPlayingViewModel, PlaybackService) {
        let stack = CoreDataStack.inMemory()
        let ratingStore = TrackRatingLocalStore(coreDataStack: stack)
        let sync = makeSyncCoordinator(providers: [])
            let network = NetworkMonitor(defaults: .isolated())
        network.injectNetworkStateForTesting(isOffline ? .offline : .online(.wifi), debounced: false)
        let artwork = ArtworkLoader(syncCoordinator: sync, artworkDownloadManager: EmptyArtworkDownloadManager())
        let playback = PlaybackService(
            syncCoordinator: sync,
            networkMonitor: network,
            artworkLoader: artwork,
            downloadManager: DownloadManager(coreDataStack: stack),
            queueStore: queueStore,
            trackRatingLocalStore: ratingStore
        )
        let viewModel = NowPlayingViewModel(
            playbackService: playback,
            syncCoordinator: sync,
            libraryRepository: repository,
            navigationCoordinator: NavigationCoordinator(),
            toastCenter: ToastCenter(),
            mutationCoordinator: makeMutationCoordinator(syncCoordinator: sync),
            trackRatingLocalStore: ratingStore,
            trackAvailabilityResolver: TrackAvailabilityResolver(
                networkMonitor: network,
                serverHealthChecker: ServerHealthChecker(accountManager: sync.accountManager, networkMonitor: network)
            ),
            lyricsService: LyricsService(syncCoordinator: sync),
            artworkLoader: artwork,
            foregroundWorkScheduler: ForegroundWorkScheduler()
        )
        return (viewModel, playback)
    }
    #endif

    /// Entries without an entry ID (Apple Music playlists) are told apart by which copy they are.
    func testRemovalTargetsTheChosenCopyOfARepeatedSongWithoutEntryIDs() {
        let a = makeTrack(id: "a")
        let b = makeTrack(id: "b")
        func item(_ track: Track, _ index: Int) -> PlaylistItem {
            PlaylistItem(id: "\(track.id)-\(index)", playlistItemID: nil, track: track)
        }
        let items = [item(a, 0), item(b, 1), item(a, 2)]
        let ids = PlaylistDetailTrackDerivation.rowIDs(for: items.map(\.track), in: items)
        XCTAssertEqual(Set(ids ?? []).count, 3, "Each row needs its own ID")

        let secondA = ids?[2]
        XCTAssertEqual(PlaylistDetailTrackDerivation.removalIndex(for: a, rowID: ids?[0], in: items), 0)
        XCTAssertEqual(PlaylistDetailTrackDerivation.removalIndex(for: a, rowID: secondA, in: items), 2)
        XCTAssertNil(PlaylistDetailTrackDerivation.removalIndex(for: a, rowID: nil, in: items), "Two copies and no row: refuse")
        // A copy went away after the row was captured: which one is unknown, so neither stale row removes the one left.
        XCTAssertNil(PlaylistDetailTrackDerivation.removalIndex(for: a, rowID: ids?[0], in: [item(b, 1), item(a, 2)]))
        XCTAssertNil(PlaylistDetailTrackDerivation.removalIndex(for: a, rowID: secondA, in: [item(b, 1), item(a, 2)]))
        // Other songs coming and going don't disturb the copies.
        XCTAssertEqual(PlaylistDetailTrackDerivation.removalIndex(for: a, rowID: secondA, in: [item(a, 0), item(a, 2)]), 1)
        // The song is gone: nothing is removed in its place.
        XCTAssertNil(PlaylistDetailTrackDerivation.removalIndex(for: a, rowID: secondA, in: [item(b, 1)]))
        // An entry with its own ID is never matched by a copy number.
        let keyed = [PlaylistItem(id: "k", playlistItemID: "99", track: a)]
        XCTAssertNil(PlaylistDetailTrackDerivation.removalIndex(for: a, rowID: secondA, in: keyed))
    }

    func testRemovingFromStalePlaylistRowUsesCapturedMembership() async throws {
        for (merged, entrySurvives) in [(true, true), (true, false), (false, true), (false, false)] {
            let firstProvider = makeRecordingPlaylistProvider()
            let secondProvider = makeRecordingPlaylistProvider(accountID: "account-2", serverID: "server-2", libraryID: "lib-2")
            let sync = makeSyncCoordinator(providers: [firstProvider, secondProvider])
            sync.refreshServerPlaylistsHandlerForTesting = { _ in }
            let mutations = makeMutationCoordinator(syncCoordinator: sync)
            let context = CoreDataStack.inMemory().viewContext
            let repository = MockPlaylistRepository()
            let first = makePlaylist(id: "first", sourceCompositeKey: "plex:account-1:server-1")
            let second = makePlaylist(id: "second", sourceCompositeKey: "plex:account-2:server-2")
            let track = makeTrack(id: "same-key")
            let otherSource = makeTrack(id: track.id, sourceCompositeKey: "plex:account-2:server-2:lib-2")
            let firstBody = makeCachedPlaylist(
                first, tracks: merged ? [track] : [track, track], includesPlaylistItemIDs: true, context: context
            )
            repository.playlists[repository.playlistKey(ratingKey: first.id, sourceCompositeKey: first.sourceCompositeKey)] = firstBody
            let secondBody = makeCachedPlaylist(second, tracks: [otherSource], includesPlaylistItemIDs: true, context: context)
            repository.playlists[repository.playlistKey(ratingKey: second.id, sourceCompositeKey: second.sourceCompositeKey)] = secondBody

            let originalEntries = firstBody.playlistItemsArray
            let removed: Bool
            if merged {
                let model = MergedPlaylistDetailViewModel(
                    displayPlaylist: .merged(title: "Road", isSmart: false, playlists: [first, second]),
                    playlistRepository: repository, syncCoordinator: sync, mutationCoordinator: mutations
                )
                model.filterOptions = FilterOptions()
                await model.loadTracks()
                let row = try XCTUnwrap(model.filteredTracks.first)
                let rowID = try XCTUnwrap(model.filteredRowIDs?.first)
                XCTAssertEqual(row.sourceScopedID, track.sourceScopedID)

                if entrySurvives {
                    await model.updateDisplayPlaylist(.merged(title: "Road", isSmart: false, playlists: [second, first]))
                } else {
                    firstBody.playlistTracks = NSSet()
                    firstBody.trackCount = 0
                    await model.loadTracks()
                }
                XCTAssertEqual(model.filteredTracks.first?.sourceScopedID, otherSource.sourceScopedID)
                removed = await model.removeTrackFromPlaylist(row, displayIndex: 0, rowID: rowID)
                XCTAssertEqual(model.tracks.map(\.sourceScopedID), [otherSource.sourceScopedID])
            } else {
                let model = PlaylistDetailViewModel(
                    playlist: first, playlistRepository: repository, syncCoordinator: sync, mutationCoordinator: mutations
                )
                model.filterOptions = FilterOptions()
                await model.loadTracks()
                let row = try XCTUnwrap(model.filteredTracks.first)
                let rowID = try XCTUnwrap(model.filteredRowIDs?.first)

                if entrySurvives {
                    originalEntries[0].order = 1
                    originalEntries[1].order = 0
                } else {
                    firstBody.playlistTracks = NSSet(object: originalEntries[1])
                    firstBody.trackCount = 1
                }
                await model.loadTracks()
                XCTAssertNotEqual(model.filteredRowIDs?.first, rowID)
                removed = await model.removeTrackFromPlaylist(row, displayIndex: 0, rowID: rowID)
                XCTAssertEqual(model.playlistItems.map(\.playlistItemID), [originalEntries[1].playlistItemID])
            }

            XCTAssertEqual(removed, entrySurvives, "merged=\(merged)")
            let firstEvents = await firstProvider.eventsSnapshot()
            let secondEvents = await secondProvider.eventsSnapshot()
            let expectedIDs = merged ? [] : ["item-first-1"]
            let preEditIDs = merged ? ["item-first-0"] : ["item-first-1", "item-first-0"]
            XCTAssertEqual(firstEvents, entrySurvives
                ? [.edit(playlistID: first.id, originalItemIDs: preEditIDs, editedItemIDs: expectedIDs)]
                : [])
            XCTAssertTrue(secondEvents.isEmpty)
        }
    }

}

extension PlaylistDetailViewModelTests {
    func testPlaylistFeedbackKeepsSameServerItemUnderDifferentAccountsIndependent() throws {
        let coordinator = makeMutationCoordinator(syncCoordinator: makeSyncCoordinator())
        let first = makePlaylist(id: "shared", title: "First", sourceCompositeKey: "plex:account-1:server-1")
        let second = makePlaylist(id: "shared", title: "Second", sourceCompositeKey: "plex:account-2:server-1")
        for operation in ["rename", "delete", "rename-error", "delete-error"] {
            func feedback(_ playlist: Playlist) throws -> ToastPayload {
                switch operation {
                case "rename": return try XCTUnwrap(coordinator.beginRename(playlist: playlist, to: "Renamed")?.pendingToast)
                case "delete": return try XCTUnwrap(coordinator.beginDelete(playlist: playlist))
                case "rename-error": return coordinator.renameFailureToast(playlist: playlist, errorMessage: "Failed")
                default: return coordinator.deleteFailureToast(playlist: playlist, errorMessage: "Failed")
                }
            }
            let center = ToastCenter()
            let firstToast = try feedback(first)
            let secondToast = try feedback(second)
            center.show(firstToast)
            center.show(secondToast)
            center.dismiss(id: firstToast.id)
            XCTAssertEqual(center.currentToast?.id, secondToast.id, "Feedback for account B must not be suppressed by account A's matching PMS item")
            center.dismissCurrent()
        }
    }

    func testMergedPlaylistCommandsKeepEligibleCopiesAndTruthfulPartialOutcomes() async throws {
        for deleting in [false, true] {
            let firstProvider = makeRecordingPlaylistProvider(libraryID: "lib-1")
            let secondProvider = makeRecordingPlaylistProvider(accountID: "account-2", serverID: "server-2", libraryID: "lib-2")
            await secondProvider.setMutationError(PlaylistMutationError.invalidSource)
            let sync = makeSyncCoordinator(providers: [firstProvider, secondProvider])
            sync.networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
            let coordinator = makeMutationCoordinator(syncCoordinator: sync)
            let first = makePlaylist(id: "shared", title: "Mix")
            let second = makePlaylist(id: "shared", title: "Mix", sourceCompositeKey: "plex:account-2:server-2")
            let smart = makePlaylist(id: "smart", isSmart: true)
            let apple = makePlaylist(id: "apple", isSmart: true, sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey)
            let display = DisplayPlaylist.merged(title: "Mix", isSmart: false, playlists: [first, second, smart, apple])
            let result: PlaylistBatchMutationResult
            if deleting {
                XCTAssertEqual(coordinator.beginDeleteAll(displayPlaylist: display)?.title, "Deleting from 2 sources...")
                result = await coordinator.finishDeleteAll(displayPlaylist: display)
            } else {
                let start = try XCTUnwrap(coordinator.beginRenameAll(displayPlaylist: display, to: "  New Mix  "))
                XCTAssertEqual(start.trimmedTitle, "New Mix")
                result = await coordinator.finishRenameAll(displayPlaylist: display, trimmedTitle: start.trimmedTitle)
            }
            XCTAssertEqual(result.succeededCount, 1)
            XCTAssertEqual(result.totalCount, 2)
            XCTAssertFalse(result.completedAll)
            XCTAssertEqual(result.resultToast.style, deleting ? .error : .warning)
            XCTAssertEqual(result.resultToast.title, deleting ? "Could not delete all copies" : "Renamed on 1/2 sources")
            let firstEvents = await firstProvider.eventsSnapshot()
            let secondEvents = await secondProvider.eventsSnapshot()
            XCTAssertEqual(firstEvents, deleting ? [.delete(playlistID: "shared")] : [.rename(playlistID: "shared", title: "New Mix")])
            XCTAssertTrue(secondEvents.isEmpty)
        }
    }

    func testPlaylistAddFeedbackPreservesActualCountsAndNavigation() async throws {
        let provider = makeRecordingPlaylistProvider(libraryID: "lib-1")
        let sync = makeSyncCoordinator(providers: [provider])
        sync.networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        let coordinator = makeMutationCoordinator(syncCoordinator: sync)
        let playlist = makePlaylist()
        let track = makeTrack(id: "42")
        let incompatible = makeTrack(id: "42", sourceCompositeKey: "plex:account-2:server-2:lib-2")
        var opened = false
        let result = try await coordinator.addTracks([track, makeTrack(id: "43"), incompatible], to: playlist, openPlaylist: { opened = true })
        XCTAssertEqual(result.mutationResult.addedCount, 2)
        XCTAssertEqual(result.mutationResult.skippedCount, 1)
        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.toast.style, .warning)
        XCTAssertEqual(result.toast.message, "2 songs added. 1 can’t be added here.")
        result.toast.action?.handler()
        XCTAssertTrue(opened)
        let events = await provider.eventsSnapshot()
        XCTAssertEqual(events, [.add(playlistID: playlist.id, trackIDs: ["42", "43"])])
    }

    func testCreateAcrossSourcesRetainsFailuresAndRetriesOnlyThoseSources() async {
        let coordinator = makeMutationCoordinator(syncCoordinator: makeSyncCoordinator())
        var attempted: [String] = []
        var retries: [String] = []
        let result = await coordinator.createPlaylists(title: "Mix", tracks: [], serverSourceKeys: ["plex:a:s", "plex:b:s"], createPlaylist: { source in
            attempted.append(source)
            if source == "plex:b:s" { throw PlaylistMutationError.invalidSource }
        }, retryHandler: { retries = $0 })
        XCTAssertEqual(attempted, ["plex:a:s", "plex:b:s"])
        XCTAssertEqual(result.succeededCount, 1)
        XCTAssertEqual(result.totalCount, 2)
        XCTAssertEqual(result.failedSourceKeys, ["plex:b:s"])
        XCTAssertEqual(result.resultToast.style, .warning)
        result.resultToast.action?.handler()
        XCTAssertEqual(retries, ["plex:b:s"])
    }

    /// Save Queue as Playlist creates one playlist per source through the real create path: each source receives
    /// only its own tracks in queue order, a failing source does not stop the others, and a source with nothing
    /// compatible is rejected before its provider is asked to create anything.
    func testMixedSourceCreateSendsEachSourceItsOwnTracksAndRetriesOnlyFailures() async throws {
        let sourceOne = "plex:account-1:server-1"
        let sourceTwo = "plex:account-2:server-2"
        let queue = [
            makeTrack(id: "a1", sourceCompositeKey: "\(sourceOne):lib-1"),
            makeTrack(id: "b1", sourceCompositeKey: "\(sourceTwo):lib-2"),
            makeTrack(id: "a2", sourceCompositeKey: "\(sourceOne):lib-1"),
            makeTrack(id: "apple", sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey),
            makeTrack(id: "b2", sourceCompositeKey: "\(sourceTwo):lib-2"),
        ]

        enum Scenario { case allSucceed, secondSourceFails, secondSourceHasNoCompatibleTracks }
        for scenario in [Scenario.allSucceed, .secondSourceFails, .secondSourceHasNoCompatibleTracks] {
            let first = makeRecordingPlaylistProvider(libraryID: "lib-1")
            let second = makeRecordingPlaylistProvider(accountID: "account-2", serverID: "server-2", libraryID: "lib-2")
            let sync = makeSyncCoordinator(providers: [first, second])
            sync.networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
            let coordinator = makeMutationCoordinator(syncCoordinator: sync)
            var retries: [String] = []
            if scenario == .secondSourceFails { await second.setMutationError(PlaylistMutationError.invalidSource) }
            let tracks = scenario == .secondSourceHasNoCompatibleTracks
                ? queue.filter { $0.sourceCompositeKey?.hasPrefix(sourceTwo) != true }
                : queue

            let result = await coordinator.createPlaylists(
                title: "Saved Queue",
                tracks: tracks,
                serverSourceKeys: [sourceOne, sourceTwo],
                retryHandler: { retries = $0 }
            )
            result.resultToast.action?.handler()

            let firstEvents = await first.eventsSnapshot()
            let secondEvents = await second.eventsSnapshot()
            XCTAssertEqual(firstEvents, [.create(title: "Saved Queue", trackIDs: ["a1", "a2"])], "\(scenario)")
            XCTAssertEqual(result.totalCount, 2, "\(scenario)")
            switch scenario {
            case .allSucceed:
                XCTAssertEqual(secondEvents, [.create(title: "Saved Queue", trackIDs: ["b1", "b2"])])
                XCTAssertEqual(result.succeededCount, 2)
                XCTAssertTrue(result.failedSourceKeys.isEmpty)
                XCTAssertTrue(retries.isEmpty)
            case .secondSourceFails, .secondSourceHasNoCompatibleTracks:
                XCTAssertTrue(secondEvents.isEmpty, "\(scenario)")
                XCTAssertEqual(result.succeededCount, 1, "\(scenario)")
                XCTAssertEqual(result.failedSourceKeys, [sourceTwo], "\(scenario)")
                XCTAssertEqual(retries, [sourceTwo], "\(scenario)")
            }
        }
    }

    func testCreateFeedbackPreservesAccountIdentityAndEachBatchRetry() async throws {
        let providers = [
            makeRecordingPlaylistProvider(libraryID: "lib-1"),
            makeRecordingPlaylistProvider(accountID: "account-2", serverID: "server-2", libraryID: "lib-2")
        ]
        let sync = makeSyncCoordinator(providers: providers)
        sync.networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        let coordinator = makeMutationCoordinator(syncCoordinator: sync)

        for isBatch in [false, true] {
            let center = ToastCenter()
            var retries: [[String]] = [[], []]
            var toasts: [ToastPayload] = []
            let sourceSets = isBatch
                ? [["plex:account-1:server-1", "plex:account-2:server-2"],
                   ["plex:account-1:server-1", "plex:account-2:server-3"]]
                : [["plex:account-1:server-1"], ["plex:account-2:server-2"]]
            for (index, sources) in sourceSets.enumerated() {
                let toast: ToastPayload
                if isBatch {
                    let failedSource = try XCTUnwrap(sources.last)
                    let result = await coordinator.createPlaylists(
                        title: "Mix",
                        tracks: [],
                        serverSourceKeys: sources,
                        createPlaylist: { source in
                            if source == failedSource { throw PlaylistMutationError.invalidSource }
                        },
                        retryHandler: { retries[index] = $0 }
                    )
                    XCTAssertEqual(result.succeededCount, 1)
                    toast = result.resultToast
                } else {
                    toast = try await coordinator.createPlaylistWithFeedback(
                        title: "Mix",
                        tracks: [],
                        serverSourceKey: sources[0]
                    ).toast
                }
                toasts.append(toast)
                center.show(toast)
            }

            center.dismiss(id: toasts[0].id)
            XCTAssertEqual(center.currentToast?.id, toasts[1].id)
            if isBatch {
                XCTAssertEqual(center.currentToast?.style, .warning)
                center.currentToast?.action?.handler()
                XCTAssertTrue(retries[0].isEmpty)
                XCTAssertEqual(retries[1], ["plex:account-2:server-3"])
                let reordered = await coordinator.createPlaylists(
                    title: "Mix",
                    tracks: [],
                    serverSourceKeys: sourceSets[1].reversed(),
                    createPlaylist: { _ in throw PlaylistMutationError.invalidSource }
                )
                center.show(reordered.resultToast)
            }
            center.dismissCurrent()
            XCTAssertNil(center.currentToast, "Reordering the same target scope must not queue duplicate feedback")
        }
    }

    func testMergedPlaylistRatingChangesEveryCopyThatCanBeRated() async throws {
        let first = makeRecordingPlaylistProvider(libraryID: "lib-1")
        let second = makeRecordingPlaylistProvider(accountID: "account-2", serverID: "server-2", libraryID: "lib-2")
        let sync = makeSyncCoordinator(providers: [first, second])
        sync.networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        await sync.handleAppWillEnterForeground()
        let center = ToastCenter()
        let coordinator = MutationCoordinator(
            repository: RecordingPendingMutationRepository(pending: []),
            coreDataStack: .inMemory(),
            toastCenter: center,
            networkMonitor: sync.networkMonitor,
            syncCoordinator: sync
        )
        func playlist(_ id: String, rating: Int, source: String) -> Playlist {
            Playlist(id: id, key: id, title: "Mix", rating: rating, sourceCompositeKey: source)
        }
        let favorite = playlist("one", rating: 9, source: "plex:account-1:server-1")
        let unrated = playlist("two", rating: 0, source: "plex:account-2:server-2")
        let apple = playlist("three", rating: 0, source: MusicSourceIdentifier.appleMusic.compositeKey)
        let merged = [favorite, unrated, apple]

        XCTAssertEqual(coordinator.rating(for: merged), .unrated, "Copies with different ratings share none")
        await coordinator.setRating(.favorite, for: merged).value
        XCTAssertEqual(coordinator.rating(for: merged), .favorite, "A copy that can't be rated doesn't count")
        var firstEvents = await first.eventsSnapshot()
        var secondEvents = await second.eventsSnapshot()
        XCTAssertEqual(firstEvents, [], "A 9 stays a 9")
        XCTAssertEqual(secondEvents, [.rateCollection(ratingKey: "two", rating: 10)])

        center.dismissCurrent()
        await coordinator.setRating(.unrated, for: merged).value
        XCTAssertEqual(coordinator.rating(for: merged), .unrated)
        firstEvents = await first.eventsSnapshot()
        secondEvents = await second.eventsSnapshot()
        XCTAssertEqual(firstEvents, [.rateCollection(ratingKey: "one", rating: nil)])
        XCTAssertEqual(secondEvents.last, .rateCollection(ratingKey: "two", rating: nil))
        XCTAssertEqual(center.currentToast?.style, .success)
        center.dismissCurrent()
        XCTAssertNil(center.currentToast, "Every copy shares one message")

        // One copy fails: it goes back, the other keeps its new rating, and the message says so.
        await second.setMutationError(PlexAPIError.httpError(statusCode: 403))
        await coordinator.setRating(.favorite, for: merged).value
        XCTAssertEqual(coordinator.rating(for: favorite), .favorite)
        XCTAssertEqual(coordinator.rating(for: unrated), .unrated)
        XCTAssertEqual(coordinator.rating(for: merged), .unrated)
        XCTAssertEqual(center.currentToast?.style, .warning)

        // With merging off, only that playlist changes.
        await second.setMutationError(nil)
        let before = await second.eventsSnapshot()
        await coordinator.setRating(.disliked, for: [favorite]).value
        XCTAssertEqual(coordinator.rating(for: favorite), .disliked)
        secondEvents = await second.eventsSnapshot()
        XCTAssertEqual(secondEvents, before)
    }

    func testCollectionRatingsPreserveExactStoreRollbackAndQueueFailures() async throws {
        for kind in [CollectionRatingKind.album, .playlist] {
            for failure in ["none", "remote", "queue-store"] {
                let stack = CoreDataStack.inMemory()
                let source = kind == .album ? "plex:account-1:server-1:lib-1" : "plex:account-1:server-1"
                let siblingSource = kind == .album ? "plex:account-2:server-1:lib-1" : "plex:account-2:server-1"
                // The server's clock can be ahead of this device's, or behind it.
                let previousDate = Date(timeIntervalSinceNow: failure == "none" ? 3600 : -3600)
                for sourceKey in [source, siblingSource] {
                    let item: NSManagedObject = kind == .album ? CDAlbum(context: stack.viewContext) : CDPlaylist(context: stack.viewContext)
                    item.setValue("shared", forKey: "ratingKey")
                    item.setValue("/library/metadata/shared", forKey: "key")
                    item.setValue("Mix", forKey: "title")
                    item.setValue(sourceKey, forKey: "sourceCompositeKey")
                    item.setValue(Int16(4), forKey: "rating")
                    item.setValue(previousDate, forKey: "lastRatedAt")
                }
                try stack.viewContext.save()
                let provider = makeRecordingPlaylistProvider(libraryID: "lib-1")
                if failure == "remote" { await provider.setMutationError(PlexAPIError.httpError(statusCode: 403)) }
                let sync = makeSyncCoordinator(providers: [provider])
                sync.networkMonitor.injectNetworkStateForTesting(failure == "remote" ? .online(.wifi) : .offline, debounced: false)
                await sync.handleAppWillEnterForeground()
                let repository = RecordingPendingMutationRepository(pending: [])
                if failure == "queue-store" { repository.enqueueError = MockError.unimplemented }
                let center = ToastCenter()
                let coordinator = MutationCoordinator(repository: repository, coreDataStack: stack, toastCenter: center, networkMonitor: sync.networkMonitor, syncCoordinator: sync)
                let album = Album(id: "shared", key: "shared", title: "Mix", lastRatedAt: previousDate, rating: 4, sourceCompositeKey: source)
                let playlist = Playlist(id: "shared", key: "shared", title: "Mix", lastRatedAt: previousDate, rating: 4, sourceCompositeKey: source)
                let shownRating = { kind == .album ? coordinator.rating(for: album) : coordinator.rating(for: playlist) }
                do {
                    let outcome: MutationOutcome
                    if kind == .album {
                        outcome = try await coordinator.setRating(.favorite, for: album)
                    } else {
                        outcome = try await coordinator.setRating(.favorite, for: playlist)
                    }
                    XCTAssertEqual(failure, "none", "Failures cannot become accepted favorites")
                    XCTAssertEqual(outcome, .queued)
                    XCTAssertEqual(center.currentToast?.style, .info)
                    XCTAssertEqual(repository.enqueued.map(\.sourceCompositeKey), [source])
                } catch {
                    XCTAssertNotEqual(failure, "none", "Ordinary offline queuing must succeed: \(error)")
                    XCTAssertEqual(center.currentToast?.style, .error)
                    XCTAssertTrue(repository.enqueued.isEmpty)
                }
                let values = try await stack.performBackgroundContext { context in
                    let request = NSFetchRequest<NSManagedObject>(entityName: kind == .album ? "CDAlbum" : "CDPlaylist")
                    return try context.fetch(request).map { (source: $0.value(forKey: "sourceCompositeKey") as? String, rating: $0.value(forKey: "rating") as? Int16, date: $0.value(forKey: "lastRatedAt") as? Date) }
                }
                let target = try XCTUnwrap(values.first { $0.source == source })
                let sibling = try XCTUnwrap(values.first { $0.source == siblingSource })
                XCTAssertEqual(target.rating, failure == "none" ? 10 : 4)
                XCTAssertEqual(shownRating(), failure == "none" ? .favorite : .disliked, "The stale copy shows the saved choice")
                let ratedElsewhere = Album(id: "shared", key: "shared", title: "Mix", lastRatedAt: Date(timeIntervalSince1970: 5678), rating: 0, sourceCompositeKey: source)
                XCTAssertEqual(coordinator.rating(for: ratedElsewhere), .unrated, "A rating made elsewhere replaces the choice")
                if failure != "none" { XCTAssertEqual(target.date, previousDate) }
                XCTAssertEqual(sibling.rating, 4)
                XCTAssertEqual(sibling.date, previousDate)
            }
        }
    }

    func testSavedRatingDiscardsOlderQueuedRatingsForThatItemOnly() async throws {
        let stack = CoreDataStack.inMemory()
        let source = "plex:account-1:server-1:lib-1"
        func queued(_ id: String, ratingKey: String, kind: CollectionRatingKind) throws -> CDPendingMutation {
            let mutation = CDPendingMutation(context: stack.viewContext)
            mutation.id = id
            mutation.type = CDPendingMutation.MutationType.collectionRating.rawValue
            mutation.status = CDPendingMutation.MutationStatus.pending.rawValue
            mutation.createdAt = Date()
            mutation.payload = try JSONEncoder().encode(CollectionRatingMutationPayload(
                ratingKey: ratingKey, sourceCompositeKey: source, kind: kind, rating: 10
            ))
            mutation.sourceCompositeKey = source
            return mutation
        }
        let repository = RecordingPendingMutationRepository(pending: [
            try queued("older", ratingKey: "album-1", kind: .album),
            try queued("other-album", ratingKey: "album-2", kind: .album),
            try queued("other-kind", ratingKey: "album-1", kind: .playlist)
        ])
        let provider = makeRecordingPlaylistProvider(libraryID: "lib-1")
        let sync = makeSyncCoordinator(providers: [provider])
        sync.networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        await sync.handleAppWillEnterForeground()
        let neverConnectedQueueMonitor = NetworkMonitor(defaults: .isolated())
        neverConnectedQueueMonitor.injectNetworkStateForTesting(.unknown, debounced: false)
        let coordinator = MutationCoordinator(
            repository: repository, coreDataStack: stack, toastCenter: ToastCenter(),
            networkMonitor: neverConnectedQueueMonitor, syncCoordinator: sync
        )
        let album = Album(id: "album-1", key: "album-1", title: "Mix", sourceCompositeKey: source)

        await provider.setMutationError(PlexAPIError.httpError(statusCode: 403))
        _ = try? await coordinator.rateAlbum(album, rating: 2)
        XCTAssertEqual(repository.deletedIDs, [], "A failed save keeps the queued rating")

        await provider.setMutationError(nil)
        let outcome = try await coordinator.rateAlbum(album, rating: 2)
        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(repository.deletedIDs, ["older"])
    }
}
