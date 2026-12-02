import EnsembleCore
import SwiftUI
#if canImport(SharedWithYou)
import SharedWithYou
#endif

/// Feed section for Ensemble links shared in Messages, each card attributed to its sender.
struct SharedWithYouSection: View {
    let title: String
    let nowPlayingVM: NowPlayingViewModel
    @Binding var playlistActionRequest: PlaylistActionPresentationRequest?
    @Binding var libraryItemInfoRequest: LibraryItemInfoRequest?
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(DependencyContainer.self) private var dependencies

    private var entries: [SharedWithYouStore.Entry] { dependencies.sharedWithYouStore.entries }

    var body: some View {
        if !entries.isEmpty {
            section
        }
    }

    private var section: some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            EnsembleContentSectionHeader(title)
                .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: EnsembleScaffold.Discovery.gridSpacing) {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: EnsembleScaffold.MediaCard.contentSpacing) {
                            HubItemCard(
                                displayItem: entry.displayItem,
                                nowPlayingVM: nowPlayingVM,
                                navigationCoordinator: navigationCoordinator,
                                includesHidden: false,
                                playlistActionRequest: $playlistActionRequest,
                                libraryItemInfoRequest: $libraryItemInfoRequest
                            )
                            #if canImport(SharedWithYou)
                            if let highlight = entry.highlight {
                                SharedWithYouAttribution(highlight: highlight)
                                    .frame(width: EnsembleScaffold.MediaCard.hubArtworkDimension, alignment: .leading)
                            }
                            #endif
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

#if canImport(SharedWithYou) && canImport(UIKit)
/// The system "From …" sender pill for a Shared with You highlight.
private struct SharedWithYouAttribution: UIViewRepresentable {
    let highlight: SWHighlight

    func makeUIView(context: Context) -> SWAttributionView {
        let view = SWAttributionView()
        view.displayContext = .summary
        view.horizontalAlignment = .leading
        view.highlight = highlight
        return view
    }

    func updateUIView(_ view: SWAttributionView, context: Context) {
        if view.highlight != highlight { view.highlight = highlight }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: SWAttributionView, context: Context) -> CGSize? {
        let width = proposal.width ?? EnsembleScaffold.MediaCard.hubArtworkDimension
        view.preferredMaxLayoutWidth = width
        let height = view.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        return CGSize(width: width, height: height)
    }
}
#elseif canImport(SharedWithYou) && canImport(AppKit)
/// The system "From …" sender pill for a Shared with You highlight.
private struct SharedWithYouAttribution: NSViewRepresentable {
    let highlight: SWHighlight

    func makeNSView(context: Context) -> SWAttributionView {
        let view = SWAttributionView()
        view.displayContext = .summary
        view.horizontalAlignment = .leading
        view.highlight = highlight
        return view
    }

    func updateNSView(_ view: SWAttributionView, context: Context) {
        if view.highlight != highlight { view.highlight = highlight }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: SWAttributionView, context: Context) -> CGSize? {
        let width = proposal.width ?? EnsembleScaffold.MediaCard.hubArtworkDimension
        view.preferredMaxLayoutWidth = width
        return CGSize(width: width, height: view.fittingSize.height)
    }
}
#endif
