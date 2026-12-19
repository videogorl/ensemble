import XCTest
@testable import EnsembleCore

@MainActor
final class ForegroundWorkSchedulerTests: XCTestCase {
    func testIdleRequiresNoBlockingInteractionForConfiguredDelay() {
        var now = Date(timeIntervalSinceReferenceDate: 100)
        let scheduler = ForegroundWorkScheduler(
            configuration: ForegroundWorkSchedulerConfiguration(
                isConstrainedLegacyDevice: true,
                idleDelay: 1.5,
                pollingInterval: 0.01
            ),
            now: { now }
        )

        scheduler.clearLaunchState()
        XCTAssertFalse(scheduler.isIdleForNonessentialWork)

        now.addTimeInterval(1.6)
        XCTAssertTrue(scheduler.isIdleForNonessentialWork)

        let finish = scheduler.beginNowPlayingInteraction()
        now.addTimeInterval(3)
        XCTAssertFalse(scheduler.isIdleForNonessentialWork)

        finish()
        XCTAssertFalse(scheduler.isIdleForNonessentialWork)

        now.addTimeInterval(1.6)
        XCTAssertTrue(scheduler.isIdleForNonessentialWork)
    }

    func testFinishingOneNowPlayingInteractionKeepsTheOtherProtected() {
        let scheduler = ForegroundWorkScheduler(
            configuration: .init(isConstrainedLegacyDevice: false, idleDelay: 0),
            thermalState: { .nominal }
        )
        scheduler.clearLaunchState()
        let finishSwipe = scheduler.beginNowPlayingInteraction()
        let finishPresentation = scheduler.beginNowPlayingInteraction()

        finishSwipe()
        finishSwipe()
        XCTAssertFalse(scheduler.isIdleForNonessentialWork)

        finishPresentation()
        XCTAssertTrue(scheduler.isIdleForNonessentialWork)
    }

    func testIdleOnlyWorkWaitsForShareSheetToDismiss() async {
        let scheduler = ForegroundWorkScheduler(
            configuration: ForegroundWorkSchedulerConfiguration(
                isConstrainedLegacyDevice: true,
                idleDelay: 0,
                pollingInterval: 0.01
            )
        )
        scheduler.clearLaunchState()
        scheduler.beginInteraction(.shareSheetPresenting)

        var didRun = false
        let task = Task { @MainActor in
            didRun = await scheduler.waitUntilAllowed(.systemMediaIndexing, policy: .idleOnly)
        }

        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(didRun)

        scheduler.endInteraction(.shareSheetPresenting)
        await task.value
        XCTAssertTrue(didRun)
    }

    func testStartupSyncExcludesIdleWork() async {
        let scheduler = ForegroundWorkScheduler(
            configuration: ForegroundWorkSchedulerConfiguration(
                isConstrainedLegacyDevice: true,
                idleDelay: 0,
                pollingInterval: 0.01
            )
        )
        scheduler.clearLaunchState()
        scheduler.setStartupSyncInFlight(true)

        var didRun = false
        let task = Task { @MainActor in
            didRun = await scheduler.waitUntilAllowed(.offlineHealing, policy: .idleOnly)
        }

        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(didRun)

        scheduler.setStartupSyncInFlight(false)
        await task.value
        XCTAssertTrue(didRun)
    }

    func testStartupSyncWaitsForScrollingToBecomeIdleOnConstrainedDevice() async {
        var now = Date(timeIntervalSinceReferenceDate: 200)
        let scheduler = ForegroundWorkScheduler(
            configuration: ForegroundWorkSchedulerConfiguration(
                isConstrainedLegacyDevice: true,
                idleDelay: 1.5,
                pollingInterval: 0.01
            ),
            now: { now }
        )
        scheduler.clearLaunchState()
        scheduler.beginInteraction(.scrolling)

        var didRun = false
        let task = Task { @MainActor in
            didRun = await scheduler.waitUntilAllowed(.startupSync, policy: .idleOnly)
        }

        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(didRun)

        scheduler.endInteraction(.scrolling)
        now.addTimeInterval(1.6)
        await task.value
        XCTAssertTrue(didRun)
    }

    func testIdleOnlyWorkReturnsFalseWhenForegroundInactive() async {
        let scheduler = ForegroundWorkScheduler(
            configuration: ForegroundWorkSchedulerConfiguration(
                isConstrainedLegacyDevice: true,
                idleDelay: 0,
                pollingInterval: 0.01
            )
        )
        scheduler.clearLaunchState()
        scheduler.setForegroundActive(false)

        let allowed = await scheduler.waitUntilAllowed(.artworkRetry, policy: .idleOnly)

        XCTAssertFalse(allowed)
    }

    func testPlaybackSafeWorkReturnsFalseWhenForegroundInactive() async {
        let scheduler = ForegroundWorkScheduler(
            configuration: ForegroundWorkSchedulerConfiguration(
                isConstrainedLegacyDevice: true,
                idleDelay: 0,
                pollingInterval: 0.01
            )
        )
        scheduler.clearLaunchState()
        scheduler.setForegroundActive(false)

        let allowed = await scheduler.waitUntilAllowed(.logExport, policy: .playbackSafe)

        XCTAssertFalse(allowed)
    }

    func testDownloadTransferDefersPlaybackSafeWorkUntilQueueStops() async {
        let scheduler = ForegroundWorkScheduler(
            configuration: ForegroundWorkSchedulerConfiguration(
                isConstrainedLegacyDevice: false,
                idleDelay: 0,
                pollingInterval: 0.01
            )
        )
        scheduler.clearLaunchState()
        scheduler.beginInteraction(.downloadTransfer)

        var didRun = false
        let task = Task { @MainActor in
            didRun = await scheduler.waitUntilAllowed(.logExport, policy: .playbackSafe)
        }

        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(didRun)

        scheduler.endInteraction(.downloadTransfer)
        await task.value
        XCTAssertTrue(didRun)
    }

    func testIdleOnlyWorkReturnsFalseWhenWaitingTaskIsCancelled() async {
        let scheduler = ForegroundWorkScheduler(
            configuration: ForegroundWorkSchedulerConfiguration(
                isConstrainedLegacyDevice: true,
                idleDelay: 0,
                pollingInterval: 0.01
            )
        )
        scheduler.clearLaunchState()
        scheduler.beginInteraction(.navigating)

        let task = Task { @MainActor in
            await scheduler.waitUntilAllowed(.artworkRetry, policy: .idleOnly)
        }

        task.cancel()
        let allowed = await task.value

        XCTAssertFalse(allowed)
    }

    func testVisibleArtworkRetryBypassesNavigationIdleGate() async {
        let scheduler = ForegroundWorkScheduler(
            configuration: ForegroundWorkSchedulerConfiguration(
                isConstrainedLegacyDevice: true,
                idleDelay: 5,
                pollingInterval: 0.01
            )
        )
        scheduler.clearLaunchState()
        scheduler.beginInteraction(.navigating)

        let visibleRetryAllowed = await scheduler.waitUntilAllowed(.visibleArtworkRetry, policy: .immediate)

        XCTAssertTrue(visibleRetryAllowed)
        XCTAssertFalse(scheduler.isIdleForNonessentialWork)
    }

    func testSeriousThermalStateDefersNonessentialWorkUntilRecovery() async {
        var thermalState: ProcessInfo.ThermalState = .serious
        let scheduler = ForegroundWorkScheduler(
            configuration: ForegroundWorkSchedulerConfiguration(
                isConstrainedLegacyDevice: false,
                idleDelay: 0,
                pollingInterval: 0.01
            ),
            thermalState: { thermalState }
        )
        scheduler.clearLaunchState()

        var didRun = false
        let task = Task { @MainActor in
            didRun = await scheduler.waitUntilAllowed(.artworkRetry, policy: .immediate)
        }

        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(didRun)
        XCTAssertFalse(scheduler.isIdleForNonessentialWork)

        thermalState = .nominal
        await task.value
        XCTAssertTrue(didRun)
    }

    func testLaunchKindDecidesWhetherLaunchWorkStartsInForeground() {
        let rows: [(ProcessLaunchKind, appIsBackground: Bool, foreground: Bool)] = [
            (.noLaunchRequest, false, false),
            (.foregroundScene, false, false),
            (.userActivity, false, true),
            (.url, false, true),
            (.remoteNotification, false, true),
            (.remoteNotification, true, false),
            (.noLaunchRequest, true, false),
        ]
        for row in rows {
            XCTAssertEqual(row.0.isForegroundLaunch(applicationIsBackground: row.appIsBackground), row.foreground, "\(row)")
        }
    }

    func testBackgroundSeededSchedulerSkipsIdleWorkUntilForegroundThenAllowsIt() async {
        let scheduler = ForegroundWorkScheduler(
            configuration: ForegroundWorkSchedulerConfiguration(isConstrainedLegacyDevice: false, idleDelay: 0, pollingInterval: 0.01)
        )
        scheduler.clearLaunchState()
        scheduler.setForegroundActive(false)

        let whileBackground = await scheduler.waitUntilAllowed(.startupSync, policy: .idleOnly)
        XCTAssertFalse(whileBackground)

        scheduler.setForegroundActive(true)
        let afterForeground = await scheduler.waitUntilAllowed(.startupSync, policy: .idleOnly)
        XCTAssertTrue(afterForeground)
    }

    func testSkippedStartupSyncIsRetriedAtTheNextActivationAndRunsOnce() {
        var gate = ForegroundLaunchWorkGate()
        XCTAssertTrue(gate.claim(isForeground: true))
        XCTAssertTrue(gate.claimStartupSync(isForeground: true))

        // The app left the foreground before the sync was allowed to run.
        gate.finishStartupSync(ran: false)
        XCTAssertFalse(gate.claim(isForeground: true), "health and WebSocket startup must not run twice")
        XCTAssertFalse(gate.claimStartupSync(isForeground: false), "never retried while in the background")

        XCTAssertTrue(gate.claimStartupSync(isForeground: true))
        XCTAssertFalse(gate.claimStartupSync(isForeground: true), "not started again while running")

        gate.finishStartupSync(ran: true)
        XCTAssertFalse(gate.claimStartupSync(isForeground: true))
    }

    func testSkippedSiriRefreshIsRetriedIndependentlyOfStartupSync() {
        var gate = ForegroundLaunchWorkGate()
        XCTAssertFalse(gate.claimSiriRefresh(isForeground: false))
        XCTAssertTrue(gate.claimSiriRefresh(isForeground: true))
        XCTAssertTrue(gate.claimStartupSync(isForeground: true))

        gate.finishSiriRefresh(ran: false)
        gate.finishStartupSync(ran: true)
        XCTAssertTrue(gate.claimSiriRefresh(isForeground: true), "a skipped refresh runs at the next activation")
        XCTAssertFalse(gate.claimStartupSync(isForeground: true))

        gate.finishSiriRefresh(ran: true)
        XCTAssertFalse(gate.claimSiriRefresh(isForeground: true))
    }

    func testForegroundLaunchWorkGateClaimsOnceAndNeverWhileBackground() {
        var gate = ForegroundLaunchWorkGate()
        XCTAssertFalse(gate.claim(isForeground: false))
        XCTAssertFalse(gate.hasStarted)
        XCTAssertTrue(gate.claim(isForeground: true))
        XCTAssertFalse(gate.claim(isForeground: true))
        XCTAssertFalse(gate.claim(isForeground: false))
    }
}
