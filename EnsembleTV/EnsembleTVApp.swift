import EnsembleCore
import OSLog
import SwiftUI
import UIKit

/// The composition root. The TV app owns the one container.
enum TVRoot {
    static let container = DependencyContainer()
    static let logger = Logger(subsystem: "com.videogorl.ensemble", category: "tv")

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
        application.registerForRemoteNotifications()
        Task { await TVRoot.startUp() }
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
            TVStatusView(container: TVRoot.container)
        }
    }
}
