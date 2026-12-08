import EnsembleDesignTokens
import EnsembleCore
import SwiftUI
#if canImport(SharedWithYou)
import SharedWithYou
#endif

/// Feed section for Ensemble links shared in Messages, each card attributed to its sender.
struct SharedWithYouSection: View {
    let title: String
    let entries: [SharedWithYouStore.Entry]
    let nowPlayingVM: NowPlayingViewModel
    @Binding var playlistActionRequest: PlaylistActionPresentationRequest?
    @Binding var libraryItemInfoRequest: LibraryItemInfoRequest?
    @Environment(NavigationCoordinator.self) private var navigationCoordinator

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
                            switch entry.content {
                            case let .library(displayItem):
                                HubItemCard(
                                    displayItem: displayItem,
                                    nowPlayingVM: nowPlayingVM,
                                    navigationCoordinator: navigationCoordinator,
                                    includesHidden: false,
                                    playlistActionRequest: $playlistActionRequest,
                                    libraryItemInfoRequest: $libraryItemInfoRequest
                                )
                            case let .sharedPlaylist(invitation):
                                SharedPlaylistInvitationCard(invitation: invitation)
                            }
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

private struct SharedPlaylistInvitationCard: View {
    let invitation: SharedPlaylistInvitation
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator

    var body: some View {
        if invitation.isAccepted {
            navigationCoordinator.routeLink(to: .cloudPlaylist(id: invitation.playlistID)) {
                content(subtitle: invitation.ownerName)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                guard let metadata = invitation.metadata else { return }
                Task { await deps.joinSharedPlaylist(metadata) }
            } label: {
                content(subtitle: "Invitation")
            }
            .buttonStyle(.plain)
            .accessibilityHint("Joins this Shared Playlist")
        }
    }

    private func content(subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.MediaCard.contentSpacing) {
            SharedPlaylistArtwork(id: invitation.playlistID, size: .thumbnail, isResponsive: true)
            VStack(alignment: .leading, spacing: EnsembleScaffold.MediaCard.textSpacing) {
                Text(invitation.title ?? "Shared Playlist")
                    .font(EnsembleDesign.Typography.cardTitle)
                    .lineLimit(2)
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                if let subtitle {
                    Text(subtitle)
                        .font(EnsembleDesign.Typography.cardSubtitle)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: EnsembleScaffold.MediaCard.hubArtworkDimension, alignment: .leading)
        .contentShape(Rectangle())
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
