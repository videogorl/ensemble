import EnsembleDesignTokens
import EnsembleCore
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

public struct ToastHostView: View {
    let toastCenter: ToastCenter
    let horizontalPadding: CGFloat
    let bottomPadding: CGFloat
    let maxBannerWidth: CGFloat?

    public init(
        toastCenter: ToastCenter,
        horizontalPadding: CGFloat = EnsembleScaffold.Toast.hostHorizontalPadding,
        bottomPadding: CGFloat = EnsembleScaffold.Toast.hostBottomPadding,
        maxBannerWidth: CGFloat? = nil
    ) {
        self.toastCenter = toastCenter
        self.horizontalPadding = horizontalPadding
        self.bottomPadding = bottomPadding
        self.maxBannerWidth = maxBannerWidth
    }

    public var body: some View {
        Group {
            if let toast = toastCenter.currentToast {
                ToastBannerView(
                    toast: toast,
                    toastCenter: toastCenter
                )
                    .frame(maxWidth: maxBannerWidth)
                    .padding(.horizontal, horizontalPadding)
                    .padding(.bottom, bottomPadding)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: toastCenter.currentToast?.id)
    }
}

public extension View {
    @ViewBuilder
    func installGlobalToastWindow(toastCenter: ToastCenter) -> some View {
        #if os(iOS)
        background {
            GlobalToastWindowHost(toastCenter: toastCenter)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        #elseif os(macOS)
        background {
            MacToastWindowInstaller(toastCenter: toastCenter)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        #else
        self
        #endif
    }
}

#if os(iOS)
/// Installs a dedicated top-level toast window so toasts appear above sheets and app chrome.
public struct GlobalToastWindowHost: UIViewControllerRepresentable {
    @Environment(DependencyContainer.self) private var dependencies
    private let toastCenter: ToastCenter

    public init(toastCenter: ToastCenter) {
        self.toastCenter = toastCenter
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(toastCenter: toastCenter, dependencies: dependencies)
    }

    public func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        let view = SceneProbeView()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        controller.view = view
        return controller
    }

    public func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        if let probeView = uiViewController.view as? SceneProbeView {
            let coordinator = context.coordinator
            probeView.onSceneChange = { [weak coordinator] window in
                coordinator?.attach(to: window?.windowScene)
            }
        }
        context.coordinator.attach(to: uiViewController.view.window?.windowScene)
    }

    public static func dismantleUIViewController(_ uiViewController: UIViewController, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class SceneProbeView: UIView {
        var onSceneChange: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onSceneChange?(window)
        }
    }

    public final class Coordinator {
        private let toastCenter: ToastCenter
        private let dependencies: DependencyContainer
        private var overlayWindow: PassthroughWindow?
        private weak var attachedScene: UIWindowScene?

        fileprivate init(toastCenter: ToastCenter, dependencies: DependencyContainer) {
            self.toastCenter = toastCenter
            self.dependencies = dependencies
        }

        fileprivate func attach(to scene: UIWindowScene?) {
            guard let scene else {
                detach()
                return
            }
            guard attachedScene !== scene || overlayWindow == nil else { return }

            detach()
            attachedScene = scene

            let window = PassthroughWindow(windowScene: scene)
            window.backgroundColor = .clear
            window.windowLevel = .alert + 1

            let host = UIHostingController(rootView: GlobalToastOverlayRootView(
                toastCenter: toastCenter,
                dependencies: dependencies
            ) { [weak window] frame in
                window?.toastFrame = frame
            })
            host.view.backgroundColor = .clear
            window.rootViewController = host
            window.isHidden = false

            overlayWindow = window
        }

        fileprivate func detach() {
            overlayWindow?.isHidden = true
            overlayWindow?.rootViewController = nil
            overlayWindow = nil
            attachedScene = nil
        }
    }
}

private final class PassthroughWindow: UIWindow {
    var toastFrame = CGRect.zero

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // SwiftUI can return its hosting root for a touch inside the banner.
        guard toastFrame.contains(point) else { return nil }
        // Consume empty padding too, rather than forwarding it to the window below.
        return super.hitTest(point, with: event) ?? self
    }
}

private struct ToastFramePreference: PreferenceKey {
    static let defaultValue = CGRect.zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isEmpty { value = next }
    }
}

/// Hosted in its own window, so it injects the container itself.
private struct GlobalToastOverlayRootView: View {
    let toastCenter: ToastCenter
    let dependencies: DependencyContainer
    let onToastFrameChange: (CGRect) -> Void

    var body: some View {
        // Pinned under the status bar, so it never depends on the scene's bottom chrome.
        ToastHostView(
            toastCenter: toastCenter,
            horizontalPadding: EnsembleScaffold.Toast.globalHorizontalPadding,
            bottomPadding: 0,
            maxBannerWidth: EnsembleScaffold.Toast.maxBannerWidth
        )
        .padding(.top, EnsembleScaffold.Toast.hostTopPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onPreferenceChange(ToastFramePreference.self, perform: onToastFrameChange)
        .environment(dependencies)
    }
}
#endif

#if os(macOS)
/// Reads the current toast in its own body, so a new toast re-lays out the overlay
/// without invalidating the scene content around it.
private struct MacToastWindowInstaller: View {
    let toastCenter: ToastCenter

    var body: some View {
        GlobalToastWindowHost(toastCenter: toastCenter, toastID: toastCenter.currentToast?.id)
    }
}

/// Installs a banner-sized overlay in the scene window, or its active sheet.
public struct GlobalToastWindowHost: NSViewRepresentable {
    @Environment(DependencyContainer.self) private var dependencies
    private let toastCenter: ToastCenter
    /// Changes with each toast, so SwiftUI calls `updateNSView` to size and show it.
    private let toastID: UUID?

    public init(toastCenter: ToastCenter, toastID: UUID?) {
        self.toastCenter = toastCenter
        self.toastID = toastID
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(toastCenter: toastCenter, dependencies: dependencies)
    }

    public func makeNSView(context: Context) -> NSView {
        SceneProbeView()
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(to: nsView.window)
        (nsView as? SceneProbeView)?.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
    }

    public static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    private final class SceneProbeView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
        }
    }

    @MainActor
    public final class Coordinator {
        private let toastCenter: ToastCenter
        private let dependencies: DependencyContainer
        private weak var contentWindow: NSWindow?
        private weak var targetWindow: NSWindow?
        // A controller, because only it can measure the banner against a width limit.
        private var hosting: NSHostingController<MacToastOverlayRootView>?
        private var observerTokens: [NSObjectProtocol] = []

        fileprivate init(toastCenter: ToastCenter, dependencies: DependencyContainer) {
            self.toastCenter = toastCenter
            self.dependencies = dependencies
        }

        fileprivate func attach(to window: NSWindow?) {
            guard contentWindow !== window else {
                refreshOverlay()
                return
            }

            removeObservers()
            detachOverlay()
            contentWindow = window

            guard let window else { return }
            let center = NotificationCenter.default
            observerTokens = [
                center.addObserver(forName: NSWindow.willBeginSheetNotification, object: window, queue: .main) { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in self?.refreshOverlay() }
                },
                center.addObserver(forName: NSWindow.didEndSheetNotification, object: window, queue: .main) { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in self?.refreshOverlay() }
                },
                center.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) { [weak self] notification in
                    guard let self,
                          let resizedWindow = notification.object as? NSWindow,
                          resizedWindow === self.contentWindow || resizedWindow === self.targetWindow else { return }
                    self.refreshOverlay()
                }
            ]
            let activityNotifications: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.didBecomeMainNotification,
                NSWindow.didResignMainNotification,
                NSApplication.didBecomeActiveNotification,
                NSApplication.didResignActiveNotification
            ]
            observerTokens += activityNotifications.map { name in
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in self?.layoutOverlay() }
                }
            }
            refreshOverlay()
        }

        fileprivate func detach() {
            removeObservers()
            detachOverlay()
            contentWindow = nil
        }

        private func refreshOverlay() {
            guard let contentWindow else {
                detachOverlay()
                return
            }
            let target = activeWindow(from: contentWindow)
            guard let contentView = target.contentView else {
                detachOverlay()
                return
            }

            if targetWindow !== target {
                hosting?.view.removeFromSuperview()
                targetWindow = target
            }

            let hosting = hosting ?? NSHostingController(rootView: toastRootView())
            hosting.sizingOptions = []
            hosting.view.wantsLayer = true
            hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
            let overlaySuperview = contentView.superview ?? contentView
            if hosting.view.superview !== overlaySuperview {
                hosting.view.removeFromSuperview()
                overlaySuperview.addSubview(hosting.view, positioned: .above, relativeTo: nil)
            }
            self.hosting = hosting

            layoutOverlay()
        }

        private func toastRootView() -> MacToastOverlayRootView {
            MacToastOverlayRootView(toast: toastCenter.currentToast, toastCenter: toastCenter, dependencies: dependencies)
        }

        private func toastWidth(in contentView: NSView) -> CGFloat {
            min(
                EnsembleScaffold.Toast.maxBannerWidth,
                max(0, contentView.bounds.width - 2 * EnsembleScaffold.Toast.globalHorizontalPadding)
            )
        }

        private func layoutOverlay() {
            guard let target = targetWindow,
                  let contentView = target.contentView,
                  let hosting else {
                hosting?.view.isHidden = true
                return
            }

            let width = toastWidth(in: contentView)
            guard width > 0, toastCenter.currentToast != nil else {
                hosting.view.isHidden = true
                return
            }

            // Hand the toast over directly: the hosted view has not observed the change yet.
            hosting.rootView = toastRootView()
            let size = hosting.sizeThatFits(in: NSSize(width: width, height: contentView.bounds.height))
            guard size.width > 0, size.height > 0 else {
                hosting.view.isHidden = true
                return
            }

            // Below the toolbar, which a full-size content view reports as its top safe area.
            let topOffset = min(
                contentView.safeAreaInsets.top + EnsembleScaffold.Toast.hostTopPadding,
                max(0, contentView.bounds.height - size.height)
            )
            let originY = contentView.isFlipped
                ? contentView.bounds.minY + topOffset
                : contentView.bounds.maxY - topOffset - size.height
            let bannerRect = NSRect(
                x: contentView.bounds.midX - size.width / 2,
                y: originY,
                width: size.width,
                height: size.height
            )
            let overlaySuperview = contentView.superview ?? contentView
            hosting.view.frame = contentView.convert(bannerRect, to: overlaySuperview)
            hosting.view.isHidden = !(target.isVisible && isActiveWindow(target))
        }

        private func activeWindow(from window: NSWindow) -> NSWindow {
            var activeWindow = window
            while let sheet = activeWindow.attachedSheet {
                activeWindow = sheet
            }
            return activeWindow
        }

        private func isActiveWindow(_ window: NSWindow) -> Bool {
            guard NSApp.isActive else { return false }
            return window === NSApp.keyWindow ||
                (window === NSApp.mainWindow && window.attachedSheet == nil)
        }

        private func detachOverlay() {
            hosting?.view.removeFromSuperview()
            hosting = nil
            targetWindow = nil
        }

        private func removeObservers() {
            observerTokens.forEach { NotificationCenter.default.removeObserver($0) }
            observerTokens.removeAll()
        }
    }
}

/// Hosted outside the SwiftUI tree, so it injects the container itself.
private struct MacToastOverlayRootView: View {
    let toast: ToastPayload?
    let toastCenter: ToastCenter
    let dependencies: DependencyContainer

    var body: some View {
        if let toast {
            ToastBannerView(toast: toast, toastCenter: toastCenter)
                .environment(dependencies)
        }
    }
}
#endif

public struct ToastBannerView: View {
    let toast: ToastPayload
    let toastCenter: ToastCenter
    @Environment(DependencyContainer.self) private var dependencies
    private var settingsManager: SettingsManager { dependencies.settingsManager }

    public var body: some View {
        HStack(alignment: .center, spacing: EnsembleScaffold.Toast.iconTextSpacing) {
            if toast.showsActivityIndicator {
                ProgressView()
                    .controlSize(.small)
                    .tint(iconColor)
            } else {
                Image(systemName: toast.iconSystemName)
                    .font(EnsembleDesign.Typography.toastTitle)
                    .foregroundColor(iconColor)
            }

            VStack(alignment: .leading, spacing: EnsembleScaffold.Toast.textSpacing) {
                Text(toast.title)
                    .font(EnsembleDesign.Typography.toastTitle)
                    .lineLimit(2)
                    .foregroundColor(EnsembleDesign.Color.primaryText)

                if let message = toast.message, !message.isEmpty {
                    Text(message)
                        .font(EnsembleDesign.Typography.toastMessage)
                        .lineLimit(2)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                }
            }

            #if os(tvOS)
            Spacer(minLength: EnsembleScaffold.Toast.actionLeadingSpacing)
            #endif

            if let action = toast.action {
                Button(action.title) {
                    toastCenter.triggerAction(for: toast.id)
                }
                .font(EnsembleDesign.Typography.toastAction)
                .foregroundColor(accentColor)
                .accessibilityIdentifier("toast.action")
                #if !os(tvOS)
                .padding(.leading, EnsembleScaffold.Toast.actionLeadingSpacing)
                #endif
            }
        }
        .padding(.horizontal, EnsembleScaffold.Toast.horizontalPadding)
        .padding(.vertical, EnsembleScaffold.Toast.verticalPadding)
        .ensembleCapsuleMaterial(.popover, strokeColor: borderColor)
        #if os(iOS)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: ToastFramePreference.self,
                    value: geometry.frame(in: .global)
                )
            }
        }
        #endif
        .contentShape(Capsule())
        #if !os(tvOS)
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    guard Self.shouldDismiss(for: value.translation) else { return }
                    toastCenter.dismiss(id: toast.id)
                }
        )
        #endif
        .onTapGesture {
            toastCenter.dismiss(id: toast.id)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("toast.banner")
        .accessibilityAction(.escape) {
            toastCenter.dismiss(id: toast.id)
        }
    }

    /// Toasts sit at the top of the scene, so they leave upward.
    static func shouldDismiss(for translation: CGSize) -> Bool {
        translation.height <= -30 && abs(translation.height) > abs(translation.width)
    }

    private var iconColor: Color {
        accentColor
    }

    private var borderColor: Color {
        accentColor.opacity(EnsembleScaffold.Toast.borderOpacity)
    }

    private var accentColor: Color {
        #if os(macOS)
        return EnsembleDesign.Color.accent
        #else
        settingsManager.accentColor.color
        #endif
    }
}
