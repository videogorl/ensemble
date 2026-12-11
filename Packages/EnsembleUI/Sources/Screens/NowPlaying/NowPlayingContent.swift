#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct NowPlayingContent: View {
    let viewModel: NowPlayingViewModel
    let dismissAction: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(DependencyContainer.self) private var dependencies

    var body: some View {
        GeometryReader { geometry in
            let isWide = NowPlayingMetrics.isWide(paneWidth: geometry.size.width)
            ZStack(alignment: .topTrailing) {
                if isWide {
                    NowPlayingWideLayout(viewModel: viewModel)
                } else {
                    VStack(spacing: 0) {
                        dismissPill
                        NowPlayingCompactLayout(viewModel: viewModel)
                    }
                }
                if showsCloseButton(isWide: isWide) {
                    closeButton
                }
            }

        }
        .onChange(of: viewModel.drawer) {
            dependencies.foregroundWorkScheduler.recordInteraction()
        }
    }

    private func showsCloseButton(isWide: Bool) -> Bool {
        #if os(iOS)
        return isWide
        #else
        return true
        #endif
    }

    @ViewBuilder
    private var dismissPill: some View {
        #if os(iOS)
        NowPlayingDismissPill(close: close)
            .nowPlayingAccentScope()
            .nowPlayingPresentationControls()
        #endif
    }

    private var closeButton: some View {
        let button = Button(action: close) {
            NowPlayingCloseIcon()
                .nowPlayingAccentScope()
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)

        return Group {
            #if os(iOS)
            button
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .overlay {
                    Color.clear
                        .contentShape(Rectangle())
                        .modifier(NowPlayingDismissDrag(tap: close))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Close Now Playing")
                .accessibilityAction { close() }
            #else
            button.accessibilityLabel("Close Now Playing")
            #endif
        }
        .nowPlayingPresentationControls()
        .padding(8)
    }

    private func close() {
        if let dismissAction {
            dismissAction()
        } else {
            dismiss()
        }
    }
}

#if os(iOS)
private struct NowPlayingDismissPill: View {
    let close: () -> Void
    @Environment(\.nowPlayingHasAccent) private var hasAccent

    var body: some View {
        Capsule()
            .fill(
                hasAccent
                    ? EnsembleDesign.Color.accent.opacity(0.40)
                    : EnsembleDesign.Color.primaryText.opacity(EnsembleScaffold.NowPlaying.dismissPillOpacity)
            )
            .frame(
                width: EnsembleScaffold.NowPlaying.dismissPillWidth,
                height: EnsembleScaffold.NowPlaying.dismissPillHeight
            )
            .frame(maxWidth: .infinity, minHeight: NowPlayingMetrics.grabberHitHeight)
            .contentShape(Rectangle())
            .modifier(NowPlayingDismissDrag(tap: close))
            .accessibilityLabel("Close Now Playing")
    }
}
#endif

private struct NowPlayingCloseIcon: View {
    @Environment(\.nowPlayingHasAccent) private var hasAccent

    var body: some View {
        Image(systemName: EnsembleDesign.Icon.closeCircle)
            .font(.system(size: EnsembleDesign.Spacing.xl))
            .foregroundStyle(
                hasAccent ? EnsembleDesign.Color.accent.opacity(0.82) : EnsembleDesign.Color.secondaryText
            )
            .frame(minWidth: 44, minHeight: 44)
    }
}
#endif
