import EnsembleCore
import OSLog
import SwiftUI

/// The composition root. The TV app owns the one container.
enum TVRoot {
    static let container = DependencyContainer()
    static let logger = Logger(subsystem: "com.videogorl.ensemble", category: "tv")
}

@main
struct EnsembleTVApp: App {
    var body: some Scene {
        WindowGroup {
            TVStatusView(container: TVRoot.container)
        }
    }
}
