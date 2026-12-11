import EnsembleCore
import SwiftUI

extension EnvironmentValues {
    @Entry var nowPlayingDismissDrawer: (() -> Void)? = nil
}

extension View {
    @ViewBuilder
    func nowPlayingDrawerScrollDismiss(onScrollActivity: ((Bool) -> Void)? = nil) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            modifier(NowPlayingDrawerScrollDismissGesture(onScrollActivity: onScrollActivity))
        } else {
            self
        }
        #elseif os(macOS)
        self.onScrollPhaseChange { _, phase in
            onScrollActivity?(phase == .interacting || phase == .decelerating)
        }
        #else
        self
        #endif
    }
}

#if !os(tvOS)
extension NowPlayingViewModel {
    var displayedDrawer: NowPlayingDrawer? { drawerPull?.drawer ?? drawer }
    var drawerProgress: CGFloat { drawer == nil ? drawerRevealProgress : 1 }
    var drawerRevealProgress: CGFloat {
        drawerPull.map { nowPlayingDrawerEase($0.progress) } ?? (drawer == nil ? 0 : 1)
    }

    func toggleDrawer(_ target: NowPlayingDrawer, reduceMotion: Bool) {
        withAnimation(.nowPlayingDrawer(reduceMotion: reduceMotion)) {
            setDrawer(drawer == target ? nil : target)
        }
    }
}

func nowPlayingDrawerEase(_ progress: Double) -> Double {
    progress * progress * (3 - 2 * progress)
}

extension Animation {
    static func nowPlayingDrawer(reduceMotion: Bool, velocity: Double = 0) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.18)
            : .interpolatingSpring(duration: 0.42, bounce: 0.12, initialVelocity: velocity)
    }
}
#endif

#if os(iOS)
@available(iOS 18.0, *)
private struct NowPlayingDrawerScrollDismissGesture: ViewModifier {
    var onScrollActivity: ((Bool) -> Void)? = nil
    @Environment(\.nowPlayingDismissDrawer) private var dismissDrawer
    @State private var scrollStartedAtTop = false

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase, context in
                onScrollActivity?(phase == .interacting || phase == .decelerating)
                if phase == .tracking {
                    let geometry = context.geometry
                    scrollStartedAtTop = geometry.contentOffset.y + geometry.contentInsets.top <= 1
                }
            }
            .simultaneousGesture(drag, including: dismissDrawer == nil ? .subviews : .all)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onEnded { value in
                guard scrollStartedAtTop,
                    value.translation.height >= 56,
                    value.translation.height > abs(value.translation.width)
                else { return }
                dismissDrawer?()
            }
    }
}
#endif
