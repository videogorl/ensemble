import EnsembleCloud
import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// File and library metadata panel for tracks, albums, and playlists.
public struct LibraryItemInfoView: View {
    private static let headerArtworkSide: CGFloat = 124

    @State private var viewModel: LibraryItemInfoViewModel
    private var settingsManager: SettingsManager { deps.settingsManager }
    @State private var isLyricsExpanded = false
    @State private var lyrics: LyricsState = .loading
    @Environment(DependencyContainer.self) private var deps
    @Environment(\.dismiss) private var dismiss

    public init(request: LibraryItemInfoRequest, dependencies: DependencyContainer) {
        _viewModel = State(initialValue: LibraryItemInfoViewModel(
            request: request,
            libraryRepository: dependencies.libraryRepository,
            playlistRepository: dependencies.playlistRepository,
            syncCoordinator: dependencies.syncCoordinator,
            accountManager: dependencies.accountManager
        ))
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xl) {
                header
                itemSection
                lyricsSection
                fileSection
                sourceSection
            }
            .padding(.horizontal, TrackListLayoutMetrics.detailHorizontalPadding)
            .padding(.vertical, EnsembleDesign.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(EnsembleDesign.Color.windowSurface)
        .navigationTitle("Get Info")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Done") {
                    dismiss()
                }
            }
        }
        #endif
        .task(id: viewModel.request.id) {
            await viewModel.load()
        }
    }

    @ViewBuilder
    private var lyricsSection: some View {
        // tvOS has no DisclosureGroup or text selection; Get Info omits lyrics there.
        #if !os(tvOS)
        if case .track(let track) = viewModel.request {
            DisclosureGroup("Lyrics", isExpanded: $isLyricsExpanded) {
                if isLyricsExpanded {
                    Group {
                        switch lyrics {
                        case .loading:
                            ProgressView("Loading lyrics…")
                        case .notAvailable:
                            Text("Lyrics aren’t available for this track.")
                                .foregroundColor(.secondary)
                        case .available(let parsed):
                            Text(parsed.lines.map(\.text).joined(separator: "\n"))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.top, EnsembleDesign.Spacing.sm)
                    .task {
                        let result = await deps.lyricsService.lyrics(for: track)
                        guard !Task.isCancelled else { return }
                        lyrics = result
                    }
                }
            }
            .accessibilityIdentifier("info.lyrics")
        }
        #endif
    }

    private var sharedPlaylist: CloudPlaylistSummary? {
        guard case .playlist(let playlist, _) = viewModel.request, let id = playlist.cloudPlaylistID else { return nil }
        return deps.cloudPlaylistService.playlists.first { $0.id == id }
    }

    private var sharedPlaylistRow: Playlist? {
        guard case .playlist(let playlist, _) = viewModel.request, playlist.cloudPlaylistID != nil else { return nil }
        return deps.cloudPlaylistService.playlistRows.first { $0.id == playlist.id }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: EnsembleDesign.Spacing.md) {
            Group {
                if let sharedPlaylist {
                    SharedPlaylistArtwork(id: sharedPlaylist.id, size: .card, isResponsive: true)
                } else {
                    ArtworkView(
                        path: viewModel.resolvedArtworkPath,
                        sourceKey: viewModel.request.sourceCompositeKey,
                        ratingKey: viewModel.resolvedArtworkRatingKey,
                        fallbackPath: viewModel.request.artworkFallbackPath,
                        fallbackRatingKey: viewModel.request.artworkFallbackRatingKey,
                        identity: artworkIdentity,
                        fallbackIdentity: fallbackArtworkIdentity,
                        size: .card,
                        isResponsive: true
                    )
                }
            }
            .frame(width: Self.headerArtworkSide, height: Self.headerArtworkSide)

            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                Text(viewModel.request.title)
                    .font(EnsembleDesign.Typography.sectionTitle)
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                    .lineLimit(2)

                Text(itemKindTitle)
                    .font(EnsembleDesign.Typography.rowSecondary)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
        }
    }

    private var artworkIdentity: ArtworkRequest.Identity? {
        switch viewModel.request {
        case .album(let album):
            return ArtworkRequest.Identity(
                ratingKey: viewModel.resolvedArtworkRatingKey,
                kind: .album,
                sourcePath: viewModel.resolvedArtworkPath,
                dateModified: album.dateModified
            )
        case .playlist(let playlist, _):
            return ArtworkRequest.Identity(
                ratingKey: viewModel.resolvedArtworkRatingKey,
                kind: .playlist,
                sourcePath: viewModel.resolvedArtworkPath,
                dateModified: playlist.dateModified
            )
        case .track:
            return nil
        }
    }

    private var fallbackArtworkIdentity: ArtworkRequest.Identity? {
        guard case .track(let track) = viewModel.request else { return nil }
        return ArtworkRequest.Identity(
            ratingKey: track.fallbackRatingKey,
            kind: .album,
            sourcePath: track.fallbackThumbPath
        )
    }

    private var itemSection: some View {
        infoSection(title: "Item") {
            switch viewModel.request {
            case .track(let track):
                infoRow(label: "Title", value: track.title)
                optionalRow(label: "Artist", value: track.artistName ?? track.albumArtistName)
                optionalRow(label: "Album", value: track.albumName)
                infoRow(label: "Track", value: formatTrackDiscInfo(track))
                if track.duration > 0 {
                    infoRow(label: "Duration", value: track.formattedDuration)
                }
                infoRow(label: "Plays", value: String(track.playCount))
                optionalRow(label: "Added", value: formatDate(track.dateAdded))

            case .album(let album):
                infoRow(label: "Title", value: album.title)
                optionalRow(label: "Artist", value: album.artistName ?? album.albumArtist)
                if let year = album.year, year > 0 {
                    infoRow(label: "Year", value: String(year))
                }
                infoRow(label: "Tracks", value: String(albumTrackCount(for: album)))
                optionalRow(label: "Duration", value: formatDuration(viewModel.aggregateDuration))
                optionalRow(label: "Added", value: formatDate(album.dateAdded))

            case .playlist(let requested, _):
                let playlist = sharedPlaylistRow ?? requested
                infoRow(label: "Title", value: playlist.title)
                infoRow(label: "Type", value: itemKindTitle)
                optionalRow(label: "Description", value: playlist.summary)
                infoRow(label: "Tracks", value: String(playlistTrackCount(for: playlist)))
                optionalRow(label: "Duration", value: formatDuration(viewModel.aggregateDuration ?? playlist.duration))
                optionalRow(label: "Added", value: formatDate(playlist.dateAdded))
                optionalRow(
                    label: "Last Played",
                    value: formatDate(
                        requested.cloudPlaylistID == nil ? requested.lastPlayed : sharedPlaylistRow?.lastPlayed))
            }
        }
    }

    @ViewBuilder
    private var fileSection: some View {
        switch viewModel.request {
        case .track:
            if let info = viewModel.originalFileInfo {
                infoSection(title: "File") {
                    if let codec = info.codec {
                        infoRow(label: "Format", value: MediaFormatters.codecName(codec))
                    }
                    if let bitrate = info.bitrate {
                        infoRow(label: "Bitrate", value: "\(bitrate) kbps")
                    }
                    if let sampleRate = info.sampleRate {
                        infoRow(label: "Sample Rate", value: MediaFormatters.sampleRate(sampleRate))
                    }
                    if let bitDepth = info.bitDepth {
                        infoRow(label: "Bit Depth", value: "\(bitDepth)-bit")
                    }
                    if let channels = info.channels {
                        infoRow(label: "Channels", value: String(channels))
                    }
                    if let fileSize = info.fileSize {
                        infoRow(label: "Size", value: MediaFormatters.fileBytes(Int64(fileSize)))
                    }
                    if !settingsManager.demoModeEnabled {
                        optionalRow(label: "Path", value: info.filePath)
                    }
                }
            }

        case .album:
            if !settingsManager.demoModeEnabled,
               let folderPath = viewModel.originalFolderPath {
                infoSection(title: "File") {
                    infoRow(label: "Path", value: folderPath)
                }
            }

        case .playlist:
            EmptyView()
        }
    }

    @ViewBuilder
    private var sourceSection: some View {
        if let sharedPlaylist {
            infoSection(title: "Sharing") {
                infoRow(
                    label: "Owner", value: sharedPlaylist.id.isOwned ? "You" : sharedPlaylist.ownerName ?? "Unknown")
                infoRow(label: "Access", value: Self.accessTitle(sharedPlaylist.access))
                optionalRow(label: "Shared", value: sharedPlaylist.id.isOwned ? sharedPlaylist.ownerSharingText : nil)
            }
        } else {
            infoSection(title: "Source") {
                optionalRow(
                    label: "Server",
                    value: displayServerName(viewModel.sourceContext.serverName)
                )
                optionalRow(label: "Library", value: viewModel.sourceContext.libraryName)
            }
        }
    }

    private static func accessTitle(_ access: CloudPlaylistAccess) -> String {
        switch access {
        case .owner: "Owner"
        case .edit: "Can make changes"
        case .view: "View only"
        }
    }

    private var itemKindTitle: String {
        switch viewModel.request {
        case .track:
            return "Track"
        case .album:
            return "Album"
        case .playlist(let playlist, _):
            if playlist.cloudPlaylistID != nil { return "Shared Playlist" }
            return playlist.isSmart ? "Smart Playlist" : "Playlist"
        }
    }

    private func albumTrackCount(for album: Album) -> Int {
        LibraryItemInfoViewModel.resolvedTrackCount(
            metadataTrackCount: album.trackCount,
            fetchedTrackCount: viewModel.aggregateTrackCount
        )
    }

    private func playlistTrackCount(for playlist: Playlist) -> Int {
        LibraryItemInfoViewModel.resolvedTrackCount(
            metadataTrackCount: playlist.trackCount,
            fetchedTrackCount: viewModel.aggregateTrackCount
        )
    }

    private func infoSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            Text(title)
                .font(EnsembleDesign.Typography.actionLabel)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
                .padding(.bottom, EnsembleDesign.Spacing.xs)
            content()
        }
    }

    private func optionalRow(label: String, value: String?) -> some View {
        Group {
            if let value, !value.isEmpty {
                infoRow(label: label, value: value)
            }
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            Text(label)
                .font(EnsembleDesign.Typography.stateMessage)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
                .frame(minWidth: EnsembleScaffold.NowPlaying.infoLabelWidth, alignment: .leading)

            Text(value)
                .font(EnsembleDesign.Typography.stateMessage)
                .foregroundColor(EnsembleDesign.Color.primaryText)
                .multilineTextAlignment(.trailing)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func formatTrackDiscInfo(_ track: Track) -> String {
        var parts: [String] = []
        if track.trackNumber > 0 {
            parts.append(String(track.trackNumber))
        }
        if track.discNumber > 1 {
            parts.append("Disc \(track.discNumber)")
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private func formatDate(_ date: Date?) -> String? {
        guard let date else { return nil }
        return MediaFormatters.mediumDate(date)
    }

    private func formatDuration(_ duration: TimeInterval?) -> String? {
        guard let duration, duration > 0 else { return nil }
        return MediaFormatters.collectionDuration(duration)
    }

    private func displayServerName(_ serverName: String?) -> String? {
        guard let serverName else { return nil }
        return DemoModeRedaction.serverName(serverName, isEnabled: settingsManager.demoModeEnabled)
    }
}
