#if !os(tvOS)
import EnsembleCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

public struct NowPlayingSheetView: View {
    let viewModel: NowPlayingViewModel
    private let dismissAction: (() -> Void)?
    #if os(iOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entrance: NowPlayingEntrance = .waiting
    #endif

    public init(
        viewModel: NowPlayingViewModel,
        dismissAction: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.dismissAction = dismissAction
    }

    public var body: some View {
        ZStack {
            NowPlayingBackdrop(
                viewModel: viewModel,
                consumer: .nowPlayingSheet,
                activeContentMaxWidth: nowPlayingSheetAuroraActiveContentMaxWidth,
                forceDarkPresentation: false
            )
            NowPlayingContent(viewModel: viewModel, dismissAction: dismissAction)
        }
        .modifier(NowPlayingVisualizerColorScheme(playbackProjection: viewModel.playbackProjection))
        #if os(iOS)
        .statusBarHidden(true)
        .environment(\.nowPlayingEntrance, entrance)
        .background {
            NowPlayingCoverAppearance {
                guard entrance == .waiting else { return }
                withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.5, dampingFraction: 0.62)) {
                    entrance = .landed
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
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
