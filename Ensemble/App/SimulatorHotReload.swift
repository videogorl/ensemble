#if DEBUG && os(iOS) && targetEnvironment(simulator) && ENSEMBLE_HOT_RELOAD
import SwiftUI
import UIKit

/// The opt-in simulator build receives this notification from the injected library.
struct SimulatorHotReload<Content: View>: View {
    @State private var revision = 0
    @State private var status: String?
    @State private var isError = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            // Recreate the subtree so SwiftUI calls the edited bodies again.
            .id(revision)
            .overlay(alignment: .top) {
                if let status {
                    Text(status)
                        .font(.caption2.monospaced())
                        .lineLimit(2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(.white)
                        .background(isError ? Color.red : Color.black.opacity(0.85), in: Capsule())
                        .padding(.horizontal, 12)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("automation.hotReload.status")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .init("EnsembleHotReloadStatus"))) { event in
                status = event.userInfo?["message"] as? String
                isError = event.userInfo?["failed"] as? Bool ?? false
                if event.userInfo?["reloaded"] as? Bool == true {
                    revision += 1
                    Self.refreshVisibleWindows()
                }
            }
    }

    private static func refreshVisibleWindows() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes
        where scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive {
            for window in scene.windows where !window.isHidden && window.alpha > 0 {
                window.setNeedsLayout()
                window.setNeedsDisplay()
                refresh(window.rootViewController)
            }
        }
    }

    private static func refresh(_ controller: UIViewController?) {
        guard let controller else { return }
        if let view = controller.viewIfLoaded, view.window != nil {
            view.setNeedsLayout()
            view.setNeedsDisplay()
        }
        controller.children.forEach { refresh($0) }
        refresh(controller.presentedViewController)
    }
}
#endif
