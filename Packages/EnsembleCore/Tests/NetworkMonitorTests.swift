import XCTest
import Network
@testable import EnsembleCore

@MainActor
final class NetworkMonitorTests: XCTestCase {
    private final class FakePathMonitor: NetworkPathMonitoring {
        var pathUpdateHandler: ((NWPath) -> Void)?
        private(set) var startCallCount = 0
        private(set) var cancelCallCount = 0

        func start(queue: DispatchQueue) {
            startCallCount += 1
        }

        func cancel() {
            cancelCallCount += 1
        }
    }

    func testCachedStateIsNotLiveUntilTheMonitorDeliversAPath() async {
        let sut = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 1_000_000_000,
            monitorQueue: DispatchQueue(label: "test.network.live"),
            monitorFactory: { FakePathMonitor() }
        )
        XCTAssertFalse(sut.hasLivePath)

        sut.startMonitoring()
        XCTAssertFalse(sut.hasLivePath)

        sut.injectNetworkStateForTesting(.online(.wifi))
        XCTAssertTrue(sut.hasLivePath)
        sut.injectNetworkStateForTesting(.offline)
        XCTAssertEqual(sut.networkState, .online(.wifi))

        sut.stopMonitoring()
        sut.startMonitoring()
        XCTAssertFalse(sut.hasLivePath, "a restarted monitor has not seen a path yet")
    }

    func testStopStartCycleCreatesFreshMonitor() {
        var createdMonitors: [FakePathMonitor] = []
        let sut = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 1_000,
            monitorQueue: DispatchQueue(label: "test.network"),
            monitorFactory: {
                let fake = FakePathMonitor()
                createdMonitors.append(fake)
                return fake
            }
        )

        sut.startMonitoring()
        XCTAssertTrue(sut.isMonitoringForTesting)
        XCTAssertEqual(sut.monitorGeneration, 1)
        XCTAssertEqual(createdMonitors.count, 1)
        XCTAssertEqual(createdMonitors[0].startCallCount, 1)

        sut.stopMonitoring()
        XCTAssertFalse(sut.isMonitoringForTesting)
        XCTAssertEqual(createdMonitors[0].cancelCallCount, 1)

        sut.startMonitoring()
        XCTAssertTrue(sut.isMonitoringForTesting)
        XCTAssertEqual(sut.monitorGeneration, 2)
        XCTAssertEqual(createdMonitors.count, 2)
        XCTAssertEqual(createdMonitors[1].startCallCount, 1)
    }

    func testStartStopAreIdempotent() {
        var createdMonitors: [FakePathMonitor] = []
        let sut = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 1_000,
            monitorQueue: DispatchQueue(label: "test.network.idempotent"),
            monitorFactory: {
                let fake = FakePathMonitor()
                createdMonitors.append(fake)
                return fake
            }
        )

        sut.startMonitoring()
        sut.startMonitoring()
        XCTAssertEqual(createdMonitors.count, 1)
        XCTAssertEqual(createdMonitors[0].startCallCount, 1)

        sut.stopMonitoring()
        sut.stopMonitoring()
        XCTAssertEqual(createdMonitors[0].cancelCallCount, 1)
    }

    func testPlaybackKeepsMonitoringAfterTheAppStopsNeedingIt() {
        let sut = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 1_000,
            monitorQueue: DispatchQueue(label: "test.network.playback"),
            monitorFactory: { FakePathMonitor() }
        )

        sut.startMonitoring()
        sut.isNeededForPlayback = true
        sut.stopMonitoring()
        XCTAssertTrue(sut.isMonitoringForTesting)
        XCTAssertEqual(sut.monitorGeneration, 1, "backgrounding during playback does not restart the monitor")

        XCTAssertTrue(sut.startMonitoring(), "a background refresh takes its own claim, which it must release")
        sut.isNeededForPlayback = false
        XCTAssertTrue(sut.isMonitoringForTesting)
        sut.stopMonitoring()
        XCTAssertFalse(sut.isMonitoringForTesting)

        sut.isNeededForPlayback = true
        XCTAssertTrue(sut.isMonitoringForTesting, "playback resumed in the background")
    }

    func testDebouncedStateUpdatePublishesLatestState() async {
        let sut = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 50_000_000,
            monitorQueue: DispatchQueue(label: "test.network.debounce"),
            monitorFactory: { FakePathMonitor() }
        )

        sut.injectNetworkStateForTesting(.online(.wifi), debounced: true)
        sut.injectNetworkStateForTesting(.offline, debounced: true)

        try? await Task.sleep(nanoseconds: 70_000_000)

        XCTAssertEqual(sut.networkState, .offline)
        XCTAssertFalse(sut.isConnected)
    }

    func testConstrainedSatisfiedPathIsStillOnline() {
        let state = NetworkMonitor.stateForSatisfiedPath(
            networkType: .cellular,
            isConstrained: true
        )

        XCTAssertEqual(state, .online(.cellular))
    }

    func testConstrainedStateIsPublishedSeparatelyFromConnectivity() {
        let sut = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 0,
            monitorQueue: DispatchQueue(label: "test.network.constrained"),
            monitorFactory: { FakePathMonitor() }
        )

        sut.injectNetworkStateForTesting(.online(.wifi), isConstrained: true, debounced: false)

        XCTAssertEqual(sut.networkState, .online(.wifi))
        XCTAssertTrue(sut.isConnected)
        XCTAssertTrue(sut.isConstrained)
    }

    /// A route change on the same interface type leaves the snapshot alone but is still a path change,
    /// reported once after the debounce however many updates arrive.
    func testPathChangeIsDebouncedAndIndependentOfTheSnapshot() async {
        let sut = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 30_000_000,
            monitorQueue: DispatchQueue(label: "test.network.path"),
            monitorFactory: { FakePathMonitor() }
        )
        sut.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        var changes = sut.pathChanges().makeAsyncIterator()

        sut.injectNetworkStateForTesting(.online(.wifi), pathChanged: true)
        sut.injectNetworkStateForTesting(.online(.wifi), pathChanged: true)
        let first = await changes.next()
        XCTAssertEqual(first, 1)
        XCTAssertEqual(sut.networkState, .online(.wifi))

        sut.injectNetworkStateForTesting(.online(.cellular))
        sut.injectNetworkStateForTesting(.online(.wifi), pathChanged: true)
        let second = await changes.next()
        XCTAssertEqual(second, 2)
        XCTAssertEqual(sut.pathGeneration, 2)
    }

    /// Only a different status or preferred interface is a different route: another interface appearing
    /// behind the same primary one is not.
    func testPathSignatureIgnoresInterfacesThatAreNotPrimary() {
        let wifi = PathSignature(status: .satisfied, primaryInterfaceType: .wifi, primaryInterfaceName: "en0")
        let rows: [(name: String, other: PathSignature, differs: Bool)] = [
            ("same primary interface", PathSignature(status: .satisfied, primaryInterfaceType: .wifi, primaryInterfaceName: "en0"), false),
            ("primary becomes cellular", PathSignature(status: .satisfied, primaryInterfaceType: .cellular, primaryInterfaceName: "pdp_ip0"), true),
            ("primary Wi-Fi interface changes", PathSignature(status: .satisfied, primaryInterfaceType: .wifi, primaryInterfaceName: "en1"), true),
            ("path becomes unsatisfied", PathSignature(status: .unsatisfied, primaryInterfaceType: nil, primaryInterfaceName: nil), true),
        ]
        for row in rows {
            XCTAssertEqual(wifi != row.other, row.differs, row.name)
        }
    }

    func testSnapshotStreamTransitions() async {
        let base = NetworkSnapshot(state: .online(.wifi))
        let sentinel = NetworkSnapshot(state: .limited, isConstrained: true)
        let rows: [(name: String, change: NetworkSnapshot, emits: Bool)] = [
            ("connectivity lost", NetworkSnapshot(state: .offline), true),
            ("network type changes", NetworkSnapshot(state: .online(.cellular)), true),
            ("only Low Data Mode changes", NetworkSnapshot(state: .online(.wifi), isConstrained: true), true),
            ("nothing changes", base, false),
        ]

        for row in rows {
            let sut = NetworkMonitor(
                defaults: .isolated(),
                debounceNanoseconds: 0,
                monitorQueue: DispatchQueue(label: "test.network.snapshots"),
                monitorFactory: { FakePathMonitor() }
            )
            func apply(_ snapshot: NetworkSnapshot) {
                sut.injectNetworkStateForTesting(snapshot.state, isConstrained: snapshot.isConstrained, debounced: false)
            }
            apply(base)
            var iterator = sut.snapshots().makeAsyncIterator()
            var received = [await iterator.next()]
            apply(row.change)
            if row.emits { received.append(await iterator.next()) }
            apply(sentinel)
            received.append(await iterator.next())

            let expected = row.emits ? [base, row.change, sentinel] : [base, sentinel]
            XCTAssertEqual(received, expected, row.name)
            // NetworkMonitor persists its last state for the next launch; leave it online.
            apply(base)
        }
    }
}
