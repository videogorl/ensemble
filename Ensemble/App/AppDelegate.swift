#if os(iOS)
import Foundation
import UIKit
import EnsembleCore
import EnsembleSiriShared

class AppDelegate: NSObject, UIApplicationDelegate {
    /// Process-level launch timestamp for TTFMP measurement.
    static let launchTime = Date()

    var stageFlowRotationSupportTokens: Set<UUID> = []

    /// Stored early health check task so Siri playback can await launch work instead of duplicating checks.
    var earlyHealthCheckTask: Task<Void, Never>?
    var playbackRestoreTask: Task<Void, Never>?
    var startupSyncTask: Task<Void, Never>?
    var startupRestoreWasSuppressedForSiri = false

    /// Starts the launch work that needs a foreground process (health checks, WebSockets, startup sync, Siri/Spotlight
    /// refresh, diagnostics) once per process. See `startForegroundLaunchWork()`.
    var foregroundLaunchWorkGate = ForegroundLaunchWorkGate()

    /// Set synchronously when iOS delivers a Siri intent during launch so restoration does not overwrite Siri playback.
    var hasPendingSiriIntent = false

    static let appGroupIdentifier = SiriSharedConstants.appGroupIdentifier
}
#endif
