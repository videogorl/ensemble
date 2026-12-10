import EnsembleCore
import SwiftUI

extension EnvironmentValues {
    @Entry var nowPlayingDismissDrawer: (() -> Void)? = nil
}

extension View {
    @ViewBuilder
    func nowPlayingDrawerHeaderDismiss() -> some View {
        #if os(iOS)
        modifier(NowPlayingDrawerDismissGesture(requiresScrollTop: false))
        #else
        self
        #endif
    }

    @ViewBuilder
    func nowPlayingDrawerScrollDismiss(onScrollActivity: ((Bool) -> Void)? = nil) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            modifier(NowPlayingDrawerDismissGesture(requiresScrollTop: true, onScrollActivity: onScrollActivity))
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
    var drawerProgress: CGFloat { drawer == nil ? drawerPull?.progress ?? 0 : 1 }

    func toggleDrawer(_ target: NowPlayingDrawer, reduceMotion: Bool) {
        withAnimation(.nowPlayingDrawer(reduceMotion: reduceMotion)) {
            setDrawer(drawer == target ? nil : target)
        }
    }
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
private struct NowPlayingDrawerDismissGesture: ViewModifier {
    let requiresScrollTop: Bool
    var onScrollActivity: ((Bool) -> Void)? = nil
    @Environment(\.nowPlayingDismissDrawer) private var dismissDrawer
    @State private var scrollStartedAtTop = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if requiresScrollTop, #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase, context in
                    onScrollActivity?(phase == .interacting || phase == .decelerating)
                    if phase == .tracking {
                        let geometry = context.geometry
                        scrollStartedAtTop = geometry.contentOffset.y + geometry.contentInsets.top <= 1
                    }
                }
                .simultaneousGesture(drag, including: dismissDrawer == nil ? .subviews : .all)
        } else if dismissDrawer != nil {
            content.contentShape(Rectangle()).simultaneousGesture(drag)
        } else {
            content
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onEnded { value in
                guard !requiresScrollTop || scrollStartedAtTop,
                    value.translation.height >= 56,
                    value.translation.height > abs(value.translation.width)
                else { return }
                dismissDrawer?()
            }
    }
}
#endif
