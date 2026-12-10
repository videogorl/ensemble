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
    func nowPlayingDrawerScrollDismiss() -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            modifier(NowPlayingDrawerDismissGesture(requiresScrollTop: true))
        } else {
            self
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
    @Environment(\.nowPlayingDismissDrawer) private var dismissDrawer
    @State private var scrollStartedAtTop = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if dismissDrawer == nil {
            content
        } else if requiresScrollTop, #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase, context in
                    if phase == .tracking {
                        let geometry = context.geometry
                        scrollStartedAtTop = geometry.contentOffset.y + geometry.contentInsets.top <= 1
                    }
                }
                .simultaneousGesture(drag)
        } else {
            content.contentShape(Rectangle()).simultaneousGesture(drag)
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
