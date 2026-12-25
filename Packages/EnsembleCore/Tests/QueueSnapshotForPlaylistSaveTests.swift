@testable import EnsembleCore
import EnsemblePersistence
import Foundation
import XCTest

/// "Save Queue as Playlist" takes `NowPlayingViewModel.queueSnapshotForPlaylistSave()`: history, then the current
/// track, then upcoming (autoplay tracks included), each track once. These drive the real view model over a real
/// PlaybackService holding in-memory state; nothing is played.
@MainActor
final class QueueSnapshotForPlaylistSaveTests: XCTestCase {
    private static let plexOne = "plex:account-1:server-1:1"
    private static let plexTwo = "plex:account-2:server-2:1"
    private static let appleMusic = MusicSourceIdentifier.appleMusic.compositeKey

    private var temporaryURLs: [URL] = []

    override func tearDown() {
        temporaryURLs.forEach { try? FileManager.default.removeItem(at: $0) }
        temporaryURLs = []
        super.tearDown()
    }

    // MARK: - Ordering and queue positions

    func testSnapshotIsHistoryThenCurrentThenUpcoming() async {
        let harness = await makeHarness()
        let history = [plex("h1"), plex("h2")]
        let current = plex("current")
        let upcoming = [plex("u1"), plex("u2")]
        // Replacing the queue leaves history that is no longer in the queue.
        await harness.load(
            queue: [current] + upcoming,
            index: 0,
            history: history
        )

        XCTAssertEqual(harness.snapshotIDs(), ["h1", "h2", "current", "u1", "u2"])

        // Played items normally stay in the queue before the current index as well; they are listed once.
        await harness.load(queue: history + [current] + upcoming, index: 2, history: history)
        XCTAssertEqual(harness.snapshotIDs(), ["h1", "h2", "current", "u1", "u2"])
    }

    func testQueueLongerThanOneHundredSongsSavesInFull() async {
        let harness = await makeHarness()
        let tracks = (0 ..< 150).map { plex("t\($0)") }
        await harness.load(queue: tracks, index: 120, history: Array(tracks[..<120]))

        XCTAssertEqual(harness.snapshotIDs(), tracks.map(\.id))
    }

    func testPlayNextAndPlayLastAppearAtTheirQueuePositions() async {
        let harness = await makeHarness()
        await harness.load(queue: [plex("current"), plex("q1"), plex("q2")], index: 0)

        harness.service.playLast(plex("last"))
        harness.service.playNext(plex("next"))

        XCTAssertEqual(harness.service.queue.map(\.track.id), ["current", "next", "q1", "q2", "last"])
        await harness.settle()
        XCTAssertEqual(harness.snapshotIDs(), ["current", "next", "q1", "q2", "last"])
    }

    /// The queue holds only a short lookahead of autoplay tracks, and a Track Radio's station songs are autoplay
    /// rows, so the waiting ones are saved with the rest.
    func testWaitingAutoplayTracksAreSaved() async {
        // "apple-catalog" keys give a playbackIdentity equal to the scoped id; library-backed keys that carry a
        // catalog id give a different one.
        let catalogOnly = Track(id: "cat-1", key: "apple-catalog", title: "cat-1", sourceCompositeKey: Self.appleMusic)
        let libraryWithCatalog = Track(id: "lib-2", key: "apple-library:cat-2", title: "lib-2", sourceCompositeKey: Self.appleMusic)
        XCTAssertNotEqual(libraryWithCatalog.playbackIdentity, libraryWithCatalog.sourceScopedID)

        let harness = await makeHarness()
        await harness.load(
            queue: [plex("current"), plex("q1")],
            autoplay: [plex("auto1"), catalogOnly, libraryWithCatalog],
            index: 0
        )
        XCTAssertEqual(harness.service.queue.map(\.source), [.continuePlaying, .continuePlaying, .autoplay, .autoplay, .autoplay])

        XCTAssertEqual(harness.snapshotIDs(), ["current", "q1", "auto1", "cat-1", "lib-2"])
    }

    /// An autoplay track the user has heard is saved, whether the queue still holds it or autoplay was switched off
    /// afterwards and dropped it.
    func testPlayedAutoplayTrackIsSaved() async {
        for queueStillHoldsPlayedItem in [true, false] {
            let harness = await makeHarness()
            let first = plex("first")
            let played = plex("auto-played")
            let current = plex("current")
            let queueItems = [QueueItem(track: first), QueueItem(track: played, source: .autoplay), QueueItem(track: current)]
            await harness.load(items: queueItems, index: 2, history: Array(queueItems.prefix(2)))
            if !queueStillHoldsPlayedItem {
                harness.service.queue = [queueItems[0], queueItems[2]]
                harness.service.currentQueueIndex = 1
                await harness.settle()
            }

            XCTAssertEqual(
                harness.snapshotIDs(), ["first", "auto-played", "current"],
                "played autoplay track must be saved (still in queue: \(queueStillHoldsPlayedItem))"
            )
        }
    }

    func testRadioQueueSavesItsTracks() async {
        let harness = await makeHarness()
        let radio = (1 ... 4).map { plex("radio\($0)") }
        await harness.load(queue: radio, index: 0)
        harness.service.isAutoplayEnabled = true
        await harness.settle()

        XCTAssertEqual(harness.snapshotIDs(), ["radio1", "radio2", "radio3", "radio4"])
    }

    func testDuplicatesAreSavedOnce() async {
        let harness = await makeHarness()
        let repeated = plex("repeated")
        await harness.load(queue: [plex("current"), repeated, plex("q2"), repeated], index: 0)
        XCTAssertEqual(harness.snapshotIDs(), ["current", "repeated", "q2"])

        // The user adds a track that autoplay had also queued.
        let both = plex("both")
        await harness.load(
            items: [
                QueueItem(track: plex("current")),
                QueueItem(track: both, source: .continuePlaying),
                QueueItem(track: both, source: .autoplay),
            ],
            index: 0
        )
        XCTAssertEqual(harness.snapshotIDs(), ["current", "both"])
    }

    func testMixedSourceQueueKeepsQueueOrderAndLaterQueueEditsDoNotChangeTheSnapshot() async {
        let harness = await makeHarness()
        let queue = [
            plex("a1"),
            plex("b1", source: Self.plexTwo),
            Track(id: "apple", key: "apple-catalog", title: "apple", sourceCompositeKey: Self.appleMusic),
            plex("a2"),
            plex("b2", source: Self.plexTwo),
        ]
        await harness.load(queue: queue, index: 1, history: [queue[0]])

        let snapshot = harness.viewModel.queueSnapshotForPlaylistSave()
        let expected = ["a1", "b1", "apple", "a2", "b2"]
        XCTAssertEqual(snapshot.map(\.id), expected)
        XCTAssertEqual(snapshot.map(\.sourceCompositeKey), [Self.plexOne, Self.plexTwo, Self.appleMusic, Self.plexOne, Self.plexTwo])

        harness.service.removeFromQueue(at: 3)
        harness.service.moveQueueItem(byId: harness.service.queue[2].id, from: 2, to: 3, destinationSource: nil)
        harness.service.clearQueue()
        await harness.settle()
        XCTAssertEqual(snapshot.map(\.id), expected)
    }

    // MARK: - Harness

    @MainActor
    private struct Harness {
        let viewModel: NowPlayingViewModel
        let service: PlaybackService

        func snapshotIDs() -> [String] {
            viewModel.queueSnapshotForPlaylistSave().map(\.id)
        }

        /// Loads queue items (autoplay items are marked auto-generated as the real autoplay refresh does).
        func load(queue tracks: [Track], autoplay: [Track] = [], index: Int, history: [Track] = []) async {
            let items = tracks.map { QueueItem(track: $0) } + autoplay.map { QueueItem(track: $0, source: .autoplay) }
            await load(items: items, index: index, history: history.map { QueueItem(track: $0) })
        }

        func load(items: [QueueItem], index: Int, history: [QueueItem] = []) async {
            service.playbackHistory = []
            for item in history { service.recordToHistory(item) }
            service.queue = items
            service.currentQueueIndex = index
            service.currentTrack = items[index].track
            await settle()
        }

        /// Waits for the view model's projection to catch up with the service.
        func settle() async {
            for _ in 0 ..< 200 {
                if viewModel.queueProjection.queue == service.queue,
                   viewModel.queueProjection.playbackHistory == service.playbackHistory,
                   viewModel.queueProjection.currentQueueIndex == service.currentQueueIndex,
                   viewModel.currentTrack?.id == service.currentTrack?.id {
                    return
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTFail("view model never caught up with the playback service")
        }
    }

    private func plex(_ id: String, source: String? = nil) -> Track {
        Track(id: id, key: "/library/metadata/\(id)", title: id, duration: 100, sourceCompositeKey: source ?? Self.plexOne)
    }

    private func makeHarness() async -> Harness {
        let accountManager = AccountManager(keychain: TestKeychain())
        let networkMonitor = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 1_000,
            monitorQueue: DispatchQueue(label: "test.queue-snapshot.network-monitor"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        networkMonitor.injectNetworkStateForTesting(.offline, debounced: false)
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let serverHealthChecker = ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitor)
        let syncCoordinator = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: libraryRepository,
            playlistRepository: PlaylistRepository(coreDataStack: stack),
            artworkDownloadManager: EmptyArtworkDownloadManager(),
            networkMonitor: networkMonitor,
            serverHealthChecker: serverHealthChecker
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-snapshot-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryURLs.append(directory)
        let queueStore = PlaybackQueueStore(
            defaults: UserDefaults(suiteName: "queue-snapshot-\(UUID().uuidString)") ?? .standard,
            snapshotURL: directory.appendingPathComponent("queue.json"),
            progressURL: directory.appendingPathComponent("progress.json")
        )
        let toastCenter = ToastCenter()
        let ratingStore = TrackRatingLocalStore(coreDataStack: stack)
        let artworkLoader = ArtworkLoader(syncCoordinator: syncCoordinator, artworkDownloadManager: EmptyArtworkDownloadManager())
        let service = PlaybackService(
            syncCoordinator: syncCoordinator,
            networkMonitor: networkMonitor,
            artworkLoader: artworkLoader,
            downloadManager: DownloadManager(coreDataStack: stack),
            queueStore: queueStore,
            trackRatingLocalStore: ratingStore,
            toastCenter: toastCenter
        )
        let viewModel = NowPlayingViewModel(
            playbackService: service,
            syncCoordinator: syncCoordinator,
            libraryRepository: libraryRepository,
            navigationCoordinator: NavigationCoordinator(),
            toastCenter: toastCenter,
            mutationCoordinator: MutationCoordinator(
                repository: PendingMutationRepository(coreDataStack: stack),
                coreDataStack: stack,
                toastCenter: toastCenter,
                networkMonitor: networkMonitor,
                syncCoordinator: syncCoordinator
            ),
            trackRatingLocalStore: ratingStore,
            trackAvailabilityResolver: TrackAvailabilityResolver(
                networkMonitor: networkMonitor,
                serverHealthChecker: serverHealthChecker
            ),
            lyricsService: LyricsService(syncCoordinator: syncCoordinator),
            artworkLoader: artworkLoader,
            foregroundWorkScheduler: ForegroundWorkScheduler()
        )
        viewModel.start()
        viewModel.isArtworkLoadingEnabledForTesting = false
        // Let the start-up source-configuration prune run now; later it would drop Apple Music items (Apple Music
        // cannot be enabled on this macOS test host).
        try? await Task.sleep(nanoseconds: 300_000_000)
        return Harness(viewModel: viewModel, service: service)
    }
}
