#if !os(tvOS)
import SwiftUI

struct NowPlayingPressStyle: ButtonStyle {
    var onPressChanged: ((Bool) -> Void)? = nil

    func makeBody(configuration: Configuration) -> some View {
        PressBody(configuration: configuration, onPressChanged: onPressChanged)
    }

    private struct PressBody: View {
        let configuration: Configuration
        let onPressChanged: ((Bool) -> Void)?
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .animation(
                    reduceMotion
                        ? .easeInOut(duration: 0.15)
                        : .spring(response: 0.25, dampingFraction: 0.55)
                ) {
                    $0.scaleEffect(!reduceMotion && configuration.isPressed ? 0.86 : 1)
                        .opacity(reduceMotion && configuration.isPressed ? 0.6 : 1)
                }
                .onChange(of: configuration.isPressed) { _, pressed in onPressChanged?(pressed) }
                #if os(iOS)
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, isPressed in
                isPressed
            }
                #endif
        }
    }
}
#endif
