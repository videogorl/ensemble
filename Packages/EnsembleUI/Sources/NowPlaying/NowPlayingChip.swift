import EnsembleDesignTokens
import SwiftUI

struct NowPlayingChip: View {
    let title: String
    let symbol: String
    var isOn = false
    var isEnabled = true
    let action: () -> Void
    @Environment(\.nowPlayingMetrics) private var m
    @ScaledMetric(relativeTo: .footnote) private var textBase: CGFloat = 13

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: textBase * m.scale, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isOn ? EnsembleDesign.Color.accent : EnsembleDesign.Color.primaryText.opacity(0.85))
                .padding(.horizontal, 10 * m.scale)
                .frame(height: m.chipHeight)
                .background(
                    isOn ? EnsembleDesign.Color.accent.opacity(0.22) : EnsembleDesign.Color.primaryText.opacity(0.1),
                    in: Capsule()
                )
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : EnsembleScaffold.NowPlaying.unavailableControlOpacity)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct NowPlayingChipRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) { content }
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
