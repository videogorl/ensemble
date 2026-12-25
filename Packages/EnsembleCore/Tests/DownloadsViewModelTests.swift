import Combine
import EnsembleAPI
@testable import EnsembleCore
import EnsemblePersistence
import XCTest

@MainActor
final class DownloadsViewModelTests: XCTestCase {

    private final class NoopBackgroundExecutionCoordinator: OfflineDownloadBackgroundCoordinating {
        var onExecutionRequested: (() -> Void)?
        var onExpiration: (() -> Void)?
        var onBackgroundURLSessionEvents: ((_ identifier: String, _ completion: @escaping () -> Void) -> Void)?
        var onSystemWillSleep: (() -> Void)?
        var onSystemDidWake: (() -> Void)?

        func register() {}
        func requestContinuedProcessingIfAvailable(pendingTrackCount: Int) {}
        func setProgress(completedUnitCount: Int, totalUnitCount: Int) {}
        func finishCurrentTask(success: Bool) {}
        func handleBackgroundURLSessionEvents(identifier: String, completionHandler: @escaping () -> Void) {
            onBackgroundURLSessionEvents?(identifier, completionHandler)
        }
        func completeBackgroundURLSessionEvents(identifier: String) {}
        func handleSystemWillSleep() { onSystemWillSleep?() }
        func handleSystemDidWake() { onSystemDidWake?() }
    }

    func testArtistDownloadItemsIncludeSourceDisplayText() {
        let accountManager = makeAccountManager()
        let subscriberSource = "plex:subscriber:server:3"
        let freeSharedSource = "plex:free:server:3"
        let freeTestSource = "plex:free:server:1"

        let items = DownloadsViewModel.mapItems(
            from: [
                makeSnapshot(key: "target-subscriber", kind: .artist, ratingKey: "11617", sourceCompositeKey: subscriberSource, displayName: "AJR"),
                makeSnapshot(key: "target-free-shared", kind: .artist, ratingKey: "11617", sourceCompositeKey: freeSharedSource, displayName: "AJR"),
                makeSnapshot(key: "target-free-test", kind: .artist, ratingKey: "147", sourceCompositeKey: freeTestSource, displayName: "AJR"),
                makeSnapshot(key: "target-album", kind: .album, ratingKey: "album", sourceCompositeKey: subscriberSource, displayName: "The Maybe Man")
            ],
            accountManager: accountManager
        )

        let artistItems = items.filter { $0.kind == .artist }
        XCTAssertEqual(artistItems.map(\.sourceDisplayText), [
            "Free Server - Music · felicity+test@nysics.com",
            "Free Server - Music+Test · felicity+test@nysics.com",
            "Subscriber Server - Music · felicity@nysics.com"
        ])
        XCTAssertNil(items.first { $0.kind == .album }?.sourceDisplayText)
    }

    func testLibrarySummariesSeedFromEnabledLibrariesOnInit() async {
        let accountManager = makeAccountManager()
        let viewModel = makeViewModel(stack: .inMemory(), accountManager: accountManager)
        viewModel.start()

        XCTAssertEqual(viewModel.librarySummaries.map { $0.sourceCompositeKey }, [
            "plex:free:server:3",
            "plex:free:server:1",
            "plex:subscriber:server:3"
        ])

        XCTAssertNil(viewModel.disambiguatingAccountLabel(
            for: viewModel.librarySummaries[0],
            demoModeEnabled: false
        ))

        let demoCollisionLibraries = viewModel.librarySummaries.filter { $0.libraryName == "Music" }
        let demoLabels = demoCollisionLibraries.compactMap {
            viewModel.disambiguatingAccountLabel(for: $0, demoModeEnabled: true)
        }
        XCTAssertEqual(demoLabels.count, 2)
        XCTAssertEqual(Set(demoLabels).count, 2)
        XCTAssertTrue(demoLabels.allSatisfy { $0.hasPrefix("Plex Account ") })

        let duplicateAccount: (String?) -> PlexAccountConfig = { email in
            PlexAccountConfig(
                id: "duplicate",
                email: email,
                authToken: "duplicate-token",
                servers: [
                    PlexServerConfig(
                        id: "other-server",
                        name: "Free Server",
                        url: "http://127.0.0.1:32401",
                        token: "server-token",
                        libraries: [
                            PlexLibraryConfig(id: "3", key: "3", title: "Music", isEnabled: true, allowSync: true)
                        ]
                    )
                ]
            )
        }
        accountManager.addPlexAccount(duplicateAccount("other@nysics.com"))
        await waitUntil { viewModel.librarySummaries.count == 4 }

        let collidingLibraries = viewModel.librarySummaries.filter {
            $0.serverName == "Free Server" && $0.libraryName == "Music"
        }
        XCTAssertEqual(collidingLibraries.count, 2)
        XCTAssertEqual(
            Set(collidingLibraries.compactMap {
                viewModel.disambiguatingAccountLabel(for: $0, demoModeEnabled: false)
            }),
            ["felicity+test@nysics.com", "other@nysics.com"]
        )

        accountManager.addPlexAccount(duplicateAccount("felicity+test@nysics.com"))
        await waitUntil {
            viewModel.librarySummaries.first(where: { $0.sourceCompositeKey == "plex:duplicate:other-server:3" })?.accountName
                == "felicity+test@nysics.com"
        }

        let repeatedAccountLabels = viewModel.librarySummaries
            .filter { $0.serverName == "Free Server" && $0.libraryName == "Music" }
            .compactMap { viewModel.disambiguatingAccountLabel(for: $0, demoModeEnabled: false) }
        XCTAssertEqual(repeatedAccountLabels.count, 2)
        XCTAssertEqual(Set(repeatedAccountLabels).count, 2)
        XCTAssertTrue(repeatedAccountLabels.allSatisfy { $0.hasPrefix("felicity+test@nysics.com ") })
    }

    func testLibraryCountsRebuildOnlyWhileAScreenIsVisible() async throws {
        let stack = CoreDataStack.inMemory()
        let accountManager = makeAccountManager()
        let viewModel = makeViewModel(stack: stack, accountManager: accountManager)
        let source = "plex:subscriber:server:3"
        let phone = UUID()
        let window = UUID()
        func addTrackAndChangeAccounts(_ change: String) async throws {
            try await stack.performViewContext { context in
                let track = CDTrack(context: context)
                track.ratingKey = change
                track.key = "/library/metadata/\(change)"
                track.title = change
                track.sourceCompositeKey = source
                try context.save()
            }
            accountManager.addPlexAccount(PlexAccountConfig(id: change, authToken: "token", servers: []))
        }
        func trackCount() -> Int? {
            viewModel.librarySummaries.first { $0.id == source }?.totalTrackCount
        }

        viewModel.setVisible(true, screenID: phone)
        viewModel.setVisible(true, screenID: window)
        viewModel.start()
        viewModel.setVisible(false, screenID: phone)
        try await addTrackAndChangeAccounts("1")
        await waitUntil(timeout: 5) { trackCount() == 1 }

        viewModel.setVisible(false, screenID: window)
        try await addTrackAndChangeAccounts("2")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(trackCount(), 1, "a closed Downloads screen must not recount the library")

        viewModel.setVisible(true, screenID: phone)
        await waitUntil(timeout: 5) { trackCount() == 2 }
    }

    private func makeViewModel(stack: CoreDataStack, accountManager: AccountManager) -> DownloadsViewModel {
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let playlistRepository = PlaylistRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)
        let targetRepository = OfflineDownloadTargetRepository(coreDataStack: stack)
        let networkMonitor = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 1_000,
            monitorQueue: DispatchQueue(label: "downloads.view.model.test.network"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        let serverHealthChecker = ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitor)
        let syncCoordinator = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: libraryRepository,
            playlistRepository: playlistRepository,
            artworkDownloadManager: ArtworkDownloadManager(),
            networkMonitor: networkMonitor,
            serverHealthChecker: serverHealthChecker
        )
        let offlineDownloadService = OfflineDownloadService(
            downloadManager: downloadManager,
            targetRepository: targetRepository,
            libraryRepository: libraryRepository,
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            networkMonitor: networkMonitor,
            backgroundExecutionCoordinator: NoopBackgroundExecutionCoordinator(),
            artworkDownloadManager: ArtworkDownloadManager(),
            toastCenter: ToastCenter(),
            lyricsService: LyricsService(syncCoordinator: syncCoordinator),
            backgroundDownloads: BackgroundDownload(
                directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                configuration: .ephemeral)
        )

        return DownloadsViewModel(
            offlineDownloadService: offlineDownloadService,
            libraryRepository: libraryRepository,
            playlistRepository: playlistRepository,
            mutationCoordinator: MutationCoordinator(
                repository: PendingMutationRepository(coreDataStack: stack),
                coreDataStack: .inMemory(),
                toastCenter: ToastCenter(),
                networkMonitor: networkMonitor,
                syncCoordinator: syncCoordinator
            ),
            accountManager: accountManager,
            downloadManager: downloadManager
        )
    }

    private func makeSnapshot(
        key: String,
        kind: CDOfflineDownloadTarget.Kind,
        ratingKey: String?,
        sourceCompositeKey: String?,
        displayName: String
    ) -> OfflineDownloadTargetSnapshot {
        OfflineDownloadTargetSnapshot(
            id: key,
            key: key,
            kind: kind,
            ratingKey: ratingKey,
            sourceCompositeKey: sourceCompositeKey,
            displayName: displayName,
            status: .completed,
            totalTrackCount: 1,
            completedTrackCount: 1,
            downloadedBytes: 1024,
            progress: 1,
            failedTrackCount: 0
        )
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
}
