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
                            #if os(iOS)
                        .modifier(NowPlayingDismissDrag(enabled: viewModel.drawer == nil, dismiss: close))
                            #endif
                        NowPlayingCompactLayout(viewModel: viewModel, dismissNowPlaying: close)
                    }
                }
                if showsCloseButton(isWide: isWide) {
                    closeButton
                        #if os(iOS)
                    .modifier(NowPlayingDismissDrag(enabled: true, dismiss: close))
                        #endif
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
        Button(action: close) {
            Capsule()
                .fill(EnsembleDesign.Color.primaryText.opacity(EnsembleScaffold.NowPlaying.dismissPillOpacity))
                .frame(
                    width: EnsembleScaffold.NowPlaying.dismissPillWidth,
                    height: EnsembleScaffold.NowPlaying.dismissPillHeight
                )
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close Now Playing")
        .nowPlayingPresentationControls()
        #endif
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: EnsembleDesign.Icon.closeCircle)
                .font(.system(size: EnsembleDesign.Spacing.xl))
                .foregroundColor(EnsembleDesign.Color.secondaryText)
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close Now Playing")
        .nowPlayingPresentationControls()
        .keyboardShortcut(.cancelAction)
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
#endif
