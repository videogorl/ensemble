import EnsembleDesignTokens
import SwiftUI

struct NowPlayingChip: View {
    let title: String
    let symbol: String
    var isOn = false
    var isEnabled = true
    var disabledHint = ""
    let action: () -> Void
    @Environment(\.nowPlayingMetrics) private var m
    @Environment(\.self) private var environment
    #if !os(tvOS)
    @Environment(\.nowPlayingHasAccent) private var hasAccent
    #endif
    @ScaledMetric(relativeTo: .footnote) private var textBase: CGFloat = 13

    var body: some View {
        let accent = EnsembleDesign.Color.accent
        let activeLabel = accent.nowPlayingLabelColor(in: environment)
        #if !os(tvOS)
        let inactiveIcon = hasAccent ? accent : EnsembleDesign.Color.primaryText.opacity(0.85)
        #else
        let inactiveIcon = EnsembleDesign.Color.primaryText.opacity(0.85)
        #endif
        Button(action: action) {
            Label {
                Text(title)
                    .foregroundStyle(isOn ? activeLabel : EnsembleDesign.Color.primaryText.opacity(0.85))
            } icon: {
                Image(systemName: symbol)
                    .foregroundStyle(isOn ? activeLabel : inactiveIcon)
            }
            .font(.system(size: textBase * m.scale, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10 * m.scale)
            .frame(height: m.chipHeight)
            .background(
                isOn ? accent : EnsembleDesign.Color.primaryText.opacity(0.1),
                in: Capsule()
            )
            .frame(height: m.chipRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled || isOn ? 1 : EnsembleScaffold.NowPlaying.unavailableControlOpacity)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityHint(isEnabled ? "" : disabledHint)
    }
}

extension Color {
    func nowPlayingLabelColor(in environment: EnvironmentValues) -> Color {
        let fill = resolve(in: environment)
        let luminance = 0.2126 * fill.linearRed + 0.7152 * fill.linearGreen + 0.0722 * fill.linearBlue
        return luminance >= 0.179 ? .black : .white
    }
}

struct NowPlayingChipRow<Content: View>: View {
    @ViewBuilder let content: Content
    #if !os(tvOS)
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var clippedEdges: Edge.Set = []
    #endif

    var body: some View {
        #if !os(tvOS)
        if #available(iOS 18, macOS 15, *) {
            scrollView
                .onScrollGeometryChange(for: Edge.Set.self) { geometry in
                    var edges: Edge.Set = []
                    if geometry.visibleRect.minX > 1 {
                        edges.insert(layoutDirection == .leftToRight ? .leading : .trailing)
                    }
                    if geometry.visibleRect.maxX < geometry.contentSize.width - 1 {
                        edges.insert(layoutDirection == .leftToRight ? .trailing : .leading)
                    }
                    return edges
                } action: { _, edges in
                    clippedEdges = edges
                }
                .mask {
                    HStack(spacing: 0) {
                        if clippedEdges.contains(.leading) {
                            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 16)
                        }
                        Rectangle()
                        if clippedEdges.contains(.trailing) {
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 16)
                        }
                    }
                }
        } else {
            scrollView
        }
        #else
        scrollView
        #endif
    }

    private var scrollView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) { content }
        }
        .scrollBounceBehavior(.basedOnSize)
        #if os(iOS)
        .contentShape(Rectangle())
        .modifier(NowPlayingDismissDrag())
        #endif
    }
}

extension View {
    @ViewBuilder
    func nowPlayingDrawerChips(@ViewBuilder _ chips: () -> some View) -> some View {
        #if os(iOS) || os(macOS)
        if #available(iOS 26.0, macOS 26.0, *) {
            safeAreaBar(edge: .top, spacing: 0, content: chips)
        } else {
            safeAreaInset(edge: .top, spacing: 0, content: chips)
        }
        #else
        VStack(spacing: 0) {
            chips()
            self
        }
        #endif
    }
}
