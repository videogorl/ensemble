#if !os(tvOS)
import EnsembleDesignTokens
import Combine
import EnsembleCore
import EnsemblePersistence
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

/// Root view that renders the main content directly (no auth gate)
public struct RootView: View {
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.scenePhase) private var scenePhase
    @State private var usesExpandedPhoneBrowse = false
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    private var powerStateMonitor: PowerStateMonitor { dependencies.powerStateMonitor }
    @State private var navigationCoordinator: NavigationCoordinator
    @StateObject private var screenModels: RootScreenModels
    @State private var artworkDetailBackgroundContinuity = ArtworkDetailBackgroundContinuityStore()
    @State private var artistDetailArtworkContinuity = ArtistDetailArtworkContinuityStore()
    @State private var sourceActionPresenter = MediaSourceActionPresenter()
    @State private var isNowPlayingPresented = false
    @State private var finishNowPlayingCoverInteraction: (@MainActor () -> Void)?
    @State private var sidebarSelection: SidebarSelection? = .library(.home)
    @State private var browseRootReset: TabItem?
    @State private var rootSidebarChromeRegistration: RootSidebarChromeRegistration = .absent
    @State private var isSoftwareKeyboardVisible = false
    @State private var hasLoggedAutomationLaunchOptions = false
    @State private var hasAppliedAutomationNetworkState = false
    @State private var hasAppliedAutomationLaunchRoute = false
    @State private var hasAppliedAutomationPlaylistRefresh = false

    private var showsRootAurora: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom != .phone || usesExpandedPhoneBrowse
        #else
        true
        #endif
    }

    public init(dependencies: DependencyContainer) {
        let navigationCoordinator = NavigationCoordinator(
            foregroundWorkScheduler: dependencies.foregroundWorkScheduler
        )
        _navigationCoordinator = State(initialValue: navigationCoordinator)
        _screenModels = StateObject(wrappedValue: RootScreenModels(
            dependencies: dependencies,
            navigationCoordinator: navigationCoordinator
        ))
    }

    private var nowPlayingVM: NowPlayingViewModel { screenModels.nowPlaying }

    public var body: some View {
        RootSceneLayerHost(
            nowPlayingVM: nowPlayingVM,
            playbackService: dependencies.playbackService,
            isAuroraEnabled: settingsManager.auroraVisualizationEnabled && showsRootAurora && nowPlayingVM.currentTrack?.sourceCapabilities.supportsWaveform != false,
            isLowPowerMode: powerStateMonitor.isLowPowerMode,
            isNowPlayingPresented: $isNowPlayingPresented,
            isSoftwareKeyboardVisible: isSoftwareKeyboardVisible,
            sidebarChromeRegistration: rootSidebarChromeRegistration,
            supportsViewportNowPlayingPresentation: supportsViewportNowPlayingPresentation,
            presentNowPlaying: presentNowPlayingFromMiniPlayer,
            dismissNowPlaying: dismissNowPlaying,
            onCoverAppear: {
                if isNowPlayingPresented { endNowPlayingCoverInteraction() }
            },
            onCoverDismiss: {
                if !isNowPlayingPresented { endNowPlayingCoverInteraction() }
                completeNowPlayingDismissal()
            }
        ) {
            mainContentView
        }
        .auxiliaryPresentationSheets()
        .environment(sourceActionPresenter)
        .sheet(item: $sourceActionPresenter.pendingRequest, onDismiss: sourceActionPresenter.completeSelection) { request in
            MediaSourceActionPicker(request: request, presenter: sourceActionPresenter)
        }
        .alert("Replace Queue?", isPresented: Binding(
            get: { nowPlayingVM.isQueueReplacementConfirmationPresented },
            set: { isPresented in
                if !isPresented {
                    nowPlayingVM.cancelQueueReplacement()
                }
            }
        )) {
            Button("Cancel", role: .cancel) {
                nowPlayingVM.cancelQueueReplacement()
            }
            Button("Clear Queue and Play", role: .destructive) {
                nowPlayingVM.confirmQueueReplacement()
            }
        } message: {
            Text("This will replace the songs you added to the current queue.")
        }
        .environment(\.isViewportNowPlayingPresented, supportsViewportNowPlayingPresentation && isNowPlayingPresented)
        .environment(\.isNowPlayingCoverRequested, !supportsViewportNowPlayingPresentation && isNowPlayingPresented)
        .environment(\.isSoftwareKeyboardVisible, isSoftwareKeyboardVisible)
        .environment(\.artworkDetailBackgroundContinuity, artworkDetailBackgroundContinuity)
        .environment(\.artistDetailArtworkContinuity, artistDetailArtworkContinuity)
        .environment(navigationCoordinator)
        .modifier(AppAccent())
        .modifier(
            NowPlayingAccent(
                artwork: nowPlayingVM.artworkProjection,
                playback: nowPlayingVM.playbackProjection,
                isAppRoot: true
            )
        )
        .transaction { transaction in
            guard AutomationLaunchOptions.current.disableAnimations else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .onAppear {
            NavigationCoordinator.setActiveSceneCoordinator(navigationCoordinator)
            NavigationCoordinator.setActiveAuxiliaryCommandCoordinator(navigationCoordinator)
            dependencies.activeNowPlayingViewModel = nowPlayingVM
            logAutomationLaunchOptionsIfNeeded()
            applyAutomationNetworkStateIfNeeded()
            applyAutomationLaunchRouteIfNeeded()
            applyAutomationPlaylistRefreshIfNeeded()
        }
        .onDisappear {
            NavigationCoordinator.clearActiveSceneCoordinator(navigationCoordinator)
            NavigationCoordinator.clearActiveAuxiliaryCommandCoordinator(navigationCoordinator)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                NavigationCoordinator.setActiveSceneCoordinator(navigationCoordinator)
                NavigationCoordinator.setActiveAuxiliaryCommandCoordinator(navigationCoordinator)
                applyAutomationLaunchRouteIfNeeded()
                applyAutomationPlaylistRefreshIfNeeded()
            }
        }
        .onChange(of: navigationCoordinator.selectedTab, initial: true) { _, tab in
            syncSidebarSelection(to: tab)
        }
        // Sign-out can bring back the same rows as read-only. Close their pages on the account change itself.
        .onChange(of: dependencies.cloudPlaylistService.generation) {
            navigationCoordinator.removeCloudPlaylistRoutes(except: [])
        }
        .onChange(of: dependencies.cloudPlaylistService.playlistIDs) { _, ids in
            navigationCoordinator.removeCloudPlaylistRoutes(except: ids)
        }
        .onChange(of: navigationCoordinator.externalRouteSequence) {
            if usesNativeBrowse {
                // External routes target a library stack, never a transient Pin tab.
                sidebarSelection = .library(navigationCoordinator.selectedTab)
            }
            if isNowPlayingPresented {
                dismissNowPlaying()
            }
        }
        .onChange(of: navigationCoordinator.pendingNavigation != nil) { _, hasPendingNavigation in
            guard hasPendingNavigation else { return }
            if isNowPlayingPresented {
                dismissNowPlaying()
            } else {
                completeNowPlayingDismissal()
            }
        }
        .onChange(of: navigationCoordinator.pendingNowPlayingRequest) {
            applyNowPlayingAutomationRequest()
        }
        .onChange(of: navigationCoordinator.pendingPlaybackRequest) {
            applyPlaybackAutomationRequest()
        }
        .onChange(of: navigationCoordinator.pendingSyncMode) {
            applySyncAutomationRequest()
        }
        #if DEBUG
        .overlay(alignment: .topLeading) {
            if AutomationLaunchOptions.current.isEnabled {
                AutomationPlaybackProbe(
                    playback: dependencies.playbackService, network: dependencies.networkMonitor,
                    seededTrackIDs: dependencies.cloudPlaylistService.automationSeededTrackIDs
                )
            }
        }
        .overlay(alignment: .topLeading) {
            if AutomationLaunchOptions.current.isEnabled {
                AutomationListeningProbe(dependencies: dependencies)
            }
        }
        #endif
        .onChange(of: navigationCoordinator.pendingAutomationSurface) {
            guard let surface = navigationCoordinator.pendingAutomationSurface else { return }
            navigationCoordinator.pendingAutomationSurface = nil
            applyAutomationSurface(surface, source: "deepLink")
        }
        #if canImport(UIKit)
        .onReceive(Self.softwareKeyboardVisibilityPublisher) { newValue in
            if newValue != isSoftwareKeyboardVisible {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    isSoftwareKeyboardVisible = newValue
                }
            }
        }
        #endif
        .onDisappear(perform: endNowPlayingCoverInteraction)
        .task {
            screenModels.library.start()
            screenModels.home.start()
            screenModels.pinned.start()
            let deps = dependencies
            logRootTaskStart()
            #if os(macOS)
            await deps.accountManager.loadAccountsAsync()
            #else
            if deps.accountManager.credentialLoadState != .loaded { deps.accountManager.loadAccounts() }
            #endif
            #if DEBUG
            await applyAutomationSignInIfNeeded()
            #if targetEnvironment(simulator)
            await AutomationFixture.seed(into: deps)
            #endif
            #endif
            // Pre-populate server health states so tracks from unchecked servers
            // are dimmed until health checks confirm reachability.
            deps.serverHealthChecker.prepopulateUnknownStates()
            deps.syncCoordinator.refreshProviders()
            #if os(macOS)
            if await deps.foregroundWorkScheduler.waitUntilAllowed(.systemMediaIndexing, policy: .idleOnly),
               await deps.siriMediaIndexStore.loadIndex(maxAge: 3600) == nil {
                _ = await deps.siriMediaIndexStore.rebuildIndex()
            }
            #endif
        }
        .macRootWindowMinimumFrame(usesNativeBrowse: usesNativeBrowse)
        .macViewportNowPlayingWindowChromeHidden(isNowPlayingPresented)
        .modifier(ExternalDisplayNowPlayingModifier(viewModel: nowPlayingVM))
    }

    private func logAutomationLaunchOptionsIfNeeded() {
        guard !hasLoggedAutomationLaunchOptions else { return }
        hasLoggedAutomationLaunchOptions = true
        AutomationLaunchOptions.current.logLaunchIfNeeded()
    }

    #if DEBUG
    /// Signs a fresh simulator in from `ENSEMBLE_AUTOMATION_PLEX_TOKEN` (see `AutomationSignIn`).
    private func applyAutomationSignInIfNeeded() async {
        guard let token = AutomationSignIn.token else { return }
        let model = AddPlexAccountViewModel(
            authService: dependencies.authService,
            accountDiscoveryService: dependencies.accountDiscoveryService,
            accountManager: dependencies.accountManager,
            syncCoordinator: dependencies.syncCoordinator
        )
        AutomationSignIn.status = await model.signInForAutomation(token: token)
        UserJourneyLogger.log(context: "automation", event: "signIn", details: ["status": AutomationSignIn.status])
    }
    #endif

    private func applyAutomationNetworkStateIfNeeded() {
        guard !hasAppliedAutomationNetworkState else { return }
        hasAppliedAutomationNetworkState = true

        let options = AutomationLaunchOptions.current
        guard options.simulateOffline else { return }

        #if DEBUG
        dependencies.networkMonitor.simulateOffline(true)
        #else
        EnsembleLogger.info("Automation offline simulation requested in a non-debug build; ignoring")
        #endif
    }

    private func applyAutomationLaunchRouteIfNeeded() {
        guard !hasAppliedAutomationLaunchRoute,
              let startSurface = AutomationLaunchOptions.current.startSurface
        else { return }

        hasAppliedAutomationLaunchRoute = true
        applyAutomationSurface(startSurface, source: "launchArgument")
    }

    /// Opens an automation surface at its root, for launch arguments and `debug/open` alike.
    private func applyAutomationSurface(_ surface: AutomationSurface, source: String) {
        guard usesNativeBrowse else {
            navigationCoordinator.routeAutomationSurface(surface, source: source)
            return
        }
        // Sidebar shells expose app settings through the Profile presentation.
        if surface == .settings {
            navigationCoordinator.routeAutomationSurface(.profile, source: source + ".settingsAlias")
            return
        }
        if let tab = surface.tab {
            clearSidebarPinPath()
            sidebarSelection = .library(tab)
            browseRootReset = tab
        }
        navigationCoordinator.routeAutomationSurface(surface, source: source)
    }

    private func applyAutomationPlaylistRefreshIfNeeded() {
        guard !hasAppliedAutomationPlaylistRefresh,
              AutomationLaunchOptions.current.refreshPlaylists
        else { return }

        hasAppliedAutomationPlaylistRefresh = true
        Task {
            UserJourneyLogger.log(
                context: "automation",
                event: "playlistRefreshRequested",
                details: ["source": "launchArgument"]
            )
            await dependencies.syncCoordinator.syncPlaylistsOnly()
            UserJourneyLogger.log(
                context: "automation",
                event: "playlistRefreshCompleted",
                details: ["source": "launchArgument"]
            )
        }
    }

    private func logRootTaskStart() {
        if let launchTime = EnsembleStartupTiming.launchTime {
            let elapsed = Date().timeIntervalSince(launchTime)
            EnsembleLogger.info("PERF_LAUNCH: rootView.task.start elapsed=\(String(format: "%.3f", elapsed))s")
        } else {
            EnsembleLogger.info("PERF_LAUNCH: rootView.task.start elapsed=unknown")
        }
    }

    #if canImport(UIKit)
    private static var softwareKeyboardVisibilityPublisher: AnyPublisher<Bool, Never> {
        Publishers.Merge(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
                .map { _ in true },
            NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)
                .map { _ in false }
        )
        .removeDuplicates()
        .eraseToAnyPublisher()
    }
    #endif

    @ViewBuilder
    private var mainContentView: some View {
        switch EnsemblePlatformFeaturePolicy.current.rootNavigationShell {
        case .nativeBrowse:
            SidebarView(
                nowPlayingVM: nowPlayingVM,
                viewModels: screenModels,
                selection: $sidebarSelection,
                browseRootReset: $browseRootReset,
                rootSidebarChromeRegistrationHandler: updateRootSidebarChromeRegistration
            )
        case .tabs:
            if #available(iOS 27.0, macOS 27.0, *), supportsAdaptivePhoneBrowse {
                GeometryReader { geometry in
                    let expanded = PhoneBrowseNavigation.usesSidebar(size: geometry.size)
                    SidebarView(
                        nowPlayingVM: nowPlayingVM,
                        viewModels: screenModels,
                        selection: $sidebarSelection,
                        browseRootReset: $browseRootReset,
                        adaptsToPhone: true,
                        wantsPhoneTabs: !expanded,
                        rootSidebarChromeRegistrationHandler: updateRootSidebarChromeRegistration
                    )
                    .onAppear { usesExpandedPhoneBrowse = expanded }
                    .onChange(of: expanded) { usesExpandedPhoneBrowse = $0 }
                }
            } else {
                MainTabView(nowPlayingVM: nowPlayingVM, viewModels: screenModels)
            }
        }
    }

    private var supportsAdaptivePhoneBrowse: Bool {
        #if os(iOS)
        if #available(iOS 27.0, *) {
            return UIDevice.current.userInterfaceIdiom == .phone
        }
        #endif
        return false
    }

    private var usesNativeBrowse: Bool {
        EnsemblePlatformFeaturePolicy.current.usesNativeBrowse || usesExpandedPhoneBrowse
    }

    private func updateRootSidebarChromeRegistration(_ registration: RootSidebarChromeRegistration) {
        if rootSidebarChromeRegistration != registration {
            rootSidebarChromeRegistration = registration
        }
    }

    private var supportsViewportNowPlayingPresentation: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    private func presentNowPlayingFromMiniPlayer() {
        setNowPlayingPresented(true)
    }

    private func setNowPlayingPresented(_ presented: Bool) {
        guard isNowPlayingPresented != presented else { return }
        let finish = dependencies.foregroundWorkScheduler.beginNowPlayingInteraction()
        let animation = Animation.interactiveSpring(response: 0.4, dampingFraction: 0.9)
        if supportsViewportNowPlayingPresentation {
            withAnimation(animation, completionCriteria: .removed) {
                isNowPlayingPresented = presented
            } completion: {
                finish()
                if !presented && !isNowPlayingPresented {
                    completeNowPlayingDismissal()
                }
            }
        } else {
            let cancelsUnattachedCover = !presented && finishNowPlayingCoverInteraction != nil
            endNowPlayingCoverInteraction()
            if !cancelsUnattachedCover { finishNowPlayingCoverInteraction = finish }
            isNowPlayingPresented = presented
            if cancelsUnattachedCover { finish() }
        }
    }

    private func endNowPlayingCoverInteraction() {
        let finish = finishNowPlayingCoverInteraction
        finishNowPlayingCoverInteraction = nil
        finish?()
    }

    /// Applies a `debug/now-playing` request through the same calls as the buttons.
    private func applyNowPlayingAutomationRequest() {
        guard let request = navigationCoordinator.pendingNowPlayingRequest else { return }
        navigationCoordinator.pendingNowPlayingRequest = nil
        let viewModel = nowPlayingVM
        if let shuffle = request.shuffle, shuffle != viewModel.isShuffleEnabled {
            viewModel.toggleShuffle()
        }
        if let repeatMode = request.repeatMode {
            viewModel.setRepeatMode(repeatMode)
        }
        if let autoplay = request.autoplay, autoplay != viewModel.isAutoplayEnabled {
            viewModel.toggleAutoplay()
        }
        if let page = request.page {
            viewModel.setDrawer(NowPlayingDrawer(page))
            if !isNowPlayingPresented {
                presentNowPlayingFromMiniPlayer()
            }
        }
    }

    /// Applies a `debug/sync` request through the coordinator's refresh entry points.
    private func applySyncAutomationRequest() {
        guard let mode = navigationCoordinator.pendingSyncMode else { return }
        navigationCoordinator.pendingSyncMode = nil
        Task { @MainActor in
            UserJourneyLogger.log(context: "automation", event: "syncStarted", details: ["mode": mode.rawValue])
            switch mode {
            case .full: await dependencies.syncCoordinator.syncAll()
            case .incremental: await dependencies.syncCoordinator.syncAllIncremental()
            }
            UserJourneyLogger.log(context: "automation", event: "syncFinished", details: ["mode": mode.rawValue])
        }
    }

    /// Applies a `debug/play` or `debug/transport` request through the transport calls.
    private func applyPlaybackAutomationRequest() {
        guard let request = navigationCoordinator.pendingPlaybackRequest else { return }
        navigationCoordinator.pendingPlaybackRequest = nil
        let playback = dependencies.playbackService
        switch request.action {
        case let .play(trackKeys, startIndex, collection):
            Task { @MainActor in
                let sourceKeys = dependencies.accountManager.enabledSources().map(\.compositeKey)
                var tracks: [Track] = []
                for key in trackKeys {
                    var found: Track?
                    for sourceKey in sourceKeys {
                        // A full playback identity ("<source>||<ratingKey>") is accepted too.
                        let ratingKey = key.components(separatedBy: "||").last ?? key
                        if let cd = try? await dependencies.libraryRepository.fetchTrack(ratingKey: ratingKey, sourceCompositeKey: sourceKey) {
                            found = Track(from: cd)
                            break
                        }
                    }
                    guard let found else {
                        UserJourneyLogger.log(context: "automation", event: "playbackRequestFailed", details: ["reason": "trackNotFound", "track": key])
                        return
                    }
                    tracks.append(found)
                }
                // Debug links can arrive within a second of a cold launch, before the Plex connection is
                // resolved; settle it first so the request tests playback, not launch timing.
                if tracks.indices.contains(startIndex),
                    let serverKey = MediaSourceIdentity.serverSourceKey(from: tracks[startIndex].sourceCompositeKey)
                {
                    try? await dependencies.syncCoordinator.refreshConnection(forServerKey: serverKey)
                }
                if let collection {
                    await playback.play(tracks: tracks, startingAt: startIndex, context: .media(
                        source: collection.source, id: collection.id, sourceCompositeKey: nil, displayName: "Automation"))
                } else {
                    await playback.play(tracks: tracks, startingAt: startIndex)
                }
            }
        case .pause: playback.pause()
        case .resume: playback.resume()
        case .next: playback.next()
        case .previous: playback.previous()
        case let .seek(seconds): playback.seek(to: seconds)
        }
    }

    private func dismissNowPlaying() {
        setNowPlayingPresented(false)
    }

    private func syncSidebarSelection(to tab: TabItem) {
        guard usesNativeBrowse else { return }
        guard sidebarSelection?.correspondingTab != tab else { return }

        switch tab {
        case .home, .songs, .artists, .albums, .genres, .playlists, .favorites, .search, .stats:
            clearSidebarPinPath()
            sidebarSelection = .library(tab)
        case .downloads, .settings:
            return
        }
    }

    private func completeNowPlayingDismissal() {
        guard let pending = navigationCoordinator.pendingNavigation else { return }
        navigationCoordinator.pendingNavigation = nil

        let targetTab: TabItem
        if usesNativeBrowse {
            clearSidebarPinPath()
            targetTab = NavigationCoordinator.targetTab(for: pending.destination)
            navigationCoordinator.beginRouteTransition(in: targetTab)
            sidebarSelection = .library(targetTab)
        } else {
            targetTab = pending.tab
        }

        navigationCoordinator.selectedTab = targetTab
        navigationCoordinator.push(pending.destination, in: targetTab)
    }

    private func clearSidebarPinPath() {
        guard sidebarSelection?.isPinnedDetailSelection == true,
              let tab = sidebarSelection?.correspondingTab
        else { return }

        navigationCoordinator.setPath([], for: tab)
    }
}

private extension View {
    @ViewBuilder
    func macRootWindowMinimumFrame(usesNativeBrowse: Bool) -> some View {
        #if os(macOS)
        self.frame(
            minWidth: usesNativeBrowse
                ? EnsembleScaffold.RootWindow.nativeBrowseMacMinimumWidth
                : EnsembleScaffold.RootWindow.macMinimumWidth,
            minHeight: EnsembleScaffold.RootWindow.macMinimumHeight
        )
        #else
        self
        #endif
    }

    @ViewBuilder
    func macViewportNowPlayingWindowChromeHidden(_ isHidden: Bool) -> some View {
        #if os(macOS)
        self.background(
            MacWindowNowPlayingChromeBridge(
                isHidden: isHidden
            )
        )
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct MacWindowNowPlayingChromeBridge: NSViewRepresentable {
    let isHidden: Bool

    func makeNSView(context: Context) -> NowPlayingChromeProbeView {
        let view = NowPlayingChromeProbeView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    func updateNSView(_ nsView: NowPlayingChromeProbeView, context: Context) {
        nsView.isToolbarHidden = isHidden
        nsView.applyWindowChrome()
    }

    final class NowPlayingChromeProbeView: NSView {
        var isToolbarHidden = false
        private weak var appliedWindow: NSWindow?
        private var didCaptureOriginalChrome = false
        private var originalTitle: String?
        private var originallyUsedFullSizeContentView = false
        private var originalTitleVisibility: NSWindow.TitleVisibility?
        private var originalTitlebarAppearsTransparent: Bool?
        private var originalTitlebarSeparatorStyle: NSTitlebarSeparatorStyle?
        private var originalToolbarStyle: NSWindow.ToolbarStyle?
        private var originalToolbarBaselineSeparatorVisibility: Bool?
        private var originalToolbarChromeViewVisibility: [ObjectIdentifier: (view: NSView, isHidden: Bool)] = [:]
        private var isReapplyScheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()

            if let appliedWindow, appliedWindow !== window {
                restoreAppliedWindowIfNeeded()
                self.appliedWindow = nil
            }

            applyWindowChrome()
        }

        func applyWindowChrome() {
            guard let window else {
                restoreAppliedWindowIfNeeded()
                return
            }

            if appliedWindow !== window {
                restoreAppliedWindowIfNeeded()
                appliedWindow = window
            }

            if isToolbarHidden {
                applyNowPlayingChrome(on: window)
            } else {
                restoreWindowChrome(on: window)
            }
        }

        override func removeFromSuperview() {
            restoreAppliedWindowIfNeeded()
            super.removeFromSuperview()
        }

        deinit {
            restoreAppliedWindowIfNeeded()
        }

        private func restoreAppliedWindowIfNeeded() {
            guard let appliedWindow else { return }
            restoreWindowChrome(on: appliedWindow)
            self.appliedWindow = nil
        }

        private func applyNowPlayingChrome(on window: NSWindow) {
            captureOriginalChromeIfNeeded(from: window)
            applyHiddenTitlebarChrome(on: window)
            setToolbarChromeHidden(true, on: window)

            validateWindowButtons(on: window)
            scheduleToolbarReapplyIfNeeded(for: window)
        }

        private func applyHiddenTitlebarChrome(on window: NSWindow) {
            window.title = ""
            window.styleMask.insert(.fullSizeContentView)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
        }

        private func captureOriginalChromeIfNeeded(from window: NSWindow) {
            guard !didCaptureOriginalChrome else { return }

            didCaptureOriginalChrome = true
            originalTitle = window.title
            originallyUsedFullSizeContentView = window.styleMask.contains(.fullSizeContentView)
            originalTitleVisibility = window.titleVisibility
            originalTitlebarAppearsTransparent = window.titlebarAppearsTransparent
            originalTitlebarSeparatorStyle = window.titlebarSeparatorStyle
            originalToolbarStyle = window.toolbarStyle
        }

        private func restoreWindowChrome(on window: NSWindow) {
            guard didCaptureOriginalChrome else { return }

            restoreToolbarItems(on: window.toolbar)

            if let originalTitle {
                window.title = originalTitle
            }

            if !originallyUsedFullSizeContentView && window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.remove(.fullSizeContentView)
            }

            if let originalTitleVisibility {
                window.titleVisibility = originalTitleVisibility
            }

            if let originalTitlebarAppearsTransparent {
                window.titlebarAppearsTransparent = originalTitlebarAppearsTransparent
            }

            if let originalTitlebarSeparatorStyle {
                window.titlebarSeparatorStyle = originalTitlebarSeparatorStyle
            }

            if let originalToolbarStyle {
                window.toolbarStyle = originalToolbarStyle
            }

            didCaptureOriginalChrome = false
            originalTitle = nil
            originalTitleVisibility = nil
            originalTitlebarAppearsTransparent = nil
            originalTitlebarSeparatorStyle = nil
            originalToolbarStyle = nil
            isReapplyScheduled = false
        }

        private func scheduleToolbarReapplyIfNeeded(for window: NSWindow) {
            guard !isReapplyScheduled else { return }
            isReapplyScheduled = true

            DispatchQueue.main.async { [weak self, weak window] in
                guard let self else { return }
                self.isReapplyScheduled = false
                guard self.isToolbarHidden,
                      let window,
                      self.appliedWindow === window else {
                    return
                }

                self.applyHiddenTitlebarChrome(on: window)
                self.setToolbarChromeHidden(true, on: window)
                self.validateWindowButtons(on: window)
            }
        }

        private func setToolbarChromeHidden(_ isHidden: Bool, on window: NSWindow) {
            guard let toolbar = window.toolbar else { return }

            if originalToolbarBaselineSeparatorVisibility == nil {
                originalToolbarBaselineSeparatorVisibility = toolbar.showsBaselineSeparator
            }
            toolbar.showsBaselineSeparator = !isHidden

            let protectedWindowButtons = protectedWindowButtonIdentifiers(in: window)

            toolbar.visibleItems?.forEach { item in
                toolbarChromeViews(for: item).forEach { chromeView in
                    guard !protectedWindowButtons.contains(ObjectIdentifier(chromeView)) else { return }
                    setToolbarChromeView(chromeView, hidden: isHidden)
                }
            }

            setTitlebarHostChromeHidden(
                isHidden,
                in: window,
                protectedWindowButtons: protectedWindowButtons
            )
        }

        private func protectedWindowButtonIdentifiers(in window: NSWindow) -> Set<ObjectIdentifier> {
            Set(
                [
                    window.standardWindowButton(.closeButton),
                    window.standardWindowButton(.miniaturizeButton),
                    window.standardWindowButton(.zoomButton)
                ]
                .compactMap { $0 }
                .map(ObjectIdentifier.init)
            )
        }

        private func toolbarChromeViews(for item: NSToolbarItem) -> [NSView] {
            guard let itemView = item.view else { return [] }

            var views = [itemView]
            var candidateView = itemView.superview

            while let candidate = candidateView {
                let className = NSStringFromClass(type(of: candidate))
                let superviewClassName = candidate.superview.map { NSStringFromClass(type(of: $0)) } ?? ""

                if className.contains("ToolbarItem") ||
                    className.contains("NSToolbarItem") ||
                    superviewClassName.contains("ToolbarView") {
                    views.append(candidate)
                    break
                }

                candidateView = candidate.superview
            }

            return views
        }

        private func setTitlebarHostChromeHidden(
            _ isHidden: Bool,
            in window: NSWindow,
            protectedWindowButtons: Set<ObjectIdentifier>
        ) {
            guard let themeFrame = window.contentView?.superview else { return }
            themeFrame.allDescendants().forEach { view in
                guard !protectedWindowButtons.contains(ObjectIdentifier(view)),
                      shouldHideTitlebarHostChrome(view) else {
                    return
                }

                setToolbarChromeView(view, hidden: isHidden)
            }
        }

        private func shouldHideTitlebarHostChrome(_ view: NSView) -> Bool {
            guard isInsideTitlebarContainer(view) else { return false }

            let className = NSStringFromClass(type(of: view))
            let layerClassName = view.layer.map { NSStringFromClass(type(of: $0)) } ?? ""

            return className.contains("NSToolbarView") ||
                className.contains("NSGlassContainerView") ||
                className.contains("NSToolbarPlatterView") ||
                className.contains("NSGlassEffectView") ||
                className.contains("_NSTitlebarDecorationView") ||
                className.contains("NSTitlebarContainerBlockingView") ||
                layerClassName.contains("CABackdropLayer")
        }

        private func isInsideTitlebarContainer(_ view: NSView) -> Bool {
            var candidateView = view.superview
            while let candidate = candidateView {
                if NSStringFromClass(type(of: candidate)).contains("NSTitlebarContainerView") {
                    return true
                }
                candidateView = candidate.superview
            }
            return false
        }

        private func setToolbarChromeView(_ view: NSView, hidden: Bool) {
            let identifier = ObjectIdentifier(view)
            if originalToolbarChromeViewVisibility[identifier] == nil {
                originalToolbarChromeViewVisibility[identifier] = (view, view.isHidden)
            }
            view.isHidden = hidden
        }

        private func restoreToolbarItems(on toolbar: NSToolbar?) {
            if let originalToolbarBaselineSeparatorVisibility {
                toolbar?.showsBaselineSeparator = originalToolbarBaselineSeparatorVisibility
                self.originalToolbarBaselineSeparatorVisibility = nil
            }

            for (_, visibility) in originalToolbarChromeViewVisibility {
                visibility.view.isHidden = visibility.isHidden
            }
            originalToolbarChromeViewVisibility.removeAll()
        }

        private func validateWindowButtons(on window: NSWindow) {
            #if DEBUG
            let buttonTypes: [NSWindow.ButtonType] = [
                .closeButton,
                .miniaturizeButton,
                .zoomButton
            ]

            for buttonType in buttonTypes {
                guard let button = window.standardWindowButton(buttonType), !button.isHidden else {
                    EnsembleLogger.debug("[NowPlayingChrome] Missing or hidden standard window button: \(buttonType.rawValue)")
                    continue
                }
            }
            #endif
        }
    }
}

private extension NSView {
    func allDescendants() -> [NSView] {
        subviews + subviews.flatMap { $0.allDescendants() }
    }
}
#endif

#if DEBUG
/// Invisible element exposing playback state to UI tests (automation launches only).
/// Value: `pid=123|state=playing|id=<ratingKey>|pos=12.3|dur=182.0|idx=0|count=5|mix=0|net=online(wifi)|err=|fb=|skip=0|src=stream|toast=`. `fb` is `marked` once the
/// current track's original is known damaged and `forced` once it fell back to a transcode.
private struct AutomationPlaybackProbe: View {
    let playback: PlaybackService
    let network: NetworkMonitor
    let seededTrackIDs: [String]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            Color.clear
                .frame(width: 2, height: 2)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier(AutomationIdentifiers.playbackProbe)
                .accessibilityValue(value)
        }
    }

    private var value: String {
        var error = ""
        let state: String
        switch playback.playbackState {
        case .stopped: state = "stopped"
        case .loading: state = "loading"
        case .buffering: state = "buffering"
        case .playing: state = "playing"
        case .paused: state = "paused"
        case let .failed(message): state = "failed"; error = message.replacingOccurrences(of: "|", with: "/")
        }
        return [
            "pid=\(ProcessInfo.processInfo.processIdentifier)",
            "state=\(state)",
            "id=\(playback.currentTrack?.id ?? "")",
            "scopedID=\(playback.currentTrack?.sourceScopedID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")",
            "sharedSeed=\(seededTrackIDs.compactMap { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) }.joined(separator: ","))",
            "pos=\(String(format: "%.1f", playback.currentTimeValue))",
            "dur=\(String(format: "%.1f", playback.duration))",
            "idx=\(playback.currentQueueIndex)",
            "count=\(playback.queue.count)",
            "mix=\(playback.isSmartMixTransitionActive ? 1 : 0)",
            "net=\(network.networkState)".replacingOccurrences(of: " ", with: ""),
            "err=\(error)",
            "fb=\(playback.automationFallbackStatus)",
            "skip=\(playback.automationReachedBySkippingFailure ? 1 : 0)",
            "src=\(playback.automationPlaybackSource)",
            "toast=\((playback.automationToastTitle ?? "").replacingOccurrences(of: "|", with: "/"))",
        ].joined(separator: "|")
    }
}

/// Invisible element exposing the listening log, sign-in and sync state to UI tests (automation launches only).
/// Value: `signin=signedIn|accounts=1|syncing=0|enabled=1|rows=12|ensemble=2|plexHistory=10|appleCountDelta=0|`
/// then, for the newest row Ensemble recorded itself, `latest.id`, `latest.track`, `latest.secs`, `latest.dur`,
/// `latest.completed`, `latest.skipped`, `latest.origin`, `latest.ctxKind`, `latest.ctxID`, `latest.device`, `latest.platform`.
private struct AutomationListeningProbe: View {
    let dependencies: DependencyContainer
    @State private var value = "starting"

    var body: some View {
        Color.clear
            .frame(width: 2, height: 2)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier(AutomationIdentifiers.listeningProbe)
            .accessibilityValue(value)
            .task {
                while !Task.isCancelled {
                    value = await snapshot()
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
    }

    private func snapshot() async -> String {
        var fields = [
            "signin=\(AutomationSignIn.status.replacingOccurrences(of: "|", with: "/"))",
            "accounts=\(dependencies.accountManager.plexAccounts.count)",
            "syncing=\(dependencies.syncCoordinator.isSyncing ? 1 : 0)",
            "enabled=\(SettingsManager.isListeningHistoryEnabled() ? 1 : 0)",
        ]
        guard let repository = dependencies.listeningHistoryRepository as? ListeningHistoryRepository,
              let log = try? await repository.automationSnapshot() else { return (fields + ["rows=unavailable"]).joined(separator: "|") }
        fields.append("rows=\(log.rows)")
        for origin in ["ensemble", "plexHistory", "appleCountDelta"] { fields.append("\(origin)=\(log.rowsByOrigin[origin] ?? 0)") }
        if let row = log.latestEnsemble {
            fields += [
                "latest.id=\(row.id)",
                "latest.track=\(row.trackKey)",
                "latest.secs=\(String(format: "%.1f", row.secondsListened))",
                "latest.dur=\(String(format: "%.1f", row.duration))",
                "latest.completed=\(row.completed ? 1 : 0)",
                "latest.skipped=\(row.skipped ? 1 : 0)",
                "latest.origin=\(row.origin.rawValue)",
                "latest.ctxKind=\(row.contextKind ?? "")",
                "latest.ctxID=\(row.contextID ?? "")",
                "latest.device=\((row.deviceName ?? "").replacingOccurrences(of: "|", with: "/"))",
                "latest.platform=\(row.devicePlatform ?? "")",
            ]
        }
        return fields.joined(separator: "|")
    }
}
#endif
#endif
