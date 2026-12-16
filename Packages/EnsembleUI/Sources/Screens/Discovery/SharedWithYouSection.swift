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
                .animation(.easeInOut(duration: 0.3), value: entries.map(\.id))
        }
    }

    private var section: some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            EnsembleContentSectionHeader(title)
                .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: EnsembleScaffold.Discovery.gridSpacing) {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: EnsembleScaffold.MediaCard.contentSpacing) {
                            switch entry.content {
                            case let .library(displayItem):
                                HubItemLink(
                                    displayItem: displayItem,
                                    nowPlayingVM: nowPlayingVM,
                                    navigationCoordinator: navigationCoordinator,
                                    includesHidden: false,
                                    playlistActionRequest: $playlistActionRequest,
                                    libraryItemInfoRequest: $libraryItemInfoRequest
                                )
                            case let .sharedPlaylist(invitation):
                                SharedPlaylistInvitationLink(invitation: invitation)
                            }
                            #if canImport(SharedWithYou)
                            if let highlight = entry.highlight {
                                SharedWithYouAttribution(highlight: highlight)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            #endif
                        }
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal)
            }
        }
    }
}

private struct SharedPlaylistInvitationLink: View {
    let invitation: SharedPlaylistInvitation
    @State private var isJoining = false
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator

    var body: some View {
        if invitation.isAccepted {
            navigationCoordinator.routeLink(to: .cloudPlaylist(id: invitation.playlistID)) {
                content(subtitle: songCount)
            }
            .buttonStyle(.plain)
        } else if let metadata = invitation.metadata {
            Button {
                isJoining = true
                Task {
                    await deps.joinSharedPlaylist(metadata)
                    isJoining = false
                }
            } label: {
                content(subtitle: isJoining ? "Joining…" : "Join")
            }
            .buttonStyle(.plain)
            .disabled(isJoining)
            .accessibilityHint("Joins this Shared Playlist")
        } else {
            content(subtitle: "Open in Messages to join")
        }
    }

    private var songCount: String? {
        deps.cloudPlaylistService.playlists.first { $0.id == invitation.playlistID }
            .map { PlaylistActionService.songCount($0.itemCount) }
    }

    private func content(subtitle: String?) -> some View {
        MediaCard(title: invitation.title ?? "Shared Playlist", subtitle: subtitle ?? "") { size in
            SharedPlaylistArtwork(id: invitation.playlistID, size: size, isResponsive: true)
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
        let width = proposal.width ?? EnsembleScaffold.MediaCard.shelfCardWidth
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
        let width = proposal.width ?? EnsembleScaffold.MediaCard.shelfCardWidth
        view.preferredMaxLayoutWidth = width
        return CGSize(width: width, height: view.fittingSize.height)
    }
}
#endif
