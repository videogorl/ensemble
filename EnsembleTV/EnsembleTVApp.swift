import EnsembleCore
import EnsembleUI
import OSLog
import SwiftUI
import UIKit

/// The composition root. The TV app owns the one container.
enum TVRoot {
    static let container = DependencyContainer()
    static let logger = Logger(subsystem: "com.videogorl.ensemble", category: "tv")
    /// The launch sequence in flight; scripted runs wait for it before starting playback, because the
    /// startup sync prunes queued tracks whose source it does not know.
    @MainActor static var startUpTask: Task<Void, Never>?
    @MainActor static let navigationCoordinator = NavigationCoordinator(foregroundWorkScheduler: container.foregroundWorkScheduler)
    /// The browse screens' view models, built when the first screen needs them.
    @MainActor static let screens = TVScreenModels(dependencies: container)
    /// The one Now Playing model, built when the screen is first needed.
    @MainActor static let nowPlaying: NowPlayingViewModel = {
        let viewModel = NowPlayingViewModel(dependencies: container, navigationCoordinator: navigationCoordinator)
        viewModel.start()
        container.activeNowPlayingViewModel = viewModel
        return viewModel
    }()

    /// The launch sequence the macOS app runs: monitor the network (playback and sync treat an
    /// unmonitored one as offline), load the saved account, register its sync providers, then
    /// health-check and run the startup sync.
    @MainActor
    static func startUp() async {
        container.networkMonitor.startMonitoring()
        await container.accountManager.loadAccountsAsync()
        container.serverHealthChecker.prepopulateUnknownStates()
        container.syncCoordinator.refreshProviders()
        for _ in 0..<10 where container.networkMonitor.networkState == .unknown {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        await container.syncCoordinator.performStartupHealthChecks()
        await container.syncCoordinator.performStartupSync()
    }
}

/// CloudKit pushes need APNs registration and a forward to the shared Core handler.
final class TVAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // The session log, as on iOS: Core, API and Persistence loggers are wired by the container.
        let logService = TVRoot.container.persistentLogService
        EnsembleUI.EnsembleLogger.fileLogHandler = logService.logHandler
        logService.startSession(launch: .classify(
            hasUserActivity: launchOptions?[.userActivityDictionary] != nil,
            hasURL: launchOptions?[.url] != nil,
            hasRemoteNotification: false
        ))
        application.registerForRemoteNotifications()
        TVRoot.startUpTask = Task { await TVRoot.startUp() }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        TVRoot.logger.info("Registered for remote notifications")
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        TVRoot.logger.error("Remote notification registration failed: \(error.localizedDescription, privacy: .public)")
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        Task {
            let didHandle = await TVRoot.container.cloudSyncService.handleRemoteNotification(userInfo: userInfo)
            completionHandler(didHandle ? .newData : .noData)
        }
    }
}

@main
struct EnsembleTVApp: App {
    @UIApplicationDelegateAdaptor(TVAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            TVRootView(container: TVRoot.container, models: TVRoot.screens, nowPlaying: TVRoot.nowPlaying)
            .environment(TVRoot.container)
            .environment(TVRoot.navigationCoordinator)
            .mediaSourceActionHost()
            .preferredColorScheme(.dark)
        }
    }
}
