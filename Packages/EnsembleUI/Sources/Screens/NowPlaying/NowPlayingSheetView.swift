#if !os(tvOS)
import EnsembleCore
import SwiftUI
#if os(iOS)
import EnsembleSupport
import UIKit
#endif

public struct NowPlayingSheetView: View {
    let viewModel: NowPlayingViewModel
    private let dismissAction: (() -> Void)?
    private let usesTopDragToDismiss: Bool
    #if os(iOS)
    @Environment(DependencyContainer.self) private var dependencies
    @State private var entrance: NowPlayingEntrance = .waiting
    @State private var entranceFallback: Debouncer?
    #endif

    public init(
        viewModel: NowPlayingViewModel,
        dismissAction: (() -> Void)? = nil
    ) {
        self.init(viewModel: viewModel, dismissAction: dismissAction, usesTopDragToDismiss: true)
    }

    init(
        viewModel: NowPlayingViewModel,
        dismissAction: (() -> Void)?,
        usesTopDragToDismiss: Bool
    ) {
        self.viewModel = viewModel
        self.dismissAction = dismissAction
        self.usesTopDragToDismiss = usesTopDragToDismiss
    }

    public var body: some View {
        ZStack {
            NowPlayingBackdrop(
                viewModel: viewModel,
                consumer: .nowPlayingSheet,
                activeContentMaxWidth: nowPlayingSheetAuroraActiveContentMaxWidth,
                forceDarkPresentation: false
            )
            NowPlayingContent(
                viewModel: viewModel,
                dismissAction: dismissAction,
                usesTopDragToDismiss: usesTopDragToDismiss
            )
        }
        .modifier(NowPlayingVisualizerColorScheme(playbackProjection: viewModel.playbackProjection))
        #if os(iOS)
        .statusBarHidden(true)
        .environment(\.nowPlayingEntrance, entrance)
        .background {
            NowPlayingCoverAppearance {
                entranceFallback?.cancel()
                entrance = .landed
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onAppear {
            guard entrance == .waiting else { return }
            let fallback = entranceFallback ?? Debouncer(delay: .seconds(1), clock: dependencies.clock)
            entranceFallback = fallback
            fallback.schedule { entrance = .landed }
        }
        .onDisappear { entranceFallback?.cancel() }
        #endif
    }

    private var nowPlayingSheetAuroraActiveContentMaxWidth: CGFloat? {
        #if os(iOS)
        return nil
        #else
        return EnsembleScaffold.NowPlaying.auroraActiveContentMaxWidth
        #endif
    }
}

enum NowPlayingEntrance: Equatable {
    case waiting
    case landed
}

extension EnvironmentValues {
    @Entry var nowPlayingEntrance: NowPlayingEntrance = .landed
}

extension View {
    func nowPlayingControlsEntrance() -> some View {
        modifier(NowPlayingControlsEntrance())
    }
}

private struct NowPlayingControlsEntrance: ViewModifier {
    @Environment(\.nowPlayingEntrance) private var entrance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(entrance == .waiting ? 0 : 1)
            .offset(y: !reduceMotion && entrance == .waiting ? 12 : 0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.5, dampingFraction: 0.62).delay(0.06),
                value: entrance
            )
    }
}

#if os(iOS)
private struct NowPlayingCoverAppearance: UIViewControllerRepresentable {
    let didAppear: () -> Void

    func makeUIViewController(context: Context) -> AppearanceController {
        AppearanceController()
    }

    func updateUIViewController(_ controller: AppearanceController, context: Context) {
        controller.didAppear = didAppear
    }

    final class AppearanceController: UIViewController {
        var didAppear: (() -> Void)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            didAppear?()
        }
    }
}
#endif
#endif
