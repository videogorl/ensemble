#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct NowPlayingContent: View {
    let viewModel: NowPlayingViewModel
    let dismissAction: (() -> Void)?
    var usesTopDragToDismiss = false
    @Environment(\.dismiss) private var dismiss
    @Environment(DependencyContainer.self) private var dependencies

    var body: some View {
        GeometryReader { geometry in
            let isWide = NowPlayingMetrics.isWide(paneWidth: geometry.size.width)
            #if os(iOS)
            let isInteractiveDismissDisabled = !isWide && viewModel.drawer != nil
            let dismissGestureMask: GestureMask =
                usesTopDragToDismiss && !isInteractiveDismissDisabled ? .all : .subviews
            #endif
            ZStack(alignment: .topTrailing) {
                if isWide {
                    NowPlayingWideLayout(viewModel: viewModel)
                } else {
                    VStack(spacing: 0) {
                        dismissPill
                            #if os(iOS)
                        .simultaneousGesture(dismissDrag, including: dismissGestureMask)
                            #endif
                        NowPlayingCompactLayout(viewModel: viewModel)
                    }
                }
                if showsCloseButton(isWide: isWide) {
                    closeButton
                        #if os(iOS)
                    .simultaneousGesture(dismissDrag, including: dismissGestureMask)
                        #endif
                }
            }
            #if os(iOS)
            .interactiveDismissDisabled(isInteractiveDismissDisabled)
            #endif
        }
        .onChange(of: viewModel.drawer) {
            dependencies.foregroundWorkScheduler.recordInteraction()
        }
    }

    #if os(iOS)
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12).onEnded { drag in
            guard drag.translation.height >= 44,
                drag.translation.height > abs(drag.translation.width)
            else { return }
            close()
        }
    }
    #endif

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
