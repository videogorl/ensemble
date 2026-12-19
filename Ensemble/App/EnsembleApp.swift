import EnsembleCore
import EnsemblePersistence
import EnsembleSiriShared
import EnsembleUI
import CoreSpotlight
import Foundation
import Intents
import SwiftUI
#if os(macOS)
import AppKit
import CloudKit
#endif
#if os(iOS)
import BackgroundTasks
#endif

/// The composition root. The app target owns the one container; scenes,
/// delegates, and intents receive it from here, and nothing in Core or UI can
/// reach it.
enum AppRoot {
    static let container = DependencyContainer()

    /// Starts the persistent session log and wires the app and UI loggers to it. Runs at process launch so
    /// a launch with no scene (an App Intent, Siri) is logged too; later calls are no-ops.
    @MainActor
    static func startPersistentLogSession(launch: ProcessLaunchKind) {
        let service = container.persistentLogService
        let handler = service.logHandler
        EnsembleUI.EnsembleLogger.fileLogHandler = handler
        AppLogger.fileLogHandler = handler
        service.startSession(launch: launch)
    }
}

@main
struct EnsembleApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #endif
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MacDockMenuAppDelegate.self) private var macDockMenuDelegate
    @State private var nowPlayingAccent = NowPlayingAccentState()
    #endif

    @Environment(\.scenePhase) private var scenePhase
    @FocusedValue(\.ensembleRefreshAction) private var focusedRefreshAction
    @State private var hasPerformedStartupSync = false
    @State private var hasHandledInitialIOSActivePhase = false
    @State private var permalinkTask: Task<Void, Never>?
    @State private var permalinkFeedbackToastID: UUID?
    #if os(macOS)
    @State private var hasStartedPlaybackRestore = false
    @State private var hasCompletedPlaybackRestore = false
    #endif
    #if os(iOS)
    @State private var hasScheduledBackgroundRefresh = false
    #endif

    @ViewBuilder
    private var rootContent: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-EnsembleAutomationToast") {
            ToastInteractionFixture()
        } else {
            RootView(dependencies: AppRoot.container)
        }
        #else
        RootView(dependencies: AppRoot.container)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            sceneContent
                #if os(macOS)
            .environment(nowPlayingAccent)
                #endif
                .installGlobalToastWindow(toastCenter: AppRoot.container.toastCenter)
                // After the toast installer, so its window host also gets the container.
                .environment(AppRoot.container)
                .onAppear {
                    #if DEBUG && os(iOS)
                    if ProcessInfo.processInfo.arguments.contains("-EnsembleAutomationToastOverlay") {
                        AppRoot.container.toastCenter.show(ToastPayload(
                            style: .info,
                            iconSystemName: "info.circle",
                            title: "Toast layout test",
                            action: ToastAction(title: "Confirm") {},
                            isPersistent: true,
                            dedupeKey: "automation-toast-overlay"
                        ))
                    }
                    #endif
                    startPersistentLogSessionIfNeeded()
                    AppLogger.info("SIRI_APP: RootView.onAppear - app UI is visible")
                    UserJourneyLogger.log(context: "app", event: "rootVisible")
                    #if os(iOS)
                    WatchCompanionBridge.shared.configure(dependencies: AppRoot.container)
                    #endif
                }
                .onOpenURL { url in
                    // Debug routes can carry a share link in their query: log only where they point.
                    let logged = url.scheme == "ensemble" && url.host == "debug" ? "ensemble://debug\(url.path)" : url.absoluteString
                    AppLogger.info("SIRI_APP: onOpenURL called with: \(logged)")
                    handleIncomingURL(url)
                }
                .onContinueUserActivity(SystemMediaSpotlightRouter.activityType) { userActivity in
                    handleSpotlightActivity(userActivity)
                }
                .onContinueUserActivity(SiriPlaybackActivityCodec.activityType) { userActivity in
                    handleSiriPlaybackActivity(userActivity)
                }
                .onContinueUserActivity(SiriAffinityActivityCodec.activityType) { userActivity in
                    handleSiriAffinityActivity(userActivity)
                }
                .onContinueUserActivity(SiriAddToPlaylistActivityCodec.activityType) { userActivity in
                    handleSiriAddToPlaylistActivity(userActivity)
                }
                .onContinueUserActivity("INPlayMediaIntent") { userActivity in
                    AppLogger.info("SIRI_APP: Received INPlayMediaIntent activity via SwiftUI")
                    handleGenericSiriActivity(userActivity)
                }
                .onContinueUserActivity("com.apple.intents.PlayMediaIntent") { userActivity in
                    AppLogger.info("SIRI_APP: Received com.apple.intents.PlayMediaIntent activity via SwiftUI")
                    handleGenericSiriActivity(userActivity)
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { userActivity in
                    AppLogger.info("SIRI_APP: Received web browsing activity: \(userActivity.webpageURL?.absoluteString ?? "nil")")
                    if let url = userActivity.webpageURL {
                        handleIncomingURL(url)
                    }
                }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .userActivity("com.videogorl.ensemble.active") { activity in
                    // This registers a user activity so we can track if the app becomes active
                    activity.title = "Ensemble Active"
                }
                .task(id: scenePhase) {
                    await handleScenePhaseChange(scenePhase)
                }
                .task {
                    if #available(iOS 27.0, macOS 27.0, *) {
                        EnsembleRelevantEntitiesPublisher.shared.start()
                    }
                }
        }
        .applyBackgroundRefresh()
        .commands {
            // Settings shortcut (⌘,) — macOS app menu + iPadOS keyboard shortcut overlay
            CommandGroup(replacing: .appSettings) {
                SettingsCommandButton()
            }

            #if os(iOS)
            CommandGroup(after: .toolbar) {
                Button(focusedRefreshAction?.title ?? "Refresh") {
                    guard EnsemblePlatformFeaturePolicy.currentCommandPolicy.providesRefreshCommand,
                          let action = focusedRefreshAction else { return }
                    Task { @MainActor in
                        await action.perform()
                    }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(focusedRefreshAction == nil || !EnsemblePlatformFeaturePolicy.currentCommandPolicy.providesRefreshCommand)
            }
            #endif

            #if os(macOS)
            // View > Show/Hide Sidebar (⌃⌘S) for the native split view.
            SidebarCommands()
            CommandGroup(after: .sidebar) {
                Button(focusedRefreshAction?.title ?? "Refresh") {
                    guard EnsemblePlatformFeaturePolicy.currentCommandPolicy.providesRefreshCommand,
                          let action = focusedRefreshAction else { return }
                    Task { @MainActor in
                        await action.perform()
                    }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(focusedRefreshAction == nil || !EnsemblePlatformFeaturePolicy.currentCommandPolicy.providesRefreshCommand)
            }

            CommandMenu("Playback") {
                Button("Play/Pause") {
                    if EnsemblePlatformFeaturePolicy.currentCommandPolicy.providesPlaybackCommandMenu {
                        MacPlaybackShortcut.togglePlaybackIfAllowed()
                    }
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!EnsemblePlatformFeaturePolicy.currentCommandPolicy.providesPlaybackCommandMenu)
            }
            #endif
        }
        #if os(macOS)
        Window("Settings", id: NavigationCoordinator.AuxiliaryPresentation.profile.windowID) {
            ProfilePresentationContainer()
                .environment(nowPlayingAccent)
                .environment(AppRoot.container)
                .environment(AppRoot.container.navigationCoordinator)
                .ensembleAuxiliaryWindowFrame(.profile)
        }
        .defaultSize(
            width: EnsembleScaffold.AuxiliaryWindow.Configuration.profile.idealWidth,
            height: EnsembleScaffold.AuxiliaryWindow.Configuration.profile.idealHeight
        )
        .windowResizability(.contentSize)

        Window("Downloads", id: NavigationCoordinator.AuxiliaryPresentation.downloads.windowID) {
            DownloadsPresentationContainer(dependencies: AppRoot.container)
                .environment(nowPlayingAccent)
                .environment(AppRoot.container)
                .environment(AppRoot.container.navigationCoordinator)
                .ensembleAuxiliaryWindowFrame(.downloads)
        }
        .defaultSize(
            width: EnsembleScaffold.AuxiliaryWindow.Configuration.downloads.idealWidth,
            height: EnsembleScaffold.AuxiliaryWindow.Configuration.downloads.idealHeight
        )
        .windowResizability(.contentSize)
        #endif
    }

    @ViewBuilder
    private var sceneContent: some View {
        #if DEBUG && os(iOS) && targetEnvironment(simulator) && ENSEMBLE_HOT_RELOAD
        if ProcessInfo.processInfo.environment["ENSEMBLE_HOT_RELOAD_DIR"] != nil {
            SimulatorHotReload { rootContent }
        } else {
            rootContent
        }
        #else
        rootContent
        #endif
    }

    private func handleIncomingURL(_ url: URL) {
        #if DEBUG && os(iOS)
        if SiriPlayMediaDebugRoute.handle(url) { return }
        #endif
        #if DEBUG
        if CloudPlaylistDebugRoute.handleLibrarySeed(url, container: AppRoot.container) { return }
        if CloudPlaylistDebugRoute.handle(
            url, service: AppRoot.container.cloudPlaylistService
        ) { return }
        #endif
        guard let permalink = EnsemblePermalink(url: url) else {
            _ = NavigationCoordinator.handleDeepLinkInActiveScene(
                url,
                fallback: AppRoot.container.navigationCoordinator
            )
            applyBackgroundRefreshRequest()
            return
        }

        openPermalink(permalink)
    }

    @MainActor
    private func openPermalink(_ permalink: EnsemblePermalink, refresh: Bool = false) {
        permalinkTask?.cancel()
        let dependencies = AppRoot.container
        if let permalinkFeedbackToastID {
            dependencies.toastCenter.dismiss(id: permalinkFeedbackToastID)
            self.permalinkFeedbackToastID = nil
        }
        let progressID = UUID()
        permalinkTask = Task { @MainActor in
            defer {
                dependencies.toastCenter.dismiss(id: progressID)
                if permalinkFeedbackToastID == progressID { permalinkFeedbackToastID = nil }
            }
            do {
                if refresh {
                    permalinkFeedbackToastID = progressID
                    dependencies.toastCenter.show(ToastPayload(
                        id: progressID,
                        style: .info,
                        iconSystemName: "arrow.clockwise",
                        title: "Refreshing your library…",
                        isPersistent: true,
                        showsActivityIndicator: true
                    ))
                    if dependencies.accountManager.credentialLoadState != .loaded {
                        await dependencies.accountManager.loadAccountsAsync()
                    }
                    try Task.checkCancellation()
                    dependencies.syncCoordinator.refreshProviders()
                    let enabledKeys = Set(dependencies.accountManager.enabledSources().map(\.compositeKey))
                    let hiddenKeys = dependencies.libraryVisibilityStore.effectiveHiddenSourceCompositeKeys(
                        enabledSourceCompositeKeys: enabledKeys
                    )
                    let sources = dependencies.accountManager.enabledSources().filter {
                        !hiddenKeys.contains($0.compositeKey)
                    }
                    await dependencies.syncCoordinator.sync(sources: sources)
                    try Task.checkCancellation()
                    dependencies.toastCenter.dismiss(id: progressID)
                }
                let destination = try await dependencies.ensemblePermalinkResolver.resolve(permalink) { libraryName in
                    dependencies.syncCoordinator.refreshProviders()
                    dependencies.toastCenter.show(ToastPayload(
                        style: .info,
                        iconSystemName: "checkmark.circle",
                        title: "Enabled library \(libraryName)",
                        message: "To open this shared album.",
                        duration: 5
                    ))
                }
                try Task.checkCancellation()
                if let destination {
                    _ = NavigationCoordinator.routeExternalSearchInActiveScene(to: destination)
                } else {
                    showPermalinkNotFound(permalink)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                AppLogger.error("PERMALINK: resolution failed kind=\(permalink.kind.rawValue): \(error.localizedDescription)")
                showPermalinkNotFound(permalink)
            }
        }
    }

    @MainActor
    private func showPermalinkNotFound(_ permalink: EnsemblePermalink) {
        let toastID = UUID()
        permalinkFeedbackToastID = toastID
        AppRoot.container.toastCenter.show(
            ToastPayload(
                id: toastID,
                style: .warning,
                iconSystemName: "magnifyingglass",
                title: "Couldn't find \(permalink.title)",
                message: AppRoot.container.syncCoordinator.isSyncing
                    ? "Your library is syncing. Try again after refreshing."
                    : "Refresh your library and try again.",
                action: ToastAction(title: "Try Again") {
                    openPermalink(permalink, refresh: true)
                },
                isPersistent: true
            )
        )
    }

    /// iOS starts the session in `didFinishLaunching`; macOS, which has no such hook here, starts it with the scene.
    private func startPersistentLogSessionIfNeeded() {
        AppRoot.startPersistentLogSession(launch: .foregroundScene)
    }

    @MainActor
    private func handleScenePhaseChange(_ phase: ScenePhase) async {
        #if os(iOS)
        AppLogger.debug("📱 Scene phase changed to \(String(describing: phase))")
        switch phase {
            case .active:
                UserJourneyLogger.log(context: "app", event: "scenePhase", details: ["phase": "active"])
                SiriExtensionBreadcrumbs.drain().forEach { AppLogger.info($0.logLine) }
                await EnsembleFocusFilter.refreshCurrent()
                guard !Task.isCancelled else { return }
                AppRoot.container.foregroundWorkScheduler.setForegroundActive(true)
                AppRoot.container.cloudPlaylistService.setActive(true)
                let isInitialActivation = !hasHandledInitialIOSActivePhase
                if isInitialActivation {
                    hasHandledInitialIOSActivePhase = true
                }

                // Start persistent log session on first activation.
                // Wire UI + App loggers here (Core/API/Persistence wired in DependencyContainer).
                startPersistentLogSessionIfNeeded()

                // Schedule background refresh on first activation
                if !hasScheduledBackgroundRefresh {
                    BackgroundSyncScheduler.shared.scheduleAppRefresh()
                    hasScheduledBackgroundRefresh = true
                }

                // A process launched in the background starts its deferred launch work now; a foreground
                // launch already did, so this is a no-op for it and for every later activation.
                if !appDelegate.foregroundLaunchWorkGate.hasStarted {
                    AppLogger.info("LAUNCH_WORK: kind=\(ProcessLaunchKind.foregroundScene.rawValue) first foreground activation")
                }
                appDelegate.startForegroundLaunchWork()

                if isInitialActivation {
                    // Network monitoring and WebSocket startup belong to the launch work above, behind early health checks.
                    // Skipping the duplicate start here keeps launch sequencing owned by one path.
                    AppLogger.debug("📱 EnsembleApp: Initial active phase — launch work owns monitor/WebSocket startup")
                } else {
                    // Resume network monitoring and WebSocket connections
                    AppRoot.container.networkMonitor.startMonitoring()
                    AppRoot.container.webSocketCoordinator.start()
                await AppRoot.container.syncCoordinator.handleAppWillEnterForeground()
                guard !Task.isCancelled else { return }
                }

                // Polling is foreground lifecycle work, independent of whether
                // idle-budgeted startup sync has been able to run yet.
                AppRoot.container.syncCoordinator.startPeriodicSync()

                // Resume persisted download work when entering the foreground.
                await AppRoot.container.offlineDownloadService.handleAppWillEnterForeground()
                guard !Task.isCancelled else { return }

                // Drain any pending offline mutations now that connectivity may have resumed.
                await AppRoot.container.mutationCoordinator.drainQueue()
                guard !Task.isCancelled else { return }

                // Restart the live frequency feed if an Aurora surface is visible.
                AppRoot.container.playbackService.setVisualizerBackgrounded(false)
                await AppRoot.container.offlineDownloadService.resumeDerivedArtifacts()
                WatchCompanionBridge.shared.refresh()
                if !isInitialActivation {
                    AppRoot.container.cloudPlaylistService.scheduleRefresh(.foreground)
                    if AppRoot.container.syncCoordinator.hasPendingBackgroundRefresh {
                        await AppRoot.container.syncCoordinator.resumePendingBackgroundRefresh()
                    }
                    // A successful background pass can leave Spotlight behind the
                    // shared Siri catalog even after the source handoff clears.
                    await AppRoot.container.systemMediaIntegrationService.refreshSpotlightIndex()
                }
                // A refresh skipped while the app was in the background runs now.
                await AppRoot.container.systemMediaIntegrationService.resumeDeferredSpotlightRefresh()

            case .background:
                UserJourneyLogger.log(context: "app", event: "scenePhase", details: ["phase": "background"])
                AppRoot.container.foregroundWorkScheduler.setForegroundActive(false)
                AppRoot.container.cloudPlaylistService.setActive(false)
                // Flush log session to disk but keep the file handle open so
                // logs continue capturing during background audio playback.
                AppRoot.container.persistentLogService.flushSession()
                AppRoot.container.playbackService.persistPlaybackStateSnapshot()

                // Stop the live frequency feed so it does not burn CPU during
                // background audio playback.
                AppRoot.container.playbackService.setVisualizerBackgrounded(true)

                // Stop foreground connectivity before suspending async work so a
                // newer active phase cannot be overtaken by this background phase.
                AppRoot.container.networkMonitor.stopMonitoring()
                AppRoot.container.webSocketCoordinator.stop()
                AppRoot.container.syncCoordinator.stopPeriodicSync()

                // Suspend derived-artifact work so a large batch download completing
                // in the background cannot outlast iOS's background CPU budget.
                await AppRoot.container.offlineDownloadService.suspendDerivedArtifacts()
                guard !Task.isCancelled else { return }
                await AppRoot.container.offlineDownloadService.handleAppDidEnterBackground()

            case .inactive:
                UserJourneyLogger.log(context: "app", event: "scenePhase", details: ["phase": "inactive"])
                AppRoot.container.foregroundWorkScheduler.setForegroundActive(false)
                AppRoot.container.cloudPlaylistService.setActive(false)
                break
            @unknown default:
                break
        }
        #endif

        #if os(macOS)
        switch phase {
            case .active:
                let isInitialActivation = !hasStartedPlaybackRestore
                AppRoot.container.foregroundWorkScheduler.setForegroundActive(true)
                // Start persistent log session on first activation (macOS)
                startPersistentLogSessionIfNeeded()

                // Start monitoring when app becomes active (macOS)
                AppRoot.container.cloudPlaylistService.setActive(true)
                AppRoot.container.networkMonitor.startMonitoring()
                AppRoot.container.webSocketCoordinator.start()
                AppRoot.container.offlineBackgroundExecutionCoordinator.register()
                if isInitialActivation {
                    AppLogger.debug("💻 EnsembleApp: Initial active phase — skipping foreground freshness before cold-launch health checks")
                } else {
                    await AppRoot.container.syncCoordinator.handleAppWillEnterForeground()
                    await AppRoot.container.reconcileSyncOnForeground()
                    AppRoot.container.cloudPlaylistService.scheduleRefresh(.foreground)
                }

                // Start periodic sync timer
                AppRoot.container.syncCoordinator.startPeriodicSync()
                Task { await AppRoot.container.systemMediaIntegrationService.resumeDeferredSpotlightRefresh() }

                // macOS does not go through UIApplication/AppDelegate startup,
                // so we need to mirror the iPhone launch sequence here once:
                // load accounts/providers and restore local playback before
                // network health checks and the first startup sync.
                if isInitialActivation {
                    hasStartedPlaybackRestore = true

                    Task.detached(priority: .utility) {
                        defer {
                            Task { @MainActor in
                                hasCompletedPlaybackRestore = true
                            }
                        }

                        let dependencyContainer = await MainActor.run { AppRoot.container }

                        await dependencyContainer.accountManager.loadAccountsAsync()
                        await MainActor.run {
                            dependencyContainer.serverHealthChecker.prepopulateUnknownStates()
                            dependencyContainer.syncCoordinator.refreshProviders()
                        }

                        AppLogger.debug("💻 macOS: Restoring persisted playback state...")
                        let playbackService = await MainActor.run { dependencyContainer.playbackService }
                        await playbackService.restorePlaybackState()
                        AppLogger.debug("💻 macOS: Playback state restoration complete")

                        let networkMonitor = await MainActor.run { dependencyContainer.networkMonitor }
                        if await MainActor.run(body: { networkMonitor.networkState == .unknown }) {
                            for _ in 0..<10 {
                                try? await Task.sleep(nanoseconds: 100_000_000)
                                if await MainActor.run(body: { networkMonitor.networkState != .unknown }) {
                                    break
                                }
                            }
                        }


                        AppLogger.debug("💻 macOS: Running startup health checks after local playback restore...")
                        let syncCoordinator = await MainActor.run { dependencyContainer.syncCoordinator }
                        await syncCoordinator.performStartupHealthChecks()
                        // Like the iPhone launch: refresh what Shortcuts, Spotlight and Siri read about the library.
                        await refreshSystemMediaSurfaces()
                    }
                }

                // Perform startup sync on first activation (macOS only)
                if !hasPerformedStartupSync {
                    hasPerformedStartupSync = true
                    Task.detached(priority: .utility) {
                        // Let the one-time playback restoration run first so the
                        // queue/current track hydrate before cold-start sync churn.
                        while await MainActor.run(body: { !hasCompletedPlaybackRestore }) {
                            try? await Task.sleep(nanoseconds: 50_000_000)
                        }
                        try? await Task.sleep(nanoseconds: 1_000_000_000)

                        AppLogger.debug("💻 macOS: Starting startup sync...")
                        let (syncCoordinator, foregroundWorkScheduler) = await MainActor.run {
                            (
                                AppRoot.container.syncCoordinator,
                                AppRoot.container.foregroundWorkScheduler
                            )
                        }
                        await MainActor.run {
                            foregroundWorkScheduler.setStartupSyncInFlight(true)
                        }
                        defer {
                            Task { @MainActor in
                                foregroundWorkScheduler.setStartupSyncInFlight(false)
                            }
                        }
                        await syncCoordinator.performStartupSync()
                        AppLogger.debug("💻 macOS: Startup sync complete")
                        let dependencyContainer = await MainActor.run { AppRoot.container }
                        await dependencyContainer.emitColdLaunchDiagnostics()
                    }
                }
            case .background:
                AppRoot.container.foregroundWorkScheduler.setForegroundActive(false)
                AppRoot.container.cloudPlaylistService.setActive(false)
                // Flush log session to disk but keep the file handle open so
                // logs continue capturing during background activity.
                AppRoot.container.persistentLogService.flushSession()

                // Stop monitoring when app goes to background (macOS)
                AppRoot.container.networkMonitor.stopMonitoring()
                AppRoot.container.webSocketCoordinator.stop()

                // Stop periodic sync timer
                AppRoot.container.syncCoordinator.stopPeriodicSync()
            case .inactive:
                AppRoot.container.foregroundWorkScheduler.setForegroundActive(false)
                AppRoot.container.cloudPlaylistService.setActive(false)
                break
            @unknown default:
                break
        }
        #endif
    }

    private func handleGenericSiriActivity(_ userActivity: NSUserActivity) {
        AppLogger.info("SIRI_APP: handleGenericSiriActivity - type=\(userActivity.activityType)")

        // First try our custom payload
        if let payload = SiriPlaybackActivityCodec.payload(from: userActivity.userInfo) {
            AppLogger.info("SIRI_APP: Found custom payload in generic activity")
            #if os(iOS)
            executeSiriPlaybackInBackground(payload: payload, origin: "genericActivityCustomPayload")
            #endif
            return
        }

        #if os(iOS)
        // Try to extract from INInteraction
        if let interaction = userActivity.interaction,
           let playMediaIntent = interaction.intent as? INPlayMediaIntent {
            AppLogger.info("SIRI_APP: Found INPlayMediaIntent in interaction")
            if let payload = forwardedSiriPlaybackPayload(playMediaIntent) {
                executeSiriPlaybackInBackground(payload: payload, origin: "genericActivityInteraction")
                return
            }
        }
        #endif

        AppLogger.error("SIRI_APP: Could not extract playable payload from generic activity")
    }

    private func handleSpotlightActivity(_ userActivity: NSUserActivity) {
        Task { @MainActor in
            _ = SystemMediaSpotlightRouter.route(userActivity)
        }
    }

    private func handleSiriPlaybackActivity(_ userActivity: NSUserActivity) {
        AppLogger.info("SIRI_APP: EnsembleApp.handleSiriPlaybackActivity ENTRY - type=\(userActivity.activityType)")
        AppLogger.info("SIRI_APP: userInfo keys: \(String(describing: userActivity.userInfo?.keys.map { "\($0)" } ?? []))")

        guard let payload = SiriPlaybackActivityCodec.payload(from: userActivity.userInfo) else {
            AppLogger.error("SIRI_APP: EnsembleApp could not decode Siri payload from userActivity")
            // Try to log the raw userInfo for debugging
            if let userInfo = userActivity.userInfo {
                for (key, value) in userInfo {
                    AppLogger.info("SIRI_APP: userInfo[\(key)] = \(type(of: value))")
                }
            }
            return
        }

        AppLogger.info("SIRI_APP: EnsembleApp forwarding payload kind=\(payload.kind.rawValue) \(payload.playbackOptionsLogDescription)")
        #if os(iOS)
        executeSiriPlaybackInBackground(payload: payload, origin: "swiftUIContinue")
        #else
        Task { @MainActor in
            try? await AppRoot.container.siriPlaybackCoordinator.execute(payload: payload)
        }
        #endif
    }

    private func handleSiriAffinityActivity(_ userActivity: NSUserActivity) {
        AppLogger.info("SIRI_APP: handleSiriAffinityActivity ENTRY - type=\(userActivity.activityType)")
        Task { @MainActor in
            await AppRoot.container.siriAffinityCoordinator.handle(userActivity: userActivity)
        }
    }

    private func handleSiriAddToPlaylistActivity(_ userActivity: NSUserActivity) {
        AppLogger.info("SIRI_APP: handleSiriAddToPlaylistActivity ENTRY - type=\(userActivity.activityType)")
        Task { @MainActor in
            await AppRoot.container.siriAddToPlaylistCoordinator.handle(userActivity: userActivity)
        }
    }
}

enum SystemMediaSpotlightRouter {
    static let activityType = CSSearchableItemActionType

    static func isSpotlightActivity(_ userActivity: NSUserActivity) -> Bool {
        userActivity.activityType == activityType
    }

    @MainActor
    @discardableResult
    static func route(_ userActivity: NSUserActivity) -> Bool {
        guard let destination = destination(from: userActivity) else {
            AppLogger.debug("SPOTLIGHT_APP: Could not route Spotlight activity")
            return false
        }

        let routedImmediately = NavigationCoordinator.routeExternalSearchInActiveScene(to: destination)
        AppLogger.info(
            "SPOTLIGHT_APP: \(routedImmediately ? "Routed" : "Queued") Spotlight media result to \(String(describing: destination))"
        )
        return true
    }

    static func destination(from userActivity: NSUserActivity) -> NavigationCoordinator.Destination? {
        guard isSpotlightActivity(userActivity),
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let sourceScopedIdentifier = SystemMediaSpotlightIdentity.sourceScopedIdentifier(
                fromSpotlightIdentifier: identifier
              ) else {
            return nil
        }

        return NavigationCoordinator.systemMediaDestination(
            fromSourceScopedIdentifier: sourceScopedIdentifier
        )
    }
}

#if os(macOS)
private extension View {
    func ensembleAuxiliaryWindowFrame(
        _ configuration: EnsembleScaffold.AuxiliaryWindow.Configuration
    ) -> some View {
        frame(
            minWidth: configuration.minWidth,
            idealWidth: configuration.idealWidth,
            maxWidth: configuration.maxWidth,
            minHeight: configuration.minHeight,
            idealHeight: configuration.idealHeight
        )
    }
}
#endif

// MARK: - Playback Shortcut

#if os(macOS)
private enum MacPlaybackShortcut {
    @MainActor
    static func togglePlaybackIfAllowed() {
        guard !isTextInputActive else { return }

        let service = AppRoot.container.playbackService
        switch service.playbackState {
        case .playing:
            service.pause()
        case .paused:
            service.resume()
        default:
            break
        }
    }

    private static var isTextInputActive: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }

        if responder is NSTextView {
            return true
        }

        if let control = responder as? NSControl {
            return control.currentEditor() != nil
        }

        return false
    }
}

private final class MacDockPinAction: NSObject {
    let destination: NavigationCoordinator.Destination

    init(pin: ResolvedPin) {
        let item = pin.pinnedItem
        if case .playlist(let playlist, _) = pin, let id = playlist.cloudPlaylistID {
            destination = .cloudPlaylist(id: id)
            return
        }
        switch item.type {
        case .album:
            destination = .album(id: item.id, sourceKey: item.sourceCompositeKey)
        case .artist:
            destination = .artist(id: item.id, sourceKey: item.sourceCompositeKey)
        case .playlist:
            destination = .playlist(id: item.id, sourceKey: item.sourceCompositeKey)
        }
    }
}

@MainActor
private final class MacDockMenuAppDelegate: NSObject, NSApplicationDelegate {
    private var settingsRefreshTimer: Timer?
    private enum RepeatActionTag {
        static let off = 0
        static let all = 1
        static let one = 2
    }

    private let maxPinnedItems = 8

    /// The pins as the app's Pinned list shows them (hidden sources and media dropped, same-named playlists grouped), kept
    /// current by the view model's own observers.
    private lazy var pinned: PinnedViewModel = {
        let dependencies = AppRoot.container
        return PinnedViewModel(
            pinManager: dependencies.pinManager,
            libraryRepository: dependencies.libraryRepository,
            playlistRepository: dependencies.playlistRepository,
            accountManager: dependencies.accountManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            settingsManager: dependencies.settingsManager,
            cloudPlaylistService: dependencies.cloudPlaylistService
        )
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        pinned.start() // its observers keep the Dock list current; idempotent
        Task { await pinned.loadPinnedItemsIfNeeded() }
        // CKSyncEngine fetches the settings zone when CloudKit pushes arrive.
        NSApplication.shared.registerForRemoteNotifications()
        // macOS holds these low-priority pushes for a non-waking topic until apsd's next
        // keep-alive (up to 30 minutes, ON_DECK), so also re-read the small settings zone
        // while the app runs.
        settingsRefreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { _ = await AppRoot.container.cloudSyncService.refresh() }
        }
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        AppLogger.info("Remote notifications: registered")
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        AppLogger.error("Remote notifications: registration failed: \(error.localizedDescription)")
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        AppLogger.info("Remote notifications: received a push")
        Task { _ = await AppRoot.container.cloudSyncService.handleRemoteNotification(userInfo: userInfo) }
    }

    func application(_ application: NSApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        handleAcceptedCloudPlaylistShare(metadata)
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        buildDockMenu()
    }

    private func buildDockMenu() -> NSMenu {
        let menu = NSMenu()
        addPinnedItems(to: menu)
        addNowPlayingItems(to: menu)
        return menu
    }

    private func addPinnedItems(to menu: NSMenu) {
        let resolvedPins = pinned.resolvedPins.prefix(maxPinnedItems)
        guard !resolvedPins.isEmpty else { return }

        for resolved in resolvedPins {
            let pin = resolved.pinnedItem
            // A playlist shows its current title; a Shared Playlist's can change on another person's device.
            let title = if case .playlist(let playlist, _) = resolved { playlist.title } else { pin.title }
            let item = NSMenuItem(
                title: title,
                action: #selector(openPinnedItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = MacDockPinAction(pin: resolved)
            item.toolTip = "\(pin.type.displayName): \(title)"
            item.image = fallbackImage(for: pin.type)
            menu.addItem(item)
            updateArtwork(for: pin, menuItem: item)
        }

        menu.addItem(.separator())
    }

    private func addNowPlayingItems(to menu: NSMenu) {
        let dependencies = AppRoot.container
        let playbackService = dependencies.playbackService
        let currentTrack = playbackService.currentTrack
        let hasCurrentTrack = currentTrack != nil

        let nowPlayingTitle = currentTrack.map(Self.nowPlayingTitle(for:)) ?? "Nothing Playing"
        let nowPlayingItem = NSMenuItem(title: nowPlayingTitle, action: nil, keyEquivalent: "")
        nowPlayingItem.isEnabled = false
        nowPlayingItem.image = symbolImage(named: "music.note")
        menu.addItem(nowPlayingItem)

        let isFavorited = currentTrack.map { track in
            if let viewModel = dependencies.activeNowPlayingViewModel {
                return viewModel.isTrackFavorited(track)
            }
            return track.isFavorite
        } ?? false

        let favoriteItem = NSMenuItem(
            title: isFavorited ? "Unfavorite" : "Favorite",
            action: #selector(toggleFavorite(_:)),
            keyEquivalent: ""
        )
        favoriteItem.target = self
        favoriteItem.isEnabled = hasCurrentTrack
        favoriteItem.image = symbolImage(named: isFavorited ? "heart.fill" : "heart")
        menu.addItem(favoriteItem)

        menu.addItem(.separator())

        let shuffleItem = NSMenuItem(
            title: playbackService.isShuffleEnabled ? "Shuffle On" : "Shuffle Off",
            action: #selector(toggleShuffle(_:)),
            keyEquivalent: ""
        )
        shuffleItem.target = self
        shuffleItem.isEnabled = hasCurrentTrack
        shuffleItem.state = playbackService.isShuffleEnabled ? .on : .off
        shuffleItem.image = symbolImage(named: "shuffle")
        menu.addItem(shuffleItem)

        addRepeatItem(title: "Repeat Off", mode: .off, tag: RepeatActionTag.off, to: menu)
        addRepeatItem(title: "Repeat All", mode: .all, tag: RepeatActionTag.all, to: menu)
        addRepeatItem(title: "Repeat One", mode: .one, tag: RepeatActionTag.one, to: menu)

        let autoplayItem = NSMenuItem(
            title: playbackService.isAutoplayEnabled ? "Autoplay On" : "Autoplay Off",
            action: #selector(toggleAutoplay(_:)),
            keyEquivalent: ""
        )
        autoplayItem.target = self
        autoplayItem.isEnabled = hasCurrentTrack
        autoplayItem.state = playbackService.isAutoplayEnabled ? .on : .off
        autoplayItem.image = symbolImage(named: "infinity")
        menu.addItem(autoplayItem)

        menu.addItem(.separator())

        let playbackTitle = playbackService.playbackState == .playing ? "Pause" : "Play"
        let playPauseItem = NSMenuItem(
            title: playbackTitle,
            action: #selector(togglePlayPause(_:)),
            keyEquivalent: ""
        )
        playPauseItem.target = self
        playPauseItem.isEnabled = hasCurrentTrack
        playPauseItem.image = symbolImage(named: playbackService.playbackState == .playing ? "pause.fill" : "play.fill")
        menu.addItem(playPauseItem)

        let previousItem = NSMenuItem(
            title: "Previous Track",
            action: #selector(previousTrack(_:)),
            keyEquivalent: ""
        )
        previousItem.target = self
        previousItem.isEnabled = hasCurrentTrack
        previousItem.image = symbolImage(named: "backward.end.fill")
        menu.addItem(previousItem)

        let nextItem = NSMenuItem(
            title: "Next Track",
            action: #selector(nextTrack(_:)),
            keyEquivalent: ""
        )
        nextItem.target = self
        nextItem.isEnabled = canSkipForward()
        nextItem.image = symbolImage(named: "forward.end.fill")
        menu.addItem(nextItem)
    }

    private func addRepeatItem(title: String, mode: RepeatMode, tag: Int, to menu: NSMenu) {
        let playbackService = AppRoot.container.playbackService
        let item = NSMenuItem(
            title: title,
            action: #selector(setRepeatMode(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.tag = tag
        item.state = playbackService.repeatMode == mode ? .on : .off
        item.isEnabled = playbackService.currentTrack != nil
        item.image = symbolImage(named: mode == .one ? "repeat.1" : "repeat")
        menu.addItem(item)
    }

    @objc private func openPinnedItem(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? MacDockPinAction else { return }
        NavigationCoordinator.routeExternalSearchInActiveScene(to: action.destination)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func toggleFavorite(_: NSMenuItem) {
        let dependencies = AppRoot.container
        guard let track = dependencies.playbackService.currentTrack else { return }
        let viewModel = dependencies.activeNowPlayingViewModel ?? NowPlayingViewModel(dependencies: dependencies)

        Task { @MainActor in
            await viewModel.toggleTrackFavorite(track)
        }
    }

    @objc private func toggleShuffle(_: NSMenuItem) {
        AppRoot.container.playbackService.toggleShuffle()
    }

    @objc private func setRepeatMode(_ sender: NSMenuItem) {
        let targetMode: RepeatMode
        switch sender.tag {
        case RepeatActionTag.all:
            targetMode = .all
        case RepeatActionTag.one:
            targetMode = .one
        default:
            targetMode = .off
        }

        let playbackService = AppRoot.container.playbackService
        var attempts = 0
        while playbackService.repeatMode != targetMode,
              attempts < RepeatMode.allCases.count {
            playbackService.cycleRepeatMode()
            attempts += 1
        }
    }

    @objc private func toggleAutoplay(_: NSMenuItem) {
        AppRoot.container.playbackService.toggleAutoplay()
    }

    @objc private func togglePlayPause(_: NSMenuItem) {
        let dependencies = AppRoot.container
        if let viewModel = dependencies.activeNowPlayingViewModel {
            viewModel.togglePlayPause()
            return
        }

        let service = dependencies.playbackService
        switch service.playbackState {
        case .playing:
            service.pause()
        case .paused:
            service.resume()
        case .failed:
            Task { @MainActor in
                await service.retryCurrentTrack()
            }
        default:
            service.resume()
        }
    }

    @objc private func previousTrack(_: NSMenuItem) {
        AppRoot.container.playbackService.previous()
    }

    @objc private func nextTrack(_: NSMenuItem) {
        AppRoot.container.playbackService.next()
    }

    private func updateArtwork(for pin: PinnedItem, menuItem: NSMenuItem) {
        Task {
            guard let artworkImage = await artworkImage(for: pin) else { return }
            await MainActor.run {
                menuItem.image = artworkImage
            }
        }
    }

    private func artworkImage(for pin: PinnedItem) async -> NSImage? {
        let dependencies = AppRoot.container
        let request: ArtworkRequest?

        switch pin.type {
        case .album:
            if let cdAlbum = try? await dependencies.libraryRepository.fetchAlbum(
                ratingKey: pin.id,
                sourceCompositeKey: pin.sourceCompositeKey
            ) {
                let album = Album(from: cdAlbum)
                request = ArtworkRequest(
                    path: album.thumbPath,
                    sourceKey: pin.sourceCompositeKey,
                    ratingKey: album.id,
                    fallbackPath: nil,
                    fallbackRatingKey: nil,
                    identity: ArtworkRequest.Identity(album: album),
                    fallbackIdentity: nil,
                    tier: .thumbnail,
                    priority: .normal
                )
            } else {
                request = nil
            }
        case .artist:
            if let cdArtist = try? await dependencies.libraryRepository.fetchArtist(
                ratingKey: pin.id,
                sourceCompositeKey: pin.sourceCompositeKey
            ) {
                let artist = Artist(from: cdArtist)
                request = ArtworkRequest(
                    path: artist.thumbPath,
                    sourceKey: pin.sourceCompositeKey,
                    ratingKey: artist.id,
                    fallbackPath: artist.fallbackThumbPath,
                    fallbackRatingKey: artist.fallbackRatingKey,
                    identity: ArtworkRequest.Identity(artist: artist),
                    fallbackIdentity: nil,
                    tier: .thumbnail,
                    priority: .normal
                )
            } else {
                request = nil
            }
        case .playlist:
            if let cdPlaylist = try? await dependencies.playlistRepository.fetchPlaylist(
                ratingKey: pin.id,
                sourceCompositeKey: pin.sourceCompositeKey
            ) {
                let playlist = Playlist(from: cdPlaylist)
                request = ArtworkRequest(
                    path: playlist.compositePath,
                    sourceKey: pin.sourceCompositeKey,
                    ratingKey: playlist.id,
                    fallbackPath: nil,
                    fallbackRatingKey: nil,
                    identity: ArtworkRequest.Identity(playlist: playlist),
                    fallbackIdentity: nil,
                    tier: .thumbnail,
                    priority: .normal
                )
            } else {
                request = nil
            }
        }

        guard let request,
              let url = await dependencies.artworkLoader.resolvedImage(for: request)?.url,
              url.isFileURL,
              let image = NSImage(contentsOf: url)
        else {
            return nil
        }

        image.size = NSSize(width: 18, height: 18)
        return image
    }

    private func canSkipForward() -> Bool {
        let playbackService = AppRoot.container.playbackService
        guard playbackService.currentTrack != nil else { return false }
        if playbackService.repeatMode == .all, playbackService.queue.count > 1 {
            return true
        }
        return playbackService.currentQueueIndex + 1 < playbackService.queue.count
    }

    private static func nowPlayingTitle(for track: Track) -> String {
        let artist = track.artistName ?? track.albumArtistName ?? "Unknown Artist"
        return "\(artist) - \(track.title)"
    }

    private func fallbackImage(for type: PinnedItemType) -> NSImage? {
        switch type {
        case .album:
            return symbolImage(named: "square.stack")
        case .artist:
            return symbolImage(named: "music.mic")
        case .playlist:
            return symbolImage(named: "music.note.list")
        }
    }

    private func symbolImage(named name: String) -> NSImage? {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return nil
        }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }

}

private extension PinnedItemType {
    var displayName: String {
        switch self {
        case .album:
            return "Album"
        case .artist:
            return "Artist"
        case .playlist:
            return "Playlist"
        }
    }
}
#endif

// MARK: - Background Refresh Extension

extension EnsembleApp {
    /// Runs a `debug/background-refresh` request through the system task's own handler.
    /// The deep link only reaches here in debug or automation builds.
    @MainActor
    fileprivate func applyBackgroundRefreshRequest() {
        guard let request = NavigationCoordinator.pendingBackgroundRefreshRequest else { return }
        NavigationCoordinator.pendingBackgroundRefreshRequest = nil
        #if os(iOS) && DEBUG
        Task { @MainActor in
            AppLogger.info("Background refresh started by debug route budget=\(request.budget.map { "\($0)" } ?? "default") delay=\(request.delay)")
            let coordinator = AppRoot.container.backgroundRefreshCoordinator
            coordinator.debugNextTimeBudget = request.budget
            coordinator.debugNextDelay = request.delay
            await performBackgroundRefresh()
        }
        #else
        AppLogger.info("Background refresh debug route ignored: needs an iOS debug build")
        #endif
    }
}

extension Scene {
    /// Adds background refresh capability on iOS, no-op on other platforms
    func applyBackgroundRefresh() -> some Scene {
        #if os(iOS)
        return self.backgroundTask(.appRefresh("com.videogorl.ensemble.refresh")) {
            await performBackgroundRefresh()
        }
        #else
        return self
        #endif
    }
}

#if os(iOS)
/// Perform background refresh - lightweight hub sync
private func performBackgroundRefresh() async {
    AppLogger.debug("🔄 Background refresh triggered")
    #if DEBUG
    let writesAtStart = ProcessDiskWrites.current()
    let startedInBackground = await MainActor.run { UIApplication.shared.applicationState == .background }
    defer {
        ProcessDiskWrites.logDelta(since: writesAtStart, label: "Background refresh", inBackground: startedInBackground)
    }
    #endif

    // Reschedule next refresh immediately for continuity (must be on main thread)
    await MainActor.run {
        BackgroundSyncScheduler.shared.scheduleAppRefresh()
    }

    // A background launch skips the early health checks that start the monitor. Without the current path the
    // refresh would read the previous process's cached offline state and give up before any work.
    let startedMonitor = await startNetworkMonitorAndAwaitCurrentState(AppRoot.container.networkMonitor)
    guard !Task.isCancelled else {
        await stopRefreshNetworkMonitor(startedByRefresh: startedMonitor)
        AppLogger.info("Background refresh cancelled before it started")
        return
    }

    let refreshCoordinator = await MainActor.run {
        AppRoot.container.backgroundRefreshCoordinator
    }
    let result = await refreshCoordinator.performAppRefresh()
    await stopRefreshNetworkMonitor(startedByRefresh: startedMonitor)
    let pending = await MainActor.run { AppRoot.container.syncCoordinator.pendingBackgroundRefreshSourceCount }
    let needsRecovery = await MainActor.run { AppRoot.container.syncCoordinator.hasPendingBackgroundRefresh }
    AppLogger.info("Background refresh returned succeeded=\(result.succeeded && result.didRunIncrementalSync && !needsRecovery) pendingSources=\(pending) needsRecovery=\(needsRecovery) errors=\(result.errorDescriptions.count)")
}

/// The scene stops the monitor when it backgrounds; a refresh that restarted it must not leave it
/// running in a process that is still in the background, where later path changes would start
/// health work outside the refresh budget.
@MainActor
private func stopRefreshNetworkMonitor(startedByRefresh: Bool) {
    guard startedByRefresh, UIApplication.shared.applicationState == .background else { return }
    AppRoot.container.networkMonitor.stopMonitoring()
}
#endif

#if DEBUG && os(iOS)
@_silgen_name("proc_pid_rusage")
private func ensembleProcPidRusage(_ pid: Int32, _ flavor: Int32, _ buffer: UnsafeMutablePointer<rusage_info_v4>) -> Int32

/// Measures what the process wrote to disk across a unit of work, in the two counters iOS reports:
/// bytes sent to storage and logical writes, the figure the daily disk-write limit is charged on.
/// Debug only: `proc_pid_rusage` is not public API on iOS.
private struct ProcessDiskWrites {
    let storageBytes: UInt64
    let logicalBytes: UInt64

    static func current() -> ProcessDiskWrites? {
        var info = rusage_info_v4()
        guard ensembleProcPidRusage(getpid(), RUSAGE_INFO_V4, &info) == 0 else { return nil }
        return ProcessDiskWrites(storageBytes: info.ri_diskio_byteswritten, logicalBytes: info.ri_logical_writes)
    }

    static func logDelta(since start: ProcessDiskWrites?, label: String, inBackground: Bool) {
        guard let start, let end = current() else {
            AppLogger.info("\(label) disk writes unavailable")
            return
        }
        AppLogger.info("\(label) disk writes storageBytes=\(end.storageBytes &- start.storageBytes) logicalBytes=\(end.logicalBytes &- start.logicalBytes) processStorageBytes=\(end.storageBytes) processLogicalBytes=\(end.logicalBytes) startedInBackground=\(inBackground)")
    }
}
#endif

#if DEBUG
/// Exercises the production overlay without library or provider mutations.
private struct ToastInteractionFixture: View {
    @State private var result = "No action"
    @State private var showingSheet = false
    @State private var behindTapCount = 0

    var body: some View {
        VStack(spacing: 24) {
            controls(context: "root")
            Button("Open sheet") { showingSheet = true }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Button {
                behindTapCount += 1
            } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Behind toast")
        }
        .sheet(isPresented: $showingSheet) {
            controls(context: "sheet")
                .frame(minWidth: 320, minHeight: 320)
        }
    }

    private func controls(context: String) -> some View {
        VStack(spacing: 24) {
            Text(result).accessibilityIdentifier("toast.fixture.result")
            Text("Behind taps: \(behindTapCount)")
            Button("Outside button") { result = "Outside confirmed" }
            Button("Show toast") {
                result = "No action"
                AppRoot.container.toastCenter.show(ToastPayload(
                    style: .info,
                    iconSystemName: "info.circle",
                    title: "Interaction test",
                    action: ToastAction(title: "Confirm") { result = "Action confirmed" },
                    isPersistent: true
                ))
            }
            .accessibilityIdentifier("toast.fixture.\(context).show")
        }
    }
}
#endif

/// The Settings… command. On macOS it opens the Settings window directly, so it works with no main window.
private struct SettingsCommandButton: View {
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        let isEnabled = EnsemblePlatformFeaturePolicy.currentCommandPolicy.providesSettingsShortcut
        Button("Settings…") {
            guard isEnabled else { return }
            #if os(macOS)
            openWindow(id: NavigationCoordinator.AuxiliaryPresentation.profile.windowID)
            #else
            NavigationCoordinator.openProfileFromActiveScene(fallback: AppRoot.container.navigationCoordinator)
            #endif
        }
        .keyboardShortcut(",", modifiers: .command)
        .disabled(!isEnabled)
    }
}
