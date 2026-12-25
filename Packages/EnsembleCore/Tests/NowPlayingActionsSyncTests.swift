import EnsemblePersistence
import XCTest
@testable import EnsembleCore

@MainActor
final class NowPlayingActionsSyncTests: XCTestCase {
    private final class MemoryKVS: NSUbiquitousKeyValueStore {
        var values: [String: Any] = [:]
        var onSet: ((String) -> Void)?
        var onSynchronize: (() -> Void)?
        override func synchronize() -> Bool { onSynchronize?(); return true }
        override func data(forKey key: String) -> Data? { values[key] as? Data }
        override func string(forKey key: String) -> String? { values[key] as? String }
        override func set(_ value: Any?, forKey key: String) {
            values[key] = value
            onSet?(key)
        }
    }

    func testBootstrapPullsSanitizedRemoteBeforeSeedingAndHonorsDisabledToggle() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        let remote = Data(#"{"slots":["shareLink","futureAction","shareLink",null]}"#.utf8)
        fixture.store.values[KVSSyncService.KVSKey.nowPlayingActions] = remote
        _ = await fixture.coordinator.bootstrapNowPlayingActions(reason: "test")
        XCTAssertEqual(fixture.settings.nowPlayingSecondaryLayout.slots, [.shareLink, nil, nil, nil])
        XCTAssertEqual(fixture.toggles.featureState(for: .nowPlayingActions), .appliedRemote)
        let delivered = expectation(description: "Now Playing KVS change routed")
        let applyRemote = fixture.kvs.onRemoteNowPlayingActionsChanged
        fixture.kvs.onRemoteNowPlayingActionsChanged = { data in
            applyRemote?(data)
            delivered.fulfill()
        }
        NotificationCenter.default.post(
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: fixture.store,
            userInfo: [
                NSUbiquitousKeyValueStoreChangeReasonKey: NSUbiquitousKeyValueStoreServerChange,
                NSUbiquitousKeyValueStoreChangedKeysKey: [KVSSyncService.KVSKey.nowPlayingActions]
            ]
        )
        await fulfillment(of: [delivered], timeout: 2)
        fixture.kvs.onRemoteNowPlayingActionsChanged = applyRemote
        fixture.kvs.onRemoteNowPlayingActionsChanged?(Data("corrupt".utf8))
        XCTAssertEqual(fixture.settings.nowPlayingSecondaryLayout.slots, [.shareLink, nil, nil, nil])
        XCTAssertEqual(fixture.toggles.featureState(for: .nowPlayingActions), .error)
        fixture.toggles.setFeatureEnabled(.nowPlayingActions, enabled: false)
        fixture.store.values[KVSSyncService.KVSKey.nowPlayingActions] = try JSONEncoder().encode(NowPlayingSecondaryLayout.default)
        _ = await fixture.coordinator.bootstrapNowPlayingActions(reason: "disabled")
        fixture.kvs.onRemoteNowPlayingActionsChanged?(try JSONEncoder().encode(NowPlayingSecondaryLayout.default))
        XCTAssertEqual(fixture.settings.nowPlayingSecondaryLayout.slots, [.shareLink, nil, nil, nil])
    }

    func testDisablingDuringBootstrapPreventsSeeding() async {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        fixture.store.onSynchronize = {
            fixture.toggles.setFeatureEnabled(.nowPlayingActions, enabled: false)
            NotificationCenter.default.post(
                name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: fixture.store,
                userInfo: [NSUbiquitousKeyValueStoreChangeReasonKey: NSUbiquitousKeyValueStoreInitialSyncChange]
            )
        }
        _ = await fixture.coordinator.bootstrapNowPlayingActions(reason: "toggle changed during bootstrap")
        XCTAssertNil(fixture.store.data(forKey: KVSSyncService.KVSKey.nowPlayingActions))
        XCTAssertEqual(fixture.toggles.featureState(for: .nowPlayingActions), .idle)
        fixture.store.onSynchronize = nil
    }

    func testBackdropModesPersist() async {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        let key = KVSSyncService.KVSKey.nowPlayingBackdrop
        XCTAssertEqual(fixture.settings.nowPlayingBackdropMode, .color)

        for mode in NowPlayingBackdropMode.allCases {
            fixture.store.values[key] = mode.rawValue
            _ = await fixture.coordinator.bootstrapNowPlayingBackdrop(reason: "test")
            XCTAssertEqual(fixture.settings.nowPlayingBackdropMode, mode)
            XCTAssertEqual(SettingsManager().nowPlayingBackdropMode, mode)
        }
    }

    func testLegacyArtworkAndUnknownBackdropResolveToColor() async {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        let key = KVSSyncService.KVSKey.nowPlayingBackdrop
        fixture.settings.nowPlayingBackdropMode = .visualizer
        fixture.store.values[key] = "artwork"
        _ = await fixture.coordinator.bootstrapNowPlayingBackdrop(reason: "test")
        XCTAssertEqual(fixture.settings.nowPlayingBackdropMode, .color)
        XCTAssertEqual(SettingsManager().nowPlayingBackdropMode, .color)
        XCTAssertEqual(fixture.toggles.featureState(for: .nowPlayingBackdrop), .appliedRemote)

        fixture.settings.nowPlayingBackdropMode = .visualizer
        fixture.kvs.onRemoteNowPlayingBackdropChanged?("futureBackdrop")
        XCTAssertEqual(fixture.settings.nowPlayingBackdropMode, .color)
        XCTAssertEqual(SettingsManager().nowPlayingBackdropMode, .color)

        UserDefaults.standard.set("artwork", forKey: "nowPlayingBackdropMode")
        XCTAssertEqual(SettingsManager().nowPlayingBackdropMode, .color)
        UserDefaults.standard.set("futureBackdrop", forKey: "nowPlayingBackdropMode")
        XCTAssertEqual(SettingsManager().nowPlayingBackdropMode, .color)
    }

    func testLegacyPinnedVisualizerSlotDropsWithoutResettingOrOverwritingICloud() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        let payload = Data(#"{"slots":["airPlay","visualizer","info","favorite"]}"#.utf8)

        UserDefaults.standard.set(payload, forKey: "nowPlayingSecondaryLayout")
        let storedLayout = SettingsManager().nowPlayingSecondaryLayout
        XCTAssertEqual(storedLayout.slots, [.airPlay, nil, .info, .favorite])
        XCTAssertEqual(Array(storedLayout.visibleSlots), [.airPlay, nil, .info])

        fixture.store.values[KVSSyncService.KVSKey.nowPlayingActions] = payload
        _ = await fixture.coordinator.bootstrapNowPlayingActions(reason: "legacy visualizer")
        XCTAssertEqual(fixture.settings.nowPlayingSecondaryLayout.slots, [.airPlay, nil, .info, .favorite])
        XCTAssertEqual(fixture.toggles.featureState(for: .nowPlayingActions), .appliedRemote)
        XCTAssertEqual(fixture.store.data(forKey: KVSSyncService.KVSKey.nowPlayingActions), payload)
    }

    func testPinEditImmediatelyAfterRemoteApplyIsPushed() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        let key = KVSSyncService.KVSKey.pins
        let remote = PinnedItem(id: "remote", sourceCompositeKey: "plex:a:s:l", type: .album, title: "Remote")
        fixture.kvs.onRemotePinsChanged?(try JSONEncoder().encode([remote]))

        let pushed = expectation(description: "Local pin edit pushed")
        fixture.store.onSet = { if $0 == key { pushed.fulfill() } }
        fixture.pins.pin(id: "local", sourceKey: "plex:a:s:l", type: .album, title: "Local")

        await fulfillment(of: [pushed], timeout: 1.5)
        let data = try XCTUnwrap(fixture.store.data(forKey: key))
        XCTAssertEqual(try JSONDecoder().decode([PinnedItem].self, from: data), fixture.pins.pinnedItems)
    }

    func testMalformedRemotePinsStayUntilTheNextLocalEdit() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        let key = KVSSyncService.KVSKey.pins
        let unknown = Data(#"[{"id":"future","type":"unknown"}]"#.utf8)
        fixture.store.values[key] = unknown
        fixture.kvs.onRemotePinsChanged?(unknown)
        XCTAssertEqual(fixture.toggles.featureState(for: .pins), .error)
        XCTAssertTrue(fixture.pins.pinnedItems.isEmpty)

        XCTAssertEqual(fixture.store.data(forKey: key), unknown)

        let pushed = expectation(description: "Local pin edit pushed")
        fixture.store.onSet = { if $0 == key { pushed.fulfill() } }
        fixture.pins.pin(id: "local", sourceKey: "plex:a:s:l", type: .album, title: "Local")

        await fulfillment(of: [pushed], timeout: 1.5)
        let data = try XCTUnwrap(fixture.store.data(forKey: key))
        XCTAssertEqual(try JSONDecoder().decode([PinnedItem].self, from: data), fixture.pins.pinnedItems)
    }

    private struct Fixture {
        let store: MemoryKVS
        let kvs: KVSSyncService
        let settings: SettingsManager
        let toggles: SyncSettingsManager
        let pins: PinManager
        let coordinator: CloudSyncCoordinator
        let cleanup: () -> Void
    }

    private func makeFixture() -> Fixture {
        let keys = [
            "nowPlayingSecondaryLayout", "nowPlayingBackdropMode", "sync.masterEnabled", "pinnedItems",
            "sync.feature.pins",
            "sync.feature.nowPlayingActions", "sync.feature.nowPlayingBackdrop", "plex_auth_migration_version",
        ]
        let saved = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        UserDefaults.standard.set(2, forKey: "plex_auth_migration_version")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let stack = CoreDataStack.inMemory()
        let accountManager = AccountManager(keychain: TestKeychain())
        let network = NetworkMonitor(defaults: .isolated())
        let sync = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: LibraryRepository(coreDataStack: stack),
            playlistRepository: PlaylistRepository(coreDataStack: stack),
            artworkDownloadManager: ArtworkDownloadManager(storageDirectory: directory.appendingPathComponent("artwork")),
            networkMonitor: network,
            serverHealthChecker: ServerHealthChecker(accountManager: accountManager, networkMonitor: network)
        )
        let settings = SettingsManager()
        let toggles = SyncSettingsManager()
        let store = MemoryKVS()
        let kvs = KVSSyncService(store: store)
        let pins = PinManager()
        let coordinator = CloudSyncCoordinator(
            userProfileStore: UserProfileStore(profileDirectory: directory.appendingPathComponent("profile")),
            cloudSyncService: CloudSyncService(isCloudKitAvailable: false, directory: directory.appendingPathComponent("cloud")),
            syncSettingsManager: toggles,
            kvsSyncService: kvs,
            settingsManager: settings,
            pinManager: pins,
            hiddenMediaStore: HiddenMediaStore(),
            accountManager: accountManager,
            accountDiscoveryService: PlexAccountDiscoveryService(),
            syncCoordinator: sync
        )
        coordinator.wireKVSSyncCallbacks()
        return Fixture(
            store: store, kvs: kvs, settings: settings, toggles: toggles, pins: pins, coordinator: coordinator
        ) {
            for (key, value) in saved {
                if let value { UserDefaults.standard.set(value, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
