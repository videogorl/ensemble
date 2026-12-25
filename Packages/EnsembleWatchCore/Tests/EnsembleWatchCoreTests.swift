import AVFoundation
import XCTest
import Combine
import EnsembleCloud
import EnsembleDomain
import EnsemblePersistence
@testable import EnsemblePlex
import MediaPlayer
@testable import EnsembleWatchCore

final class EnsembleWatchCoreTests: XCTestCase {
    /// The Songs list's sections are the shared Watch order split into runs of one index letter, so the list, its
    /// letters and the queue a tapped song starts all agree.
    func testSongSectionsSplitTheSharedOrderByIndexLetter() {
        let titles = ["beta", "The Alpha", "12 Bars", "Ångström", "alpha two", "Bravo"]
        let tracks = titles.enumerated().map { EnsembleTrack(id: "\($0.offset)", title: $0.element, sourceKey: "plex:a:s:l") }
        for order in [EnsembleCompanionCollection.Order.indexedTitleAscending, .indexedTitleDescending] {
            let sections = WatchSongSection.sections(tracks, order: order)
            let arranged = EnsembleCompanionCollection.arranged(
                tracks, order: order, favoritesOnly: false, id: \.id, title: \.title, artist: \.artistName, isFavorite: { _ in false }
            )
            XCTAssertEqual(sections.flatMap(\.tracks).map(\.title), arranged.map(\.title), "\(order)")
            XCTAssertEqual(Set(sections.map(\.letter)).count, sections.count, "each letter is one section (\(order))")
            XCTAssertTrue(sections.allSatisfy { section in
                section.tracks.allSatisfy { $0.title.ensembleIndexingLetter == section.letter }
            })
        }
    }

    func testLibraryFlagEntryDecodesFromAppKVSShape() throws {
        let data = """
        [{"key":"account:server:3","isEnabled":true,"updatedAt":42}]
        """.data(using: .utf8)!

        let entries = try JSONDecoder().decode([EnsembleLibraryFlagEntry].self, from: data)

        XCTAssertEqual(entries, [
            EnsembleLibraryFlagEntry(key: "account:server:3", isEnabled: true, updatedAt: 42)
        ])
    }

    func testWatchCatalogStorePersistsLibraryFlagsInStableOrder() {
        let suiteName = "EnsembleWatchCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = WatchCatalogStore(defaults: defaults)

        store.saveLibraryFlags([
            "account:server:2": false,
            "account:server:1": true
        ])

        XCTAssertEqual(store.loadLibraryFlags(), [
            "account:server:1": true,
            "account:server:2": false
        ])
    }

    func testWatchPreferenceDecodingPreservesMissingPinsAndAcceptsDuplicateFlags() throws {
        XCTAssertNil(WatchCloudPreferenceStore.decodePinnedReferences(nil))
        XCTAssertEqual(
            WatchCloudPreferenceStore.decodePinnedReferences(try JSONEncoder().encode([WatchPinnedReference]())),
            []
        )

        let suiteName = "EnsembleWatchCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(try JSONEncoder().encode([
            EnsembleLibraryFlagEntry(key: "library", isEnabled: false),
            EnsembleLibraryFlagEntry(key: "library", isEnabled: true)
        ]), forKey: "ensemble.watch.libraryFlags")

        XCTAssertEqual(WatchCatalogStore(defaults: defaults).loadLibraryFlags(), ["library": true])
    }

    func testWatchCatalogStorePersistsCatalogRowsAndLoadsHomeOnly() async throws {
        let suiteName = "EnsembleWatchCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let store = WatchCatalogStore(
            defaults: defaults,
            coreDataStack: .inMemory()
        )
        let pin = makeSummary(id: "pin", sourceKey: "plex:account:server:1")
        let album = makeSummary(id: "album", sourceKey: "plex:account:server:1")
        let snapshot = EnsemblePlexCatalogSnapshot(
            libraries: [
                EnsembleLibraryReference(id: "1", key: "1", title: "Music", isEnabled: true),
                EnsembleLibraryReference(id: "3", key: "3", title: "Music", isEnabled: true)
            ],
            pins: [pin],
            albums: [album],
            artists: [],
            playlists: [],
            recentlyAdded: [album],
            tracks: [makeTrack(id: "track")]
        )

        try await store.saveSnapshot(snapshot)
        let loaded = try await store.loadSnapshot()
        let home = try await store.loadHomeSnapshot()

        XCTAssertNil(defaults.data(forKey: "ensemble.watch.catalogSnapshot"))
        XCTAssertEqual(loaded, snapshot)
        XCTAssertEqual(home?.pins, [pin])
        XCTAssertEqual(home?.recentlyAdded, [album])
        XCTAssertEqual(home?.albums, [])
        XCTAssertEqual(home?.tracks, [])
    }

    func testWatchCatalogKeepsUnreportedRowsUntilTheSourceIsComplete() async throws {
        let store = WatchCatalogStore(defaults: .standard, coreDataStack: .inMemory())
        let server = "plex:a:s"
        let library = server + ":1"
        let other = server + ":2"
        var playlists = [
            EnsembleMediaSummary(id: "p", kind: .playlist, title: "Old", sourceKey: server),
            EnsembleMediaSummary(id: "q", kind: .playlist, title: "Keep", sourceKey: server),
        ]
        var genres = [library, other].map { EnsembleGenreSummary(id: "g", title: "Rock", sourceKey: $0) }
        func saveAndReload() async throws -> EnsemblePlexCatalogSnapshot {
            try await store.saveSnapshot(
                EnsemblePlexCatalogSnapshot(
                    libraries: [], pins: [], albums: [], artists: [], playlists: playlists, recentlyAdded: [],
                    genres: genres
                ))
            let loaded = try await store.loadSnapshot()
            return try XCTUnwrap(loaded)
        }

        let cached = try await saveAndReload()
        playlists = cached.playlists
        genres = cached.genres
        let renamed = EnsembleMediaSummary(id: "p", kind: .playlist, title: "New", sourceKey: server)
        EnsemblePlexCatalogService.mergeCatalogRows(&playlists, updates: [renamed], complete: false) {
            $0.sourceKey == server
        }
        EnsemblePlexCatalogService.mergeCatalogRows(&genres, updates: [], complete: false) { $0.sourceKey == library }
        let partial = try await saveAndReload()
        XCTAssertEqual(partial.playlists.map(\.title), ["Keep", "New"])
        XCTAssertEqual(Set(partial.genres.map(\.sourceKey)), [library, other])

        EnsemblePlexCatalogService.mergeCatalogRows(&playlists, updates: [], complete: true) { $0.sourceKey == server }
        let jazz = EnsembleGenreSummary(id: "j", title: "Jazz", sourceKey: library)
        EnsemblePlexCatalogService.mergeCatalogRows(&genres, updates: [jazz], complete: true) {
            $0.sourceKey == library
        }
        let complete = try await saveAndReload()
        XCTAssertTrue(complete.playlists.isEmpty)
        XCTAssertEqual(complete.genres.filter { $0.sourceKey == library }, [jazz])
        XCTAssertEqual(complete.genres.filter { $0.sourceKey == other }.map(\.id), ["g"])
    }

    func testWatchPlaybackQueueStoreRoundTripsAllQueueState() {
        let suiteName = "EnsembleWatchCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = WatchPlaybackQueueStore(defaults: defaults)
        let item = WatchQueueItem(
            id: "current",
            track: makeTrack(id: "track"),
            source: .continuePlaying
        )
        let snapshot = WatchPlaybackQueueSnapshot(
            queue: [item],
            originalQueue: [item],
            history: [item],
            currentIndex: 0,
            currentTime: 42,
            isShuffleEnabled: true,
            repeatMode: .one,
            isAutoplayEnabled: true,
            hasUserQueueEdits: true
        )

        store.save(snapshot)

        XCTAssertEqual(store.load(), snapshot)
    }

    func testWatchPlaybackQueueStoreMigratesDefaultsToAtomicFile() throws {
        let suiteName = "EnsembleWatchCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
        let snapshotURL = directory.appendingPathComponent("queue.json")
        let item = WatchQueueItem(track: makeTrack(id: "track"))
        let snapshot = WatchPlaybackQueueSnapshot(queue: [item], currentIndex: 0)
        defaults.set(try JSONEncoder().encode(snapshot), forKey: "ensemble.watch.playbackQueue")
        let store = WatchPlaybackQueueStore(defaults: defaults, snapshotURL: snapshotURL)

        XCTAssertEqual(store.load(), snapshot)
        XCTAssertNil(defaults.data(forKey: "ensemble.watch.playbackQueue"))
        XCTAssertEqual(
            try JSONDecoder().decode(WatchPlaybackQueueSnapshot.self, from: Data(contentsOf: snapshotURL)),
            snapshot
        )
    }

    func testWatchPlaybackQueuePersistenceDropsOnlyFutureAutoplayItems() {
        let manual = makeTrack(id: "manual")
        let currentAutoplay = makeTrack(id: "current-autoplay")
        let futureAutoplay = makeTrack(id: "future-autoplay")
        var queue = WatchPlaybackQueue()

        _ = queue.replace(with: [manual, currentAutoplay])
        queue.appendAutoplay([futureAutoplay])
        _ = queue.advance()

        let persisted = queue.snapshotForPersistence()

        XCTAssertEqual(persisted.queue.map(\.track.id), ["manual", "current-autoplay"])
        XCTAssertEqual(persisted.originalQueue.map(\.track.id), ["manual", "current-autoplay"])
        XCTAssertEqual(persisted.currentIndex, 1)
        XCTAssertTrue(persisted.isAutoplayEnabled == false)
    }

    func testWatchSourceLibraryFlagKeyMatchesAppKVSShape() {
        XCTAssertEqual(
            WatchSourceLibraryRow.flagKey(accountId: "account", serverId: "server", libraryKey: "3"),
            "account:server:3"
        )
    }

    func testFilteredSnapshotRemovesDisabledLibraryMediaEverywhere() {
        let selectedLibrary = makeLibrary(accountId: "account", serverId: "server", libraryKey: "3")
        let disabledSourceKey = "plex:account:server:5"
        let selectedSourceKey = selectedLibrary.sourceKey
        let snapshot = EnsemblePlexCatalogSnapshot(
            fetchedAt: Date(timeIntervalSince1970: 1_000),
            libraries: [
                EnsembleLibraryReference(id: "3", key: "3", title: "Music", isEnabled: true),
                EnsembleLibraryReference(id: "5", key: "5", title: "Podcasts", isEnabled: true)
            ],
            pins: [
                makeSummary(id: "pin-selected", sourceKey: selectedSourceKey),
                makeSummary(id: "pin-disabled", sourceKey: disabledSourceKey)
            ],
            albums: [
                makeSummary(id: "album-selected", sourceKey: selectedSourceKey),
                makeSummary(id: "album-disabled", sourceKey: disabledSourceKey)
            ],
            artists: [
                makeSummary(id: "artist-selected", sourceKey: selectedSourceKey),
                makeSummary(id: "artist-disabled", sourceKey: disabledSourceKey)
            ],
            playlists: [
                makeSummary(id: "playlist-selected", sourceKey: selectedSourceKey),
                makeSummary(id: "playlist-disabled", sourceKey: disabledSourceKey)
            ],
            recentlyAdded: [
                makeSummary(id: "recent-selected", sourceKey: selectedSourceKey),
                makeSummary(id: "recent-disabled", sourceKey: disabledSourceKey)
            ]
        )

        let filtered = WatchExperienceModel.filteredSnapshot(snapshot, for: [selectedLibrary])

        XCTAssertEqual(filtered.libraries.map(\.key), ["3"])
        XCTAssertEqual(filtered.pins.map(\.id), ["pin-selected"])
        XCTAssertEqual(filtered.albums.map(\.id), ["album-selected"])
        XCTAssertEqual(filtered.artists.map(\.id), ["artist-selected"])
        XCTAssertEqual(filtered.playlists.map(\.id), ["playlist-selected"])
        XCTAssertEqual(filtered.recentlyAdded.map(\.id), ["recent-selected"])
    }

    func testFilteredSnapshotClearsEverythingWhenNoLibrariesAreSelected() {
        let snapshot = EnsemblePlexCatalogSnapshot(
            libraries: [EnsembleLibraryReference(id: "3", key: "3", title: "Music", isEnabled: true)],
            pins: [makeSummary(id: "pin", sourceKey: "plex:account:server:3")],
            albums: [makeSummary(id: "album", sourceKey: "plex:account:server:3")],
            artists: [makeSummary(id: "artist", sourceKey: "plex:account:server:3")],
            playlists: [makeSummary(id: "playlist", sourceKey: "plex:account:server:3")],
            recentlyAdded: [makeSummary(id: "recent", sourceKey: "plex:account:server:3")]
        )

        let filtered = WatchExperienceModel.filteredSnapshot(snapshot, for: [])

        XCTAssertTrue(filtered.libraries.isEmpty)
        XCTAssertTrue(filtered.pins.isEmpty)
        XCTAssertTrue(filtered.albums.isEmpty)
        XCTAssertTrue(filtered.artists.isEmpty)
        XCTAssertTrue(filtered.playlists.isEmpty)
        XCTAssertTrue(filtered.recentlyAdded.isEmpty)
    }

    func testFilteredSnapshotCollapsesLegacyPerLibraryPlaylistCopiesToServerScope() {
        let firstLibrary = makeLibrary(accountId: "account", serverId: "server", libraryKey: "3")
        let secondLibrary = makeLibrary(accountId: "account", serverId: "server", libraryKey: "5")
        let snapshot = EnsemblePlexCatalogSnapshot(
            libraries: [],
            pins: [],
            albums: [],
            artists: [],
            playlists: [
                makeSummary(id: "playlist", sourceKey: firstLibrary.sourceKey),
                makeSummary(id: "playlist", sourceKey: secondLibrary.sourceKey)
            ],
            recentlyAdded: []
        )

        let filtered = WatchExperienceModel.filteredSnapshot(
            snapshot,
            for: [firstLibrary, secondLibrary]
        )

        XCTAssertEqual(filtered.playlists.map(\.id), ["playlist"])
        XCTAssertEqual(filtered.playlists.map(\.sourceKey), ["plex:account:server"])
    }

    func testHiddenMediaUsesExactIdentityAndCascadesFromArtistsAndAlbums() {
        let sourceKey = "plex:account:server:3"
        let artist = HiddenMediaIdentity(kind: .artist, itemID: "artist", sourceCompositeKey: sourceKey)
        let album = HiddenMediaIdentity(kind: .album, itemID: "album", sourceCompositeKey: sourceKey)
        let playlist = HiddenMediaIdentity(kind: .playlist, itemID: "playlist", sourceCompositeKey: sourceKey)
        let hiddenTrack = HiddenMediaIdentity(kind: .track, itemID: "track", sourceCompositeKey: sourceKey)
        let albumSummary = EnsembleMediaSummary(
            id: "album",
            kind: .album,
            title: "Album",
            artistID: "artist",
            sourceKey: sourceKey
        )
        let track = EnsembleTrack(
            id: "track",
            title: "Track",
            albumID: "album",
            artistID: "artist",
            sourceKey: sourceKey
        )
        let playlistSummary = EnsembleMediaSummary(
            id: "playlist",
            kind: .playlist,
            title: "Playlist",
            sourceKey: sourceKey
        )

        XCTAssertTrue(WatchExperienceModel.isHidden(albumSummary, hiddenIdentities: [artist]))
        XCTAssertTrue(WatchExperienceModel.isHidden(albumSummary, hiddenIdentities: [album]))
        XCTAssertTrue(WatchExperienceModel.isHidden(playlistSummary, hiddenIdentities: [playlist]))
        XCTAssertTrue(WatchExperienceModel.isHidden(track, hiddenIdentities: [hiddenTrack]))
        XCTAssertTrue(WatchExperienceModel.isHidden(track, hiddenIdentities: [artist]))
        XCTAssertTrue(WatchExperienceModel.isHidden(track, hiddenIdentities: [album]))
        XCTAssertFalse(WatchExperienceModel.isHidden(track, hiddenIdentities: [
            HiddenMediaIdentity(kind: .artist, itemID: "artist", sourceCompositeKey: "plex:other:source")
        ]))
    }

    func testClockFormatting() {
        XCTAssertEqual(TimeInterval(65).ensembleWatchClockText, "1:05")
    }

    func testPinnedItemsResolveBySourceAndTypeAcrossTheFullSnapshot() {
        let selectedSource = "plex:account:server:3"
        let otherSource = "plex:account:server:5"
        let albums = (1...50).map { makeSummary(id: "album-\($0)", sourceKey: selectedSource) }
        let snapshot = EnsemblePlexCatalogSnapshot(
            libraries: [],
            pins: [],
            albums: albums + [makeSummary(id: "album-50", sourceKey: otherSource)],
            artists: [],
            playlists: [],
            recentlyAdded: []
        )
        let pins = [
            WatchPinnedReference(
                id: "album-50",
                sourceCompositeKey: otherSource,
                type: "album",
                title: "Pinned Album"
            ),
            WatchPinnedReference(
                id: "album-49",
                sourceCompositeKey: selectedSource,
                type: "artist",
                title: "Wrong Type"
            )
        ]

        let resolved = WatchExperienceModel.resolvedPinnedItems(pins, in: snapshot)

        XCTAssertEqual(resolved.map(\.sourceKey), [otherSource])
        XCTAssertEqual(resolved.map(\.id), ["album-50"])
    }

    func testPinnedItemsHaveNoWatchDisplayCap() {
        let sourceKey = "plex:account:server:3"
        let albums = (1...13).map { makeSummary(id: "album-\($0)", sourceKey: sourceKey) }
        let snapshot = EnsemblePlexCatalogSnapshot(
            libraries: [],
            pins: [],
            albums: albums,
            artists: [],
            playlists: [],
            recentlyAdded: []
        )
        let pins = albums.map {
            WatchPinnedReference(id: $0.id, sourceCompositeKey: sourceKey, type: "album", title: $0.title)
        }

        XCTAssertEqual(WatchExperienceModel.resolvedPinnedItems(pins, in: snapshot).count, 13)
    }

    func testPlaybackStatusMessagesFollowPauseAndResume() {
        XCTAssertEqual(WatchExperienceModel.playbackStatusMessage(for: .playing), "Playing on Apple Watch")
        XCTAssertEqual(WatchExperienceModel.playbackStatusMessage(for: .paused), "Paused on Apple Watch")
        XCTAssertEqual(WatchExperienceModel.playbackStatusMessage(for: .idle), "Ready")
    }

    @MainActor
    func testNowPlayingInfoPublishesTrackPlaybackAndQueueMetadata() {
        let track = EnsembleTrack(
            id: "track",
            title: "Track",
            artistName: "Artist",
            albumTitle: "Album",
            duration: 180,
            sourceKey: "plex:account:server:3"
        )
        let info = WatchPlaybackController.nowPlayingInfo(
            for: track,
            status: .playing,
            elapsedTime: 12,
            queueIndex: 2,
            queueCount: 8
        )

        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, track.title)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 12)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int, 2)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int, 8)
        XCTAssertEqual(
            info[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String,
            "\(track.sourceKey):\(track.id)"
        )
    }

    func testWatchPlaybackQueueStartsAtRequestedTrackAndAdvancesByIndex() {
        let first = makeTrack(id: "first")
        let duplicate = makeTrack(id: "duplicate", playlistItemID: "item")
        let last = makeTrack(id: "last")
        var queue = WatchPlaybackQueue()

        XCTAssertEqual(
            queue.replace(with: [first, duplicate, duplicate, last], startingAt: duplicate)?.id,
            "duplicate"
        )
        XCTAssertEqual(queue.currentIndex, 1)
        XCTAssertEqual(queue.nextTrack?.id, "duplicate")
        XCTAssertEqual(queue.advance()?.id, "duplicate")
        XCTAssertEqual(queue.currentIndex, 2)
        XCTAssertEqual(queue.advance()?.id, "last")
        XCTAssertFalse(queue.canAdvance)
        XCTAssertNil(queue.advance())
        XCTAssertEqual(queue.movePrevious()?.id, "duplicate")
    }

    @MainActor
    func testWatchPlaybackControllerAutomaticallyAdvancesToPreloadedTrack() async throws {
        let playback = WatchPlaybackController()
        let first = makeTrack(id: "first")
        let second = makeTrack(id: "second")
        let inserted = makeTrack(id: "inserted")
        var queue = WatchPlaybackQueue()
        _ = queue.replace(with: [first, second])
        let audioURL = try makeSilentAudioFile()
        defer { try? FileManager.default.removeItem(at: audioURL) }
        let advanced = expectation(description: "Preloaded track became current")
        playback.playbackAdvancedHandler = { track in
            XCTAssertEqual(track.id, inserted.id)
            advanced.fulfill()
        }
        defer { playback.stop() }

        playback.play(track: first, url: audioURL)
        XCTAssertTrue(playback.preload(track: second, url: audioURL))
        queue.insert([inserted], source: .upNext, playNext: true)
        let next = try XCTUnwrap(queue.nextTrackForPreload)
        XCTAssertTrue(playback.reconcilePreload(with: next))
        XCTAssertTrue(playback.preload(track: next, url: audioURL))
        await fulfillment(of: [advanced], timeout: 3)
        XCTAssertEqual(playback.currentTrack?.id, inserted.id)
    }

    @MainActor
    func testWatchRepeatOneAndReplayAfterQueueEnds() async throws {
        let playback = WatchPlaybackController()
        let first = makeTrack(id: "first")
        let second = makeTrack(id: "second")
        var queue = WatchPlaybackQueue()
        _ = queue.replace(with: [first, second])
        let audioURL = try makeSilentAudioFile()
        defer { try? FileManager.default.removeItem(at: audioURL) }
        defer { playback.stop() }

        playback.play(track: first, url: audioURL)
        XCTAssertTrue(playback.preload(track: second, url: audioURL))
        queue.setRepeatMode(.one)
        XCTAssertEqual(queue.advanceDecision(for: .naturalEnd), .repeatCurrent)
        XCTAssertEqual(queue.advanceDecision(for: .next), .item(index: 1, wrapped: false))
        XCTAssertNil(queue.nextTrackForPreload)
        XCTAssertFalse(playback.reconcilePreload(with: queue.nextTrackForPreload))
        playback.playbackAdvancedHandler = { _ in XCTFail("Repeat One advanced to another track") }

        let repeated = expectation(description: "Repeat One reloads the exhausted item")
        let settled = expectation(description: "The last item settles at the start")
        playback.resumeHandler = {
            XCTAssertEqual(playback.currentTrack?.id, first.id)
            XCTAssertEqual(playback.currentTime, 0)
            repeated.fulfill()
            playback.play(track: first, url: audioURL)
        }
        playback.playbackEndedHandler = {
            if queue.repeatMode == .one {
                queue.setRepeatMode(.off)
                _ = queue.replace(with: [first])
                playback.restart()
            } else {
                XCTAssertEqual(queue.advanceDecision(for: .naturalEnd), .endOfQueue)
                playback.settleAtStart()
                settled.fulfill()
            }
        }
        defer {
            playback.playbackEndedHandler = nil
            playback.resumeHandler = nil
        }
        await fulfillment(of: [repeated, settled], timeout: 3, enforceOrder: true)
        XCTAssertEqual(playback.status, .paused)
        XCTAssertEqual(playback.currentTime, 0)

        var resumed = false
        playback.resumeHandler = { resumed = true }
        playback.togglePlayPause()
        XCTAssertTrue(resumed)
    }

    private func makeSilentAudioFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 800))
        silence.frameLength = 800
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: silence)
        return url
    }

    func testWatchPlaybackQueueShufflePreservesEveryTrack() {
        let tracks = (1...12).map { makeTrack(id: "track-\($0)") }
        var queue = WatchPlaybackQueue()

        XCTAssertNotNil(queue.replace(with: tracks, shuffled: true))
        XCTAssertEqual(queue.currentIndex, 0)
        XCTAssertEqual(Set(queue.tracks.map(\.id)), Set(tracks.map(\.id)))

        var playedTrackIDs = [queue.currentTrack?.id].compactMap { $0 }
        while let track = queue.advance() {
            playedTrackIDs.append(track.id)
        }
        XCTAssertEqual(Set(playedTrackIDs), Set(tracks.map(\.id)))
        XCTAssertEqual(playedTrackIDs.count, tracks.count)
    }

    func testWatchPlaybackQueueSetsSystemModesIdempotently() {
        var queue = WatchPlaybackQueue()
        _ = queue.replace(with: (1...4).map { makeTrack(id: "track-\($0)") })

        XCTAssertTrue(queue.setShuffleEnabled(true))
        let shuffledIDs = queue.tracks.map(\.id)
        XCTAssertFalse(queue.setShuffleEnabled(true))
        XCTAssertEqual(queue.tracks.map(\.id), shuffledIDs)

        XCTAssertTrue(queue.setRepeatMode(.one))
        XCTAssertFalse(queue.setRepeatMode(.one))
        XCTAssertEqual(queue.repeatMode, .one)
    }

    func testWatchShuffleKeepsSelectedAutoplayCurrentExactlyOnce() {
        var queue = WatchPlaybackQueue()
        _ = queue.replace(with: [makeTrack(id: "manual")])
        queue.appendAutoplay([
            makeTrack(id: "current-auto"),
            makeTrack(id: "future-auto")
        ])
        _ = queue.select(index: 1)

        queue.toggleShuffle()

        XCTAssertEqual(queue.currentTrack?.id, "current-auto")
        XCTAssertEqual(queue.tracks.filter { $0.id == "current-auto" }.count, 1)
        XCTAssertEqual(Set(queue.tracks.map(\.id)), ["current-auto", "future-auto"])
    }

    func testWatchAutoplayTopsUpOnlyTheLookaheadShortfall() {
        var queue = WatchPlaybackQueue()
        _ = queue.replace(with: [makeTrack(id: "seed")])

        queue.appendAutoplay((1...10).map { makeTrack(id: "first-\($0)") })
        XCTAssertEqual(queue.tracks.count, 6)

        _ = queue.advance()
        queue.appendAutoplay((1...10).map { makeTrack(id: "second-\($0)") })
        XCTAssertEqual(queue.tracks.count, 7)
        XCTAssertEqual(queue.tracks.last?.id, "second-1")
    }

    func testWatchPlaylistGroupsMergeRegularSourcesButKeepSmartPlaylistsSeparate() {
        let playlists = [
            EnsembleMediaSummary(id: "a", kind: .playlist, title: "Café Mix", sourceKey: "plex:a:s1", isSmart: false),
            EnsembleMediaSummary(id: "b", kind: .playlist, title: " CAFE  MIX ", sourceKey: "plex:a:s2", isSmart: false),
            EnsembleMediaSummary(id: "c", kind: .playlist, title: "Cafe Mix", sourceKey: "plex:a:s3", isSmart: true)
        ]

        let groups = WatchPlaylistGroup.grouped(playlists)

        XCTAssertEqual(groups.map { $0.playlists.map(\.id) }, [["a", "b"], ["c"]])
        XCTAssertEqual(WatchExperienceModel.mergedPinnedItems(playlists).map(\.id), ["a", "c"])
        XCTAssertEqual(WatchExperienceModel.trackLoadStatus(trackCount: 4, failureCount: 1), "Some sources unavailable.")
    }

    func testWatchArtistGroupsUseTheSharedTypographicIdentity() {
        for names in [["Guns N’ Roses", "GUNS N' ROSES"], ["half•alive", "half·alive", "half-alive"]] {
            let artists = names.enumerated().map { index, name in
                EnsembleMediaSummary(id: "\(index)", kind: .artist, title: name, sourceKey: "plex:a:s:\(index)")
            }
            let groups = WatchMediaGroup.grouped(artists)
            XCTAssertEqual(groups.map { $0.items.map(\.id) }, [artists.map(\.id)])
            XCTAssertEqual(groups.first?.id, "merged:artist:\(EnsembleMergeIdentity.normalizedArtist(names[0])!)")
            XCTAssertEqual(WatchExperienceModel.mergedPinnedItems(artists).map(\.id), ["0"])
        }
    }

    func testWatchAlbumGroupsUseSyncedIdentityAndSourceOrder() {
        let plex = EnsembleMediaSummary(
            id: "plex",
            kind: .album,
            title: "Synthetica Deluxe Edition",
            subtitle: "Metric",
            sourceKey: "plex:a:s1",
            year: 2012
        )
        let apple = EnsembleMediaSummary(
            id: "apple",
            kind: .album,
            title: "Synthetica Deluxe Edition",
            subtitle: "Metric",
            sourceKey: "applemusic:a:catalog",
            year: 2012
        )
        let preferences = EnsembleMergingPreferences(
            mergeAlbums: true,
            preferredSourceKeys: [apple.sourceKey, plex.sourceKey]
        )

        let groups = WatchMediaGroup.grouped([plex, apple], preferences: preferences)

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].items.map(\.id), ["apple", "plex"])
    }

    func testMergedPlaylistIsPinnedOnlyWhenEveryConstituentIsPinned() {
        let playlists = [
            EnsembleMediaSummary(id: "a", kind: .playlist, title: "Mix", sourceKey: "plex:a:s1"),
            EnsembleMediaSummary(id: "b", kind: .playlist, title: "Mix", sourceKey: "plex:a:s2")
        ]

        XCTAssertFalse(WatchExperienceModel.containsPinnedItem(
            playlists,
            pinnedItemIDs: ["plex:a:s1||a"]
        ))
        XCTAssertTrue(WatchExperienceModel.containsPinnedItem(
            playlists,
            pinnedItemIDs: ["plex:a:s1||a", "plex:a:s2||b"]
        ))
        XCTAssertFalse(WatchExperienceModel.containsPinnedItem(playlists, pinnedItemIDs: []))
    }

    @MainActor
    func testCachedCatalogStartsReadyAndRefreshesOnlyWhenStale() async throws {
        let suiteName = "EnsembleWatchCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = WatchCatalogStore(defaults: defaults, coreDataStack: .inMemory())
        let now = Date(timeIntervalSince1970: 10_000)
        let freshSnapshot = EnsemblePlexCatalogSnapshot(
            fetchedAt: now.addingTimeInterval(-599),
            libraries: [],
            pins: [],
            albums: [makeSummary(id: "cached", sourceKey: "plex:account:server:3")],
            artists: [],
            playlists: [],
            recentlyAdded: []
        )
        try await store.saveSnapshot(freshSnapshot)

        let model = WatchExperienceModel(catalogStore: store, playbackQueueStore: WatchPlaybackQueueStore(defaults: defaults))
        let ready = expectation(description: "Cached library ready")
        let observation = model.$bootstrapState.filter { $0 == .ready }.prefix(1).sink { _ in ready.fulfill() }
        model.start()
        await fulfillment(of: [ready], timeout: 3)
        withExtendedLifetime(observation) {}

        XCTAssertEqual(model.bootstrapState, .ready)
        XCTAssertEqual(model.libraryAlbums.map(\.id), ["cached"])
        XCTAssertFalse(WatchExperienceModel.catalogNeedsRefresh(freshSnapshot, now: now))
        XCTAssertTrue(WatchExperienceModel.catalogNeedsRefresh(
            EnsemblePlexCatalogSnapshot(
                fetchedAt: now.addingTimeInterval(-600),
                libraries: [],
                pins: [],
                albums: [],
                artists: [],
                playlists: [],
                recentlyAdded: []
            ),
            now: now
        ))
    }

    @MainActor
    func testCachedPinsAreAvailableBeforeCloudBootstrapCompletes() async throws {
        let suiteName = "EnsembleWatchCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = WatchCatalogStore(defaults: defaults, coreDataStack: .inMemory())
        let pinnedAlbum = makeSummary(id: "pinned", sourceKey: "plex:account:server:3")
        try await store.saveSnapshot(EnsemblePlexCatalogSnapshot(
            libraries: [],
            pins: [pinnedAlbum],
            albums: [pinnedAlbum],
            artists: [],
            playlists: [],
            recentlyAdded: []
        ))

        let model = WatchExperienceModel(catalogStore: store, playbackQueueStore: WatchPlaybackQueueStore(defaults: defaults))
        let ready = expectation(description: "Cached pins ready")
        let observation = model.$pinnedItemIDs.filter { !$0.isEmpty }.prefix(1).sink { _ in ready.fulfill() }
        model.start()
        await fulfillment(of: [ready], timeout: 3)
        withExtendedLifetime(observation) {}

        XCTAssertTrue(model.isPinned(pinnedAlbum))
    }

    func testRefreshKeepsLastGoodCatalogUntilSelectedContentArrives() {
        let cachedAlbum = makeSummary(id: "cached", sourceKey: "plex:account:server:3")
        let cached = EnsemblePlexCatalogSnapshot(
            libraries: [],
            pins: [cachedAlbum],
            albums: [cachedAlbum],
            artists: [],
            playlists: [],
            recentlyAdded: []
        )
        let empty = EnsemblePlexCatalogSnapshot(
            libraries: [],
            pins: [],
            albums: [],
            artists: [],
            playlists: [],
            recentlyAdded: []
        )

        XCTAssertEqual(
            WatchExperienceModel.snapshotDuringRefresh(previous: cached, selected: empty),
            cached
        )
        XCTAssertEqual(
            WatchExperienceModel.snapshotDuringRefresh(previous: empty, selected: cached),
            cached
        )
    }

    func testDetailCachePreservesSourceIdentityOrderDuplicatesAndEmptyResults() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WatchDetailStore(directory: directory)
        let first = WatchDetailStore.key(source: "plex:a:server", kind: "playlist", id: "1")
        let other = WatchDetailStore.key(source: "plex:b:server", kind: "playlist", id: "1")
        let tracks = [makeTrack(id: "2"), makeTrack(id: "1"), makeTrack(id: "2")]
        try await store.save(tracks, key: first)
        let reopened = WatchDetailStore(directory: directory)
        let restored = await reopened.load(key: first)
        XCTAssertEqual(restored?.tracks, tracks)
        let missing = await reopened.load(key: other)
        XCTAssertNil(missing)
        try await store.save([], key: first)
        let empty = await reopened.load(key: first)
        XCTAssertEqual(empty?.tracks, [])
    }

    func testQueueCheckpointPreservesStructureAndRejectsOldItemPosition() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("queue.json")
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = WatchPlaybackQueueStore(defaults: defaults, snapshotURL: url)
        let item = WatchQueueItem(track: makeTrack(id: "track"))
        let snapshot = WatchPlaybackQueueSnapshot(queue: [item], currentIndex: 0, currentTime: 5)
        store.saveAsync(snapshot)
        _ = await store.loadAsync()
        let structure = try Data(contentsOf: url)
        store.checkpoint(itemID: item.id, time: 42)
        let restored = await store.loadAsync()
        XCTAssertEqual(restored?.currentTime, 42)
        XCTAssertEqual(try Data(contentsOf: url), structure)
        XCTAssertEqual(WatchPlaybackQueueStore(defaults: defaults, snapshotURL: url).load()?.currentTime, 42)
        store.checkpoint(itemID: "old-item", time: 99)
        let stale = await store.loadAsync()
        XCTAssertEqual(stale?.currentTime, 5)
        store.saveAsync(snapshot)
        let reset = await store.loadAsync()
        XCTAssertEqual(reset, snapshot)
    }

    func testCachedSourceSelectionRetainsUnavailableSourcesAndHonorsDisabledLibraries() {
        let first = makeSummary(id: "1", sourceKey: "plex:a:server:3")
        let second = makeSummary(id: "1", sourceKey: "plex:b:server:3")
        let playlist = EnsembleMediaSummary(id: "p", kind: .playlist, title: "Playlist", sourceKey: "plex:a:server")
        let snapshot = EnsemblePlexCatalogSnapshot(libraries: [], pins: [first, second], albums: [first, second],
            artists: [], playlists: [playlist], recentlyAdded: [])
        let visible = WatchExperienceModel.cachedVisibleSnapshot(snapshot, flags: ["a:server:3": false])
        XCTAssertEqual(visible.albums, [second])
        XCTAssertEqual(visible.pins, [second])
        XCTAssertTrue(visible.playlists.isEmpty)
    }

    func testHiddenMediaStateSurvivesStoreRecreationAndExplicitEmpty() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("hidden.json")
        let store = WatchHiddenMediaCloudStore(settings: SettingsCloudStore(directory: directory, isEnabled: false), cacheURL: url)
        let identities: Set<HiddenMediaIdentity> = [.init(kind: .album, itemID: "album", sourceCompositeKey: "plex:a:s:3")]
        try await store.save(identities)
        let restored = await WatchHiddenMediaCloudStore(settings: SettingsCloudStore(directory: directory, isEnabled: false), cacheURL: url).cachedIdentities()
        XCTAssertEqual(restored, identities)
        try await store.save([])
        let empty = await WatchHiddenMediaCloudStore(settings: SettingsCloudStore(directory: directory, isEnabled: false), cacheURL: url).cachedIdentities()
        XCTAssertTrue(empty.isEmpty)
    }

    private func makeLibrary(
        accountId: String,
        serverId: String,
        libraryKey: String
    ) -> EnsemblePlexLibrary {
        let account = EnsembleAccountCredential(accountId: accountId, authToken: "token")
        let server = EnsemblePlexServer(
            account: account,
            id: serverId,
            name: "Server",
            token: "server-token",
            url: "https://example.com",
            connections: [],
            libraries: [
                EnsembleLibraryReference(id: libraryKey, key: libraryKey, title: "Music", isEnabled: true)
            ]
        )
        return EnsemblePlexLibrary(server: server, id: libraryKey, key: libraryKey, title: "Music")
    }

    private func makeSummary(id: String, sourceKey: String) -> EnsembleMediaSummary {
        EnsembleMediaSummary(
            id: id,
            kind: .album,
            title: id,
            sourceKey: sourceKey
        )
    }

    private func makeTrack(id: String, playlistItemID: String? = nil) -> EnsembleTrack {
        EnsembleTrack(
            id: id,
            playlistItemID: playlistItemID,
            title: id,
            sourceKey: "plex:account:server:3"
        )
    }
}
