import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

public struct PlaylistCard: View {
    let playlist: Playlist
    let nowPlayingVM: NowPlayingViewModel
    let onTap: (() -> Void)?
    let allowsDragExport: Bool
    @Environment(DependencyContainer.self) private var deps
    @State private var detailsTarget: PlaylistDetailsTarget?
    @State private var deleting: SharedPlaylistActionTarget?
    @State private var leaving: SharedPlaylistActionTarget?
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var libraryItemInfoRequest: LibraryItemInfoRequest?

    public init(
        playlist: Playlist,
        nowPlayingVM: NowPlayingViewModel,
        onTap: (() -> Void)? = nil,
        allowsDragExport: Bool = true
    ) {
        self.playlist = playlist
        self.nowPlayingVM = nowPlayingVM
        self.onTap = onTap
        self.allowsDragExport = allowsDragExport
    }

    public var body: some View {
        let target = playlist.cloudPlaylistID.flatMap {
            SharedPlaylistActionTarget(id: $0, service: deps.cloudPlaylistService)
        }
        VStack(alignment: .leading, spacing: EnsembleScaffold.MediaCard.contentSpacing) {
            PlaylistArtwork(playlist: playlist, size: .thumbnail, isResponsive: true)

            VStack(alignment: .leading, spacing: EnsembleScaffold.MediaCard.textSpacing) {
                Text(playlist.title)
                    .font(EnsembleDesign.Typography.cardTitle)
                    .lineLimit(2)
                    .foregroundColor(EnsembleDesign.Color.primaryText)

                Text(target?.summary.joinedStatusText ?? PlaylistActionService.songCount(playlist.trackCount))
                    .font(EnsembleDesign.Typography.cardSubtitle)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .if(onTap != nil) { view in
            view.onTapGesture {
                onTap?()
            }
        }
        #if os(iOS) || os(macOS)
        .if(target != nil) { view in
            view.contextMenu {
                SharedPlaylistActionsMenu(
                    playlist: playlist, nowPlayingVM: nowPlayingVM,
                    editingDetails: $detailsTarget, deleting: $deleting, leaving: $leaving,
                    presentPlaylistPicker: { playlistActionRequest = $0 },
                    onGetInfo: { libraryItemInfoRequest = .playlist(playlist) }
                )
            }
            .sharedPlaylistEditing(deleting: $deleting, leaving: $leaving)
            .playlistDetailsEditing($detailsTarget)
            .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: nowPlayingVM)
            .libraryItemInfoPresentation(request: $libraryItemInfoRequest)
        }
        #endif
        #if !os(tvOS)
        .if(allowsDragExport && playlist.cloudPlaylistID == nil) { view in
            view.onDrag {
                MediaDragExportPolicy.itemProvider(for: MediaDragPayload.playlist(playlist))
            }
        }
        #endif
    }
}

// MARK: - Playlist Row

/// List row for a single or merged playlist entry.
/// Handles navigation to either a single playlist or merged playlist detail.
public struct PlaylistRow: View {
    let displayPlaylist: DisplayPlaylist
    let chipStyle: PlaylistRowChip.Style?
    let onTap: (() -> Void)?
    let isDisabled: Bool
    let statusText: String?
    let showsKindGlyph: Bool

    public init(
        displayPlaylist: DisplayPlaylist,
        chipStyle: PlaylistRowChip.Style? = nil,
        onTap: (() -> Void)? = nil,
        isDisabled: Bool = false,
        statusText: String? = nil,
        showsKindGlyph: Bool = true
    ) {
        self.displayPlaylist = displayPlaylist
        self.chipStyle = chipStyle
        self.onTap = onTap
        self.isDisabled = isDisabled
        self.statusText = statusText
        self.showsKindGlyph = showsKindGlyph
    }

    public var body: some View {
        if let onTap, !isDisabled {
            Button(action: onTap) {
                playlistRowContent
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(rowIdentifier)
            #if DEBUG
            .if(AutomationLaunchOptions.current.isEnabled && displayPlaylist.cloudPlaylistID == nil) { row in
                row.accessibilityValue(displayPlaylist.title)
            }
            #endif
        } else {
            playlistRowContent
                .accessibilityIdentifier(rowIdentifier)
        }
    }

    private var rowIdentifier: String {
        if displayPlaylist.cloudPlaylistID != nil { return "cloudPlaylist.row.\(displayPlaylist.primaryPlaylist.id)" }
        return "sourcePlaylist.row.\(displayPlaylist.id)"
    }

    private var playlistRowContent: some View {
        HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            PlaylistArtwork(
                displayPlaylist: displayPlaylist,
                size: .tiny,
                cornerRadius: ArtworkCornerRadius.square(for: .tiny)
            )
            .mediaNavigationTransitionSource(id: displayPlaylist.primaryPlaylist.sourceScopedID)

            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                Text(displayPlaylist.title)
                    .font(EnsembleDesign.Typography.rowPrimary)
                    .lineLimit(1)
                    .foregroundColor(EnsembleDesign.Color.primaryText)

                HStack(spacing: EnsembleDesign.Spacing.xs) {
                    if showsKindGlyph && displayPlaylist.isSmart {
                        Image(systemName: EnsembleDesign.Icon.smartPlaylist)
                            .font(EnsembleDesign.Typography.cardMetadata)
                            .accessibilityLabel("Smart Playlist")
                    }
                    if showsKindGlyph && displayPlaylist.primaryPlaylist.cloudPlaylistID != nil {
                        Image(systemName: EnsembleDesign.Icon.sharedPlaylist)
                            .font(EnsembleDesign.Typography.cardMetadata)
                            .accessibilityLabel("Shared Playlist")
                    }
                    Text(statusText ?? PlaylistActionService.songCount(displayPlaylist.trackCount))
                        .font(EnsembleDesign.Typography.rowSecondary)
                }
                .foregroundColor(EnsembleDesign.Color.secondaryText)
            }

            Spacer()

            // Chip: shows merge icon or server name for name collisions
            if let chipStyle {
                PlaylistRowChip(style: chipStyle)
            }

            if isDisabled {
                ProgressView()
                    .scaleEffect(0.8)
            }
        }
        .contentShape(Rectangle())
        .opacity(isDisabled ? 0.55 : 1.0)
        #if !os(tvOS)
        .if(displayPlaylist.primaryPlaylist.cloudPlaylistID == nil) { view in
            view.onDrag {
                MediaDragExportPolicy.itemProvider(for: MediaDragPayload.displayPlaylist(displayPlaylist))
            }
        }
        #endif
    }
}

// MARK: - Playlist Row Chip

/// A small capsule badge shown on playlist rows to indicate merge status
/// or server name when there are name collisions across servers.
public struct PlaylistRowChip: View {
    public enum Style {
        /// Shows the server name (when merge is off and names collide across servers)
        case serverName(String)
        /// Shows a merge icon (when this entry is a merged playlist)
        case merged
    }

    let style: Style

    public init(style: Style) {
        self.style = style
    }

    public var body: some View {
        Group {
            switch style {
            case .serverName(let name):
                Text(name)
                    .font(EnsembleDesign.Typography.cardMetadata)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
                    .padding(.horizontal, EnsembleScaffold.Chip.badgeHorizontalPadding)
                    .padding(.vertical, EnsembleScaffold.Chip.badgeVerticalPadding)
                    .background(
                        Capsule()
                            .fill(EnsembleDesign.Color.neutralBadge)
                    )
            case .merged:
                Image(systemName: EnsembleDesign.Icon.merge)
                    .accessibilityLabel("Merged")
                    .font(EnsembleDesign.Typography.cardMetadata)
                    .foregroundColor(EnsembleDesign.Color.accent)
                    .padding(.horizontal, EnsembleScaffold.Chip.iconBadgeHorizontalPadding)
                    .padding(.vertical, EnsembleScaffold.Chip.badgeVerticalPadding)
                    .background(
                        Capsule()
                            .fill(EnsembleDesign.Color.accentBadge)
                    )
            }
        }
        .lineLimit(1)
    }
}
