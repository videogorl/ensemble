import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

private struct SendableMediaDetailPlatformImage: @unchecked Sendable {
    let value: PlatformImage

    init(_ value: PlatformImage) {
        self.value = value
    }
}

// MARK: - Media Header Data

public struct MediaHeaderData {
    let title: String
    let subtitle: String?
    let metadataLine: String
    let description: String?
    let artworkPath: String?
    let artworkSourceKey: String?
    let artworkRatingKey: String?
    let artworkFallbackRequests: [ArtworkRequest]
    let sourceKey: String?
    let ratingKey: String?
    let artistRatingKey: String? // Added for cross-navigation
    let trackSourceLabels: [String: String]
    /// Lets UI tests find the header's title text.
    let titleIdentifier: String?

    public init(
        title: String,
        subtitle: String? = nil,
        metadataLine: String,
        description: String? = nil,
        artworkPath: String?,
        artworkSourceKey: String? = nil,
        artworkRatingKey: String? = nil,
        artworkFallbackRequests: [ArtworkRequest] = [],
        sourceKey: String?,
        ratingKey: String? = nil,
        artistRatingKey: String? = nil,
        trackSourceLabels: [String: String] = [:],
        titleIdentifier: String? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.metadataLine = metadataLine
        self.description = description.flatMap { $0.isEmpty ? nil : $0 }
        self.artworkPath = artworkPath
        self.artworkSourceKey = artworkSourceKey
        self.artworkRatingKey = artworkRatingKey
        self.artworkFallbackRequests = artworkFallbackRequests
        self.sourceKey = sourceKey
        self.ratingKey = ratingKey
        self.artistRatingKey = artistRatingKey
        self.trackSourceLabels = trackSourceLabels
        self.titleIdentifier = titleIdentifier
    }

    static func playlistMetadataLine(kind: String?, songCount: Int, duration: String) -> String {
        let counts = songCount > 0 ? [PlaylistActionService.songCount(songCount), duration] : []
        return ([kind].compactMap { $0 } + counts).joined(separator: " · ")
    }
}

func mediaDetailSourceLabel(
    sourceType: MusicSourceType,
    presentation: MusicSourcePresentation,
    demoModeEnabled: Bool
) -> String {
    let serverName = DemoModeRedaction.serverName(
        presentation.serverName,
        isEnabled: demoModeEnabled
    )
    guard sourceType != .appleMusic,
          presentation.libraryName != presentation.serverName else {
        return serverName
    }
    return "\(presentation.libraryName) · \(serverName)"
}

@MainActor
func mediaDetailTrackSourceLabels(
    tracks: [Track],
    accountManager: AccountManager,
    demoModeEnabled: Bool
) -> [String: String] {
    Dictionary(uniqueKeysWithValues: Set(tracks.compactMap(\.sourceCompositeKey)).compactMap { sourceKey in
        guard let sourceType = MediaSourceIdentity.sourceType(from: sourceKey),
              let presentation = accountManager.sourcePresentation(for: sourceKey) else { return nil }
        return (
            sourceKey,
            mediaDetailSourceLabel(
                sourceType: sourceType,
                presentation: presentation,
                demoModeEnabled: demoModeEnabled
            )
        )
    })
}

public struct PlaylistDetailMenuActions {
    let rating: MediaRatingControl?
    let favoriteAvailability: MusicItemActionAvailability
    let isFavorite: Bool
    let downloadAvailability: MusicItemActionAvailability
    let isDownloaded: Bool
    let renameAvailability: MusicItemActionAvailability
    let addItemsAvailability: MusicItemActionAvailability
    let editAvailability: MusicItemActionAvailability
    let deleteAvailability: MusicItemActionAvailability
    let onToggleFavorite: () -> Void
    let onFavorite: () -> Void
    let onToggleDownload: () -> Void
    let onRename: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onPlayNext: () -> Void
    let onPlayLast: () -> Void

    var shownState: [any Equatable] {
        [
            isFavorite, favoriteAvailability, isDownloaded, downloadAvailability, renameAvailability,
            addItemsAvailability, editAvailability, deleteAvailability,
        ]
    }
}

public struct CloudDetailMenuActions {
    /// The playlist row's ID, which its pin uses with no source key.
    let pinID: String
    let rating: MediaRatingControl?
    let onPlayNext: () -> Void
    let onPlayLast: () -> Void
    let onAddToPlaylist: () -> Void
    let edit: MusicItemActionAvailability?
    let onEdit: () -> Void
    let editing: SharedPlaylistEditButtons?
}

public struct AlbumDetailMenuActions {
    let rating: MediaRatingControl?
    let favoriteAvailability: MusicItemActionAvailability
    let isFavorite: Bool
    let downloadAvailability: MusicItemActionAvailability
    let isDownloaded: Bool
    let editMetadataAvailability: MusicItemActionAvailability
    let deleteAvailability: MusicItemActionAvailability
    let onToggleFavorite: () -> Void
    let onFavorite: () -> Void
    let onToggleDownload: () -> Void
    let onAddToPlaylist: (@escaping ([Track], String) -> Void) -> Void
    let onEditMetadata: () -> Void
    let onDelete: () -> Void
    let onPlayNext: () -> Void
    let onPlayLast: () -> Void

    var shownState: [any Equatable] {
        [
            isFavorite, favoriteAvailability, isDownloaded, downloadAvailability, editMetadataAvailability,
            deleteAvailability,
        ]
    }
}

func resolvedPlaylistDetailEditAvailability(
    actionAvailability: MusicItemActionAvailability,
    canEditContents: Bool,
    unavailableReason: String
) -> MusicItemActionAvailability {
    guard actionAvailability.isAvailable else { return actionAvailability }
    return canEditContents ? .available : .unavailable(reason: unavailableReason)
}

func resolvedMergedDownloadMenuAvailability(
    isAnyDownloaded: Bool,
    sourceAvailabilities: [MusicItemActionAvailability]
) -> MusicItemActionAvailability {
    resolvedDownloadMenuAvailability(
        isDownloaded: isAnyDownloaded,
        sourceAvailability: .combined(sourceAvailabilities)
    )
}

func makeMediaHeaderArtworkRequest(
    headerData: MediaHeaderData,
    mediaType: PinnedItemType?,
    tier: ArtworkRequest.Tier = .hero
) -> ArtworkRequest? {
    guard let path = headerData.artworkPath, !path.isEmpty else { return nil }
    let artworkSourceKey = headerData.artworkSourceKey ?? headerData.sourceKey
    let artworkRatingKey = headerData.artworkRatingKey ?? headerData.ratingKey
    let identity = mediaType
        .flatMap(ArtworkRequest.Identity.Kind.init)
        .flatMap {
            ArtworkRequest.Identity(
                ratingKey: artworkRatingKey,
                kind: $0,
                sourcePath: path,
                sourceCompositeKey: artworkSourceKey
            )
        }
    return ArtworkRequest(
        path: path,
        sourceKey: artworkSourceKey,
        ratingKey: artworkRatingKey,
        fallbackPath: nil,
        fallbackRatingKey: nil,
        identity: identity,
        fallbackIdentity: nil,
        tier: tier,
        priority: .high
    )
}

func mediaHeaderArtworkLoadIdentity(
    primary: ArtworkRequest?,
    fallback: ArtworkRequest?
) -> String? {
    mediaHeaderArtworkLoadIdentity(requests: [primary, fallback].compactMap { $0 })
}

func mediaHeaderArtworkLoadIdentity(requests: [ArtworkRequest]) -> String? {
    let keys = requests.map(\.stableBlurCacheKey)
    return keys.isEmpty ? nil : keys.joined(separator: "|fallback|")
}

func mediaHeaderBlurCacheKey(
    resolvedBlurCacheKey: String?,
    requests: [ArtworkRequest]
) -> String? {
    if let resolvedBlurCacheKey {
        return resolvedBlurCacheKey
    }
    guard requests.count == 1 else { return nil }
    return requests[0].stableBlurCacheKey
}

func makePlaylistHeaderFallbackArtworkRequest(
    playlist: Playlist?,
    track: Track?,
    fallbackSourceKey: String?,
    tier: ArtworkRequest.Tier = .hero
) -> ArtworkRequest? {
    if let playlist,
       let path = playlist.fallbackArtworkPath,
       !path.isEmpty {
        let sourceKey = playlist.fallbackArtworkSourceCompositeKey
            ?? playlist.sourceCompositeKey
            ?? fallbackSourceKey
        return ArtworkRequest(
            path: path,
            sourceKey: sourceKey,
            ratingKey: playlist.fallbackArtworkRatingKey,
            fallbackPath: nil,
            fallbackRatingKey: nil,
            identity: ArtworkRequest.Identity(
                ratingKey: playlist.fallbackArtworkRatingKey,
                kind: .album,
                sourcePath: path,
                sourceCompositeKey: sourceKey
            ),
            fallbackIdentity: nil,
            tier: tier,
            priority: .high
        )
    }

    guard let track,
          track.thumbPath?.isEmpty == false || track.fallbackThumbPath?.isEmpty == false else { return nil }

    return ArtworkRequest(
        track: track,
        fallbackSourceKey: fallbackSourceKey,
        tier: tier,
        priority: .high
    )
}

// MARK: - Media Detail View

public struct MediaDetailView<ViewModel: MediaDetailViewModelProtocol>: View {
    @Bindable var viewModel: ViewModel
    let nowPlayingVM: NowPlayingViewModel
    let headerData: MediaHeaderData
    let navigationTitle: String
    let configuration: DetailConfiguration

    private var showArtwork: Bool { configuration.showArtwork }
    private var showTrackNumbers: Bool { configuration.showTrackNumbers }
    private var groupByDisc: Bool { configuration.groupByDisc }
    private var showFilter: Bool { configuration.showFilter }
    private var mediaType: PinnedItemType? { configuration.mediaType }
    private var selectedTrackId: String? { configuration.selectedTrackId }
    private var hiddenCandidates: [HiddenMediaCandidate] { configuration.hiddenCandidates }
    private var hiddenIdentity: HiddenMediaIdentity? { configuration.hiddenIdentity }
    private var includesHidden: Bool { configuration.includesHidden }
    private var additionalFooterContent: AnyView? { configuration.footerContent }
    private var isAlbum: Bool { configuration.mediaType == .album }
    private var playlistMenuActions: PlaylistDetailMenuActions? {
        if case .playlist(let actions) = configuration.menu { return actions }
        return nil
    }
    private var cloudMenuActions: CloudDetailMenuActions? {
        if case .cloud(let actions) = configuration.menu { return actions }
        return nil
    }
    private var albumMenuActions: AlbumDetailMenuActions? {
        if case .album(let actions) = configuration.menu { return actions }
        return nil
    }

    @State private var artworkImage: PlatformImage?
    @State private var blurredArtworkImage: PlatformImage?
    @State private var currentArtworkLoadIdentity: String?
    @State private var resolvedHeaderBlurCacheKey: String?
    @State private var headerArtworkRetryToken = 0
    @State private var showFilterSheet = false
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var libraryItemInfoRequest: LibraryItemInfoRequest?
    @State private var lastPlaylistQuickTarget: Playlist?
    @State private var trackListSupplementalMetadataWidth: CGFloat = 0
    @State private var trackPendingDeletion: Track?
    @State private var isConfirmingTrackDelete = false
    @State private var isDescriptionExpanded = false
    @State private var metadataEditorRequest: ContextMenuMetadataEditorRequest?
    // Targeted NVM observation: only re-evaluate on track/playlist target changes
    @State private var currentTrackId: String?
    @State private var nvmLastPlaylistTargetId: String?
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(MediaSourceActionPresenter.self) private var sourceActionPresenter
    private var pinManager: PinManager { deps.pinManager }
    // Targeted observation: only re-evaluate when these specific values change
    private var activeDownloadTrackIdentities: Set<String> { deps.offlineDownloadService.activeDownloadTrackIdentities }
    private var cloudViewModel: CloudPlaylistDetailViewModel? { viewModel as? CloudPlaylistDetailViewModel }
    private var availabilityGeneration: UInt64 { deps.trackAvailabilityResolver.availabilityGeneration }

    init(
        viewModel: ViewModel,
        nowPlayingVM: NowPlayingViewModel,
        headerData: MediaHeaderData,
        navigationTitle: String,
        configuration: DetailConfiguration,
        initialArtworkImage: PlatformImage? = nil
    ) {
        let mediaType = configuration.mediaType
        self.viewModel = viewModel
        self.nowPlayingVM = nowPlayingVM
        self.headerData = headerData
        self.navigationTitle = navigationTitle
        self.configuration = configuration
        self._artworkImage = State(initialValue: initialArtworkImage)
        // A Shared Playlist's header blurs its first cover, the mosaic's first tile.
        let isPlaylistPage = mediaType == .playlist || viewModel is CloudPlaylistDetailViewModel
        let initialFallbackTrack = isPlaylistPage
            ? viewModel.filteredTracks.first {
                $0.thumbPath?.isEmpty == false || $0.fallbackThumbPath?.isEmpty == false
            }
            : nil
        let initialFallbackDescriptor = isPlaylistPage
            ? makePlaylistHeaderFallbackArtworkRequest(
                playlist: (viewModel as? PlaylistDetailViewModel)?.playlist,
                track: initialFallbackTrack,
                fallbackSourceKey: headerData.sourceKey
            )
            : nil
        let initialLoadIdentity = mediaHeaderArtworkLoadIdentity(
            primary: makeMediaHeaderArtworkRequest(
                headerData: headerData,
                mediaType: mediaType
            ),
            fallback: initialFallbackDescriptor
        )
        self._currentArtworkLoadIdentity = State(
            initialValue: initialArtworkImage == nil ? nil : initialLoadIdentity
        )
    }

    public var body: some View {
        searchableContent
        .task { viewModel.start() }
        // Native track lists manage their own bottom inset so rows can scroll
        // behind the floating mini player without shrinking the table host.
        .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: nowPlayingVM)
        .libraryItemInfoPresentation(request: $libraryItemInfoRequest)
        .sheet(isPresented: $showFilterSheet) {
            FilterSheet(filterOptions: $viewModel.filterOptions)
        }
        .metadataEditorSheet(request: $metadataEditorRequest)
        .confirmationDialog(
            "Delete Track?",
            isPresented: $isConfirmingTrackDelete,
            titleVisibility: .visible,
            presenting: trackPendingDeletion
        ) { track in
            Button("Delete Track", role: .destructive) {
                deleteTrack(track)
            }
            Button("Cancel", role: .cancel) {
                trackPendingDeletion = nil
            }
        } message: { track in
            Text("This permanently deletes \"\(track.title)\" from the Plex server and removes its local cache.")
        }
        .task(id: quickTargetRefreshKey) {
            lastPlaylistQuickTarget = await PlaylistActionPresentationHost.resolveRecentPlaylistTarget(
                for: viewModel.filteredTracks,
                nowPlayingVM: nowPlayingVM
            )
        }
        .task {
            await runInitialLoads()
        }
        .task(id: headerArtworkLoadKey) {
            await loadHeaderArtworkIfNeeded()
        }
        .task {
            for await _ in deps.libraryChanges.events([.artworkServersAvailable])
            where headerArtworkContentIdentity != nil {
                headerArtworkRetryToken &+= 1
            }
        }
        .nowPlayingTrackListObservation(
            nowPlayingVM: nowPlayingVM,
            currentTrackId: $currentTrackId,
            lastPlaylistTargetId: $nvmLastPlaylistTargetId
        )
    }

    @ViewBuilder
    private var searchableContent: some View {
        if showFilter {
            baseContent.detailSearchable(
                text: $viewModel.filterOptions.searchText,
                prompt: "Search songs"
            )
        } else {
            baseContent
        }
    }

    /// Whether the radio button should be shown.
    private var hasRadioButton: Bool {
        isAlbum
    }

    private var playableTracks: [Track] {
        viewModel.playableTracks
    }

    private var shouldShowStandaloneFilterButton: Bool {
        showFilter && (mediaType == nil || headerData.ratingKey == nil) && cloudMenuActions == nil
    }

    private var quickTargetRefreshKey: String {
        let firstTrackID = viewModel.filteredTracks.first?.id ?? "none"
        let playlistTargetID = nvmLastPlaylistTargetId ?? "none"
        return "\(firstTrackID):\(viewModel.filteredTracks.count):\(playlistTargetID)"
    }

    private var headerArtworkLoadKey: String {
        "\(headerArtworkContentIdentity ?? "no-header-artwork")|\(headerArtworkRetryToken)"
    }

    private var headerArtworkContentIdentity: String? {
        mediaHeaderArtworkLoadIdentity(requests: headerArtworkRequests)
    }

    private var primaryHeaderArtworkRequest: ArtworkRequest? {
        makeMediaHeaderArtworkRequest(
            headerData: headerData,
            mediaType: mediaType
        )
    }

    private var isPlaylistPage: Bool { mediaType == .playlist || cloudViewModel != nil }

    private var playlistHeaderFallbackArtworkTrack: Track? {
        guard isPlaylistPage else { return nil }
        return viewModel.filteredTracks.first { track in
            track.thumbPath?.isEmpty == false || track.fallbackThumbPath?.isEmpty == false
        }
    }

    private var headerArtworkContinuityIdentity: String {
        [
            headerData.sourceKey ?? "",
            headerData.artworkPath ?? "",
            headerData.ratingKey ?? ""
        ].description
    }

    private var isPinnedForHeader: Bool {
        let pinnedIdentities = Set(pinManager.pinnedItems.map(\.sourceScopedID))
        if let customIsPinned = configuration.pin?.isPinned {
            return customIsPinned(pinnedIdentities)
        }
        guard let ratingKey = headerData.ratingKey else { return false }
        return pinnedIdentities.contains(PinnedItem.sourceScopedID(id: ratingKey, sourceKey: headerData.sourceKey))
    }

    /// Toolbar menu with Pin/Unpin action
    private func pinMenuButton(ratingKey: String, mediaType: PinnedItemType) -> some View {
        let isPinned = isPinnedForHeader
        let sourceKey = headerData.sourceKey
        let hasFilteredTracks = !viewModel.filteredTracks.isEmpty
        let hasTracks = !viewModel.tracks.isEmpty
        let recentPlaylistTitle =
            isAlbum
            ? PlaylistActionPresentationHost.recentPlaylistTitle(
                for: viewModel.filteredTracks,
                target: lastPlaylistQuickTarget,
                nowPlayingVM: nowPlayingVM
            )
            : nil
        let key: [any Equatable] =
            toolbarMenuKey + [
                mediaType, isPinned, hasFilteredTracks, hasTracks, recentPlaylistTitle,
            ]
        return KeyedMenu(rebuildsOn: key) {
            #if os(iOS)
            if let headerRating {
                MediaRatingMenuRow(control: headerRating)
            }
            #endif

            filtersMenuItem

            if isAlbum {
                if let albumMenuActions {
                    Button {
                        albumMenuActions.onPlayNext()
                    } label: {
                        MediaActionLabel(kind: .playNext)
                    }
                    .disabled(!hasFilteredTracks)

                    Button {
                        albumMenuActions.onPlayLast()
                    } label: {
                        MediaActionLabel(kind: .playLast)
                    }
                    .disabled(!hasFilteredTracks)

                    if let recentPlaylistTitle {
                        Button {
                            PlaylistActionPresentationHost.addToRecentPlaylist(
                                viewModel.filteredTracks,
                                target: lastPlaylistQuickTarget,
                                nowPlayingVM: nowPlayingVM
                            )
                        } label: {
                            MediaActionLabel(kind: .addToRecentPlaylist(recentPlaylistTitle))
                        }
                    }

                    Button {
                        albumMenuActions.onAddToPlaylist { tracks, title in
                            presentPlaylistPicker(with: tracks, title: title)
                        }
                    } label: {
                        MediaActionLabel(kind: .addToPlaylist)
                    }
                    .disabled(!hasFilteredTracks)

                    Divider()

                    if !showsRatingRow {
                        Button {
                            albumMenuActions.onToggleFavorite()
                        } label: {
                            MediaActionLabel(kind: .favorite(
                                isFavorited: albumMenuActions.isFavorite,
                                usesFilledIcon: false
                            ))
                        }
                        .disabled(!albumMenuActions.favoriteAvailability.isAvailable)
                        .accessibilityHint(albumMenuActions.favoriteAvailability.reason ?? "")
                    }

                    let album = Album(
                        id: ratingKey,
                        key: headerData.ratingKey ?? ratingKey,
                        title: headerData.title,
                        artistName: headerData.subtitle,
                        sourceCompositeKey: sourceKey
                    )
                    #if !os(tvOS) // The TV app has no share sheet.
                    Button {
                        ShareActions.shareEnsembleLink(album, deps: deps)
                    } label: {
                        MediaActionLabel(kind: .shareEnsembleLink)
                    }

                    Button {
                        ShareActions.shareAlbumLink(album, deps: deps)
                    } label: {
                        MediaActionLabel(kind: .shareLink)
                    }
                    #endif

                    Button {
                        libraryItemInfoRequest = .album(album)
                    } label: {
                        MediaActionLabel(kind: .getInfo)
                    }

                    Button {
                        if let customAction = configuration.pin?.toggle {
                            customAction(isPinned)
                        } else {
                            deps.pinManager.togglePin(
                                id: ratingKey,
                                sourceKey: headerData.sourceKey ?? "",
                                type: mediaType,
                                title: headerData.title,
                                isPinned: isPinned
                            )
                        }
                    } label: {
                        MediaActionLabel(kind: .pin(isPinned: isPinned))
                    }

                    #if !os(tvOS)
                    Button {
                        albumMenuActions.onToggleDownload()
                    } label: {
                        MediaActionLabel(kind: .download(isDownloaded: albumMenuActions.isDownloaded))
                    }
                    .disabled(!albumMenuActions.downloadAvailability.isAvailable)
                    .accessibilityHint(albumMenuActions.downloadAvailability.reason ?? "")
                    #endif

                    Button {
                        albumMenuActions.onEditMetadata()
                    } label: {
                        MediaActionLabel(kind: .editMetadata)
                    }
                    .disabled(!albumMenuActions.editMetadataAvailability.isAvailable)
                    .accessibilityHint(albumMenuActions.editMetadataAvailability.reason ?? "")
                }
            } else {
                if mediaType != .playlist {
                    Button {
                        switch mediaType {
                        case .album:
                            let album = Album(
                                id: ratingKey,
                                key: headerData.ratingKey ?? ratingKey,
                                title: headerData.title,
                                artistName: headerData.subtitle,
                                sourceCompositeKey: sourceKey
                            )
                            libraryItemInfoRequest = .album(album)
                        case .playlist:
                            let playlist = Playlist(
                                id: ratingKey,
                                key: headerData.ratingKey ?? ratingKey,
                                title: headerData.title,
                                isSmart: false,
                                trackCount: 0,
                                duration: 0,
                                sourceCompositeKey: sourceKey
                            )
                            libraryItemInfoRequest = .playlist(playlist)
                        case .artist:
                            break
                        }
                    } label: {
                        MediaActionLabel(kind: .getInfo)
                    }
                    .disabled(mediaType == .artist)
                }

                Button {
                    if let customAction = configuration.pin?.toggle {
                        customAction(isPinned)
                    } else {
                        deps.pinManager.togglePin(
                            id: ratingKey,
                            sourceKey: headerData.sourceKey ?? "",
                            type: mediaType,
                            title: headerData.title,
                            isPinned: isPinned
                        )
                    }
                } label: {
                    MediaActionLabel(kind: .pin(isPinned: isPinned))
                }

                #if !os(tvOS) // The TV app has no downloads.
                switch mediaType {
                case .album:
                    let album = Album(
                        id: ratingKey,
                        key: headerData.ratingKey ?? ratingKey,
                        title: headerData.title,
                        artistName: headerData.subtitle,
                        sourceCompositeKey: sourceKey
                    )
                    let isDownloaded = deps.offlineDownloadService.isAlbumDownloadEnabled(album)
                    let availability = resolvedDownloadMenuAvailability(
                        isDownloaded: isDownloaded,
                        sourceAvailability: album.actionAvailability(for: .download)
                    )
                    Button {
                        Task {
                            await deps.offlineDownloadService.setAlbumDownloadEnabled(album, isEnabled: !isDownloaded)
                        }
                    } label: {
                        MediaActionLabel(kind: .download(isDownloaded: isDownloaded))
                    }
                    .disabled(!availability.isAvailable)
                    .accessibilityHint(availability.reason ?? "")

                case .artist:
                    let artist = Artist(
                        id: ratingKey,
                        key: headerData.ratingKey ?? ratingKey,
                        name: headerData.title,
                        summary: nil,
                        thumbPath: headerData.artworkPath,
                        artPath: nil,
                        sourceCompositeKey: sourceKey
                    )
                    let isDownloaded = deps.offlineDownloadService.isArtistDownloadEnabled(artist)
                    let availability = resolvedDownloadMenuAvailability(
                        isDownloaded: isDownloaded,
                        sourceAvailability: artist.actionAvailability(for: .download)
                    )
                    Button {
                        Task {
                            await deps.offlineDownloadService.setArtistDownloadEnabled(artist, isEnabled: !isDownloaded)
                        }
                    } label: {
                        MediaActionLabel(kind: .download(isDownloaded: isDownloaded))
                    }
                    .disabled(!availability.isAvailable)
                    .accessibilityHint(availability.reason ?? "")

                case .playlist:
                    let playlist = Playlist(
                        id: ratingKey,
                        key: headerData.ratingKey ?? ratingKey,
                        title: headerData.title,
                        summary: nil,
                        isSmart: false,
                        trackCount: 0,
                        duration: 0,
                        sourceCompositeKey: sourceKey
                    )
                    let isDownloaded = playlistMenuActions?.isDownloaded
                        ?? deps.offlineDownloadService.isPlaylistDownloadEnabled(playlist)
                    let availability = playlistMenuActions?.downloadAvailability
                        ?? resolvedDownloadMenuAvailability(
                            isDownloaded: isDownloaded,
                            sourceAvailability: playlist.actionAvailability(for: .download)
                        )
                    Button {
                        if let playlistMenuActions {
                            playlistMenuActions.onToggleDownload()
                        } else {
                            Task {
                                await deps.offlineDownloadService.setPlaylistDownloadEnabled(
                                    playlist,
                                    isEnabled: !isDownloaded
                                )
                            }
                        }
                    } label: {
                        MediaActionLabel(kind: .download(isDownloaded: isDownloaded))
                    }
                    .disabled(!availability.isAvailable)
                    .accessibilityHint(availability.reason ?? "")
                }
                #endif
            }

            if let playlistMenuActions {
                Button {
                    playlistMenuActions.onPlayNext()
                } label: {
                    MediaActionLabel(kind: .playNext)
                }
                .disabled(!hasFilteredTracks)

                Button {
                    playlistMenuActions.onPlayLast()
                } label: {
                    MediaActionLabel(kind: .playLast)
                }
                .disabled(!hasFilteredTracks)

                Button {
                    let copied = (viewModel as? MergedPlaylistDetailViewModel)?.displayPlaylist.playlists
                        ?? [(viewModel as? PlaylistDetailViewModel)?.playlist
                            ?? Playlist(id: ratingKey, key: ratingKey, title: headerData.title, sourceCompositeKey: sourceKey)]
                    playlistActionRequest = PlaylistActionPresentationHost.request(
                        copying: copied, tracks: viewModel.tracks, preferences: deps.settingsManager.mergingPreferences
                    )
                } label: {
                    MediaActionLabel(kind: .addToPlaylist)
                }
                .disabled(!hasTracks)
                .accessibilityIdentifier("playlist.detail.menu.addToPlaylist")

                Divider()

                if !showsRatingRow {
                    Button {
                        playlistMenuActions.onToggleFavorite()
                    } label: {
                        MediaActionLabel(kind: .favorite(
                            isFavorited: playlistMenuActions.isFavorite,
                            usesFilledIcon: false
                        ))
                    }
                    .disabled(!playlistMenuActions.favoriteAvailability.isAvailable)
                    .accessibilityHint(playlistMenuActions.favoriteAvailability.reason ?? "")
                }

                let playlist = Playlist(
                    id: ratingKey,
                    key: headerData.ratingKey ?? ratingKey,
                    title: headerData.title,
                    isSmart: false,
                    trackCount: 0,
                    duration: 0,
                    sourceCompositeKey: sourceKey
                )
                Button {
                    if let merged = viewModel as? MergedPlaylistDetailViewModel {
                        let sources = merged.displayPlaylist.playlists
                        libraryItemInfoRequest = .playlist(merged.displayPlaylist.primaryPlaylist, sources: sources)
                    } else {
                        libraryItemInfoRequest = .playlist((viewModel as? PlaylistDetailViewModel)?.playlist ?? playlist)
                    }
                } label: {
                    MediaActionLabel(kind: .getInfo)
                }

                Button {
                    playlistMenuActions.onRename()
                } label: {
                    MediaActionLabel(kind: .rename)
                }
                .disabled(!playlistMenuActions.renameAvailability.isAvailable)
                .accessibilityHint(playlistMenuActions.renameAvailability.reason ?? "")

                Button {
                    playlistMenuActions.onEdit()
                } label: {
                    MediaActionLabel(kind: .editPlaylist)
                }
                .disabled(!playlistMenuActions.editAvailability.isAvailable)
                .accessibilityHint(playlistMenuActions.editAvailability.reason ?? "")

                if hasHiddenMediaAction {
                    HiddenMediaDetailMenuButton(
                        candidates: hiddenCandidates,
                        identity: hiddenIdentity
                    )
                }

                Button(role: .destructive) {
                    playlistMenuActions.onDelete()
                } label: {
                    MediaActionLabel(kind: .deletePlaylist)
                }
                .disabled(!playlistMenuActions.deleteAvailability.isAvailable)
                .accessibilityHint(playlistMenuActions.deleteAvailability.reason ?? "")
            }

            if let albumMenuActions {
                if hasHiddenMediaAction {
                    HiddenMediaDetailMenuButton(
                        candidates: hiddenCandidates,
                        identity: hiddenIdentity
                    )
                }

                Button(role: .destructive) {
                    albumMenuActions.onDelete()
                } label: {
                    MediaActionLabel(kind: .deleteAlbum)
                }
                .disabled(!albumMenuActions.deleteAvailability.isAvailable)
                .accessibilityHint(albumMenuActions.deleteAvailability.reason ?? "")
            }

            if playlistMenuActions == nil, albumMenuActions == nil, hasHiddenMediaAction {
                HiddenMediaDetailMenuButton(
                    candidates: hiddenCandidates,
                    identity: hiddenIdentity
                )
            }

            configuration.menuInfo
        } label: {
            Image(systemName: EnsembleDesign.Icon.trackActionsCircle)
        }
    }

    @ViewBuilder
    private var filtersMenuItem: some View {
        if showFilter {
            Button {
                showFilterSheet = true
            } label: {
                Label(
                    "Filters",
                    systemImage: viewModel.filterOptions.hasActiveFilters
                        ? EnsembleDesign.Icon.filterCircleFilled
                        : EnsembleDesign.Icon.filterCircle
                )
            }

            Divider()
        }
    }

    /// A Shared Playlist's menu. Songs that can't play here are left out, as for Play and Shuffle.
    private func cloudMenuButton(_ actions: CloudDetailMenuActions) -> some View {
        let hasPlayableTracks = !playableTracks.isEmpty
        let hasTracks = !viewModel.tracks.isEmpty
        let key: [any Equatable] =
            toolbarMenuKey + [
                actions.pinID, actions.edit, actions.editing?.target, hasPlayableTracks, hasTracks,
            ]
        return KeyedMenu(rebuildsOn: key) {
            #if os(iOS)
            if let headerRating {
                MediaRatingMenuRow(control: headerRating)
            }
            #endif

            filtersMenuItem

            Button {
                actions.onPlayNext()
            } label: {
                MediaActionLabel(kind: .playNext)
            }
            .disabled(!hasPlayableTracks)

            Button {
                actions.onPlayLast()
            } label: {
                MediaActionLabel(kind: .playLast)
            }
            .disabled(!hasPlayableTracks)

            Button {
                actions.onAddToPlaylist()
            } label: {
                MediaActionLabel(kind: .addToPlaylist)
            }
            .accessibilityIdentifier("cloudPlaylist.detail.menu.addToPlaylist")

            if !showsRatingRow, let rating = actions.rating {
                Button {
                    rating.tap(.favorite)
                } label: {
                    MediaActionLabel(kind: .favorite(isFavorited: rating.selection == .favorite, usesFilledIcon: false))
                }
                .accessibilityIdentifier("cloudPlaylist.detail.menu.favorite")
            }

            let isPinned = pinManager.isPinned(id: actions.pinID, sourceKey: "")
            Button {
                pinManager.togglePin(
                    id: actions.pinID, sourceKey: "", type: .playlist, title: headerData.title, isPinned: isPinned
                )
            } label: {
                MediaActionLabel(kind: .pin(isPinned: isPinned))
            }
            .accessibilityIdentifier("cloudPlaylist.detail.menu.pin")

            let row = Playlist(id: actions.pinID, key: Playlist.cloudPlaylistKey, title: headerData.title)
            #if !os(tvOS)
            Button {
                Task { await deps.offlineDownloadService.toggleDownloads(for: [row]) }
            } label: {
                MediaActionLabel(
                    kind: .download(isDownloaded: deps.offlineDownloadService.isPlaylistDownloadEnabled(row)))
            }
            .accessibilityIdentifier("cloudPlaylist.detail.menu.download")
            #endif

            Divider()
            Button {
                libraryItemInfoRequest = .playlist(row)
            } label: {
                MediaActionLabel(kind: .getInfo)
            }
            .accessibilityIdentifier("cloudPlaylist.detail.menu.getInfo")
            HiddenMediaDetailMenuButton(candidates: [], identity: HiddenMediaIdentity(row))

            if let editing = actions.editing {
                Divider()
                if let edit = actions.edit {
                    Button {
                        actions.onEdit()
                    } label: {
                        MediaActionLabel(kind: .editPlaylist)
                    }
                    .disabled(!edit.isAvailable || !hasTracks)
                    .accessibilityHint(edit.reason ?? "")
                    .accessibilityIdentifier("cloudPlaylist.detail.menu.edit")
                }
                editing
            }

            configuration.menuInfo
        } label: {
            Image(systemName: EnsembleDesign.Icon.trackActionsCircle)
        }
        .accessibilityIdentifier("cloudPlaylist.detail.menu")
    }

    private var toolbarMenuKey: [any Equatable] {
        [
            headerData.title, headerData.subtitle, headerData.sourceKey, headerData.ratingKey,
            headerData.artworkPath, headerRating?.selection, showFilter, hiddenCandidates.map(\.id),
            hiddenIdentity, configuration.menuInfo?.sourceKeys, configuration.menuInfo?.statsKey,
            configuration.menuInfo?.stats,
        ] + (albumMenuActions?.shownState ?? []) + (playlistMenuActions?.shownState ?? [])
    }

    private var hasHiddenMediaAction: Bool {
        hiddenIdentity != nil || !hiddenCandidates.isEmpty
    }

    private func presentPlaylistPicker(with tracks: [Track], title: String = "Add Album to Playlist") {
        guard !tracks.isEmpty else {
            deps.toastCenter.show(
                ToastPayload(
                    style: .warning,
                    iconSystemName: EnsembleDesign.Icon.error,
                    title: "No tracks available",
                    message: "Try again after the album finishes loading.",
                    dedupeKey: "album-playlist-picker-empty"
                )
            )
            return
        }

        playlistActionRequest = PlaylistActionPresentationHost.request(for: tracks, title: title)
    }

    private func presentTrackMetadataEditor(_ track: Track) {
        metadataEditorRequest = ContextMenuMetadataEditorRequest(
            kind: .track,
            currentTitle: track.title
        ) { newTitle in
            do {
                let toast = try await deps.metadataMutationService.editTrack(
                    track,
                    title: newTitle
                )
                await MainActor.run {
                    deps.toastCenter.show(toast)
                }
            } catch {
                await MainActor.run {
                    deps.toastCenter.show(
                        deps.metadataMutationService.editFailureToast(
                            noun: "Track",
                            itemID: track.sourceScopedID,
                            error: error,
                            scope: .track
                        )
                    )
                }
                throw error
            }
        }
    }

    private func deleteTrack(_ track: Track) {
        Task {
            do {
                let toast = try await deps.metadataMutationService.deleteTrack(track)
                await MainActor.run {
                    trackPendingDeletion = nil
                    deps.toastCenter.show(toast)
                }
            } catch {
                await MainActor.run {
                    trackPendingDeletion = nil
                    deps.toastCenter.show(
                        deps.metadataMutationService.deleteFailureToast(
                            noun: "Track",
                            itemID: track.sourceScopedID,
                            error: error,
                            scope: .track
                        )
                    )
                }
            }
        }
    }

    private var playlistTrackRemovalHandler: ((Track, Int, String?) -> Void)? {
        if let cloudViewModel {
            return cloudTrackRemovalHandler(cloudViewModel)
        }

        if let playlistViewModel = viewModel as? PlaylistDetailViewModel,
           playlistViewModel.playlist.supportsPlaylistEditing {
            return { track, _, rowID in
                removeTrackFromPlaylist(track, rowID: rowID, playlistViewModel: playlistViewModel)
            }
        }

        if let mergedPlaylistViewModel = viewModel as? MergedPlaylistDetailViewModel,
           !mergedPlaylistViewModel.displayPlaylist.editablePlaylists.isEmpty {
            return { track, _, rowID in
                removeTrackFromMergedPlaylist(
                    track,
                    rowID: rowID,
                    playlistViewModel: mergedPlaylistViewModel
                )
            }
        }

        return nil
    }

    /// A Shared Playlist removes the song its row's record ID names, under the generation its rows were published under.
    /// Nil, so the menu offers no removal, while edits are off.
    private func cloudTrackRemovalHandler(_ cloudViewModel: CloudPlaylistDetailViewModel) -> ((Track, Int, String?) -> Void)? {
        let service = deps.cloudPlaylistService
        guard let generation = cloudViewModel.generation,
              let target = service.editTarget(id: cloudViewModel.playlistID), target.generation == generation else { return nil }
        let id = target.id
        return { track, _, recordName in
            guard let recordName else { return }
            Task { @MainActor in
                await deps.mutationCoordinator.removeFromCloudPlaylist(
                    recordName: recordName, trackTitle: track.title, id: id, service: service, generation: generation
                )
            }
        }
    }

    private func removeTrackFromPlaylist(
        _ track: Track,
        rowID: String?,
        playlistViewModel: PlaylistDetailViewModel
    ) {
        Task { @MainActor in
            await deps.mutationCoordinator.showingPlaylistRemovalFeedback(
                trackTitle: track.title,
                dedupeSuffix: "\(playlistViewModel.playlist.id)-\(track.sourceScopedID)"
            ) {
                await playlistViewModel.removeTrackFromPlaylist(track, rowID: rowID)
                    ? nil
                    : playlistViewModel.error
            }
        }
    }

    private func removeTrackFromMergedPlaylist(
        _ track: Track,
        rowID: String?,
        playlistViewModel: MergedPlaylistDetailViewModel
    ) {
        Task { @MainActor in
            await deps.mutationCoordinator.showingPlaylistRemovalFeedback(
                trackTitle: track.title,
                dedupeSuffix: "merged-\(playlistViewModel.displayPlaylist.id)-\(track.sourceScopedID)"
            ) {
                await playlistViewModel.removeTrackFromPlaylist(track, rowID: rowID)
                    ? nil
                    : playlistViewModel.error
            }
        }
    }

    /// Base content without filter UI — shared between filtered and unfiltered modes.
    /// The header is embedded in the `TrackListHost` table. The only safe-area
    /// override left here is the top toolbar bleed for artwork-backed detail
    /// chrome; bottom spacing stays owned by the native table inset and the
    /// root mini-player container.
    private var baseContent: some View {
        DetailScreen(
            title: navigationTitle,
            style: .trackList,
            backdrop: DetailBackdrop(
                artworkImage: artworkImage,
                blurredImage: blurredArtworkImage,
                blurCacheKey: currentHeaderBlurCacheKey,
                continuityIdentity: headerArtworkContinuityIdentity
            )
        ) {
            if shouldShowStandaloneFilterButton {
                EnsembleBrowseFilterButton(
                    title: "Filter Tracks",
                    hasActiveFilters: viewModel.filterOptions.hasActiveFilters
                ) {
                    showFilterSheet = true
                }
            }

            if let mediaType = mediaType,
               let ratingKey = headerData.ratingKey {
                pinMenuButton(ratingKey: ratingKey, mediaType: mediaType)
            } else if let cloudMenuActions {
                #if os(iOS) || os(macOS)
                if let target = cloudMenuActions.editing?.target, target.id.isOwned {
                    SharedPlaylistShareButton(target: target)
                }
                #endif
                cloudMenuButton(cloudMenuActions)
            }
        } content: {
            detailContent
        }
        .measuredWidth(onChange: updateTrackListSupplementalMetadataWidth)
    }

    @ViewBuilder
    private var detailContent: some View {
        #if os(iOS)
        // Always use the native table, even with 0 tracks.
        // Loading/empty indicators are shown via tableFooterContent.
        // This keeps the header (genre chips + artwork + buttons) in a single
        // code path with consistent safe area handling. The table uses UIKit's
        // automatic top content inset so rows can pass under transparent toolbar
        // chrome without a SwiftUI spacer or titlebar compensation shim.
        tracksSection
        #else
        VStack(spacing: EnsembleDesign.Spacing.none) {
            tracksSection
            Spacer(minLength: EnsembleDesign.Spacing.none)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #endif
    }

    private func runInitialLoads() async {
        await loadTracksIfNeeded()
        if let supplementalLoad = configuration.supplementalLoad {
            await supplementalLoad()
        }
    }

    private func loadTracksIfNeeded() async {
        if !viewModel.hasLoadedTracks {
            await viewModel.loadTracks()
        }
    }

    private func loadHeaderArtworkIfNeeded() async {
        let requests = headerArtworkRequests
        guard let loadIdentity = headerArtworkContentIdentity,
              !requests.isEmpty else {
            await MainActor.run {
                currentArtworkLoadIdentity = nil
                resolvedHeaderBlurCacheKey = nil
                artworkImage = nil
                blurredArtworkImage = nil
            }
            return
        }

        let existingImage = await MainActor.run { () -> SendableMediaDetailPlatformImage? in
            if self.currentArtworkLoadIdentity != loadIdentity {
                self.artworkImage = nil
                self.blurredArtworkImage = nil
                self.resolvedHeaderBlurCacheKey = nil
            }
            self.currentArtworkLoadIdentity = loadIdentity
            return self.artworkImage.map(SendableMediaDetailPlatformImage.init)
        }?.value

        if let existingImage {
            let alreadyHasBlur = await MainActor.run { self.blurredArtworkImage != nil }
            let blurCacheKey = await MainActor.run { self.currentHeaderBlurCacheKey }
            if !alreadyHasBlur, let blurCacheKey {
                let blurredImage = await deps.artworkLoader.blurredImage(
                    for: existingImage,
                    cacheKey: blurCacheKey,
                    scheduler: deps.foregroundWorkScheduler
                )
                guard !Task.isCancelled,
                      await isCurrentArtworkLoad(identity: loadIdentity) else {
                    return
                }
                await MainActor.run {
                    if self.currentArtworkLoadIdentity == loadIdentity {
                        self.blurredArtworkImage = blurredImage
                    }
                }
            }
        }

        _ = await resolveHeaderArtwork(requests, loadIdentity: loadIdentity)
    }

    private func resolveHeaderArtwork(
        _ requests: [ArtworkRequest],
        loadIdentity: String
    ) async -> Bool {
        let retryDelays: [UInt64] = [
            0,
            300_000_000,
            900_000_000,
            1_800_000_000
        ]

        for delay in retryDelays {
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled else { return false }
            guard await isCurrentArtworkLoad(identity: loadIdentity) else { return false }
            for request in requests {
                guard let resolved = await deps.artworkLoader.resolvedImage(for: request) else {
                    continue
                }
                guard !Task.isCancelled,
                      await isCurrentArtworkLoad(identity: loadIdentity) else {
                    return false
                }
                await applyResolvedHeaderArtwork(
                    resolved,
                    loadIdentity: loadIdentity
                )
                return true
            }
        }
        return false
    }

    private func applyResolvedHeaderArtwork(
        _ resolved: ArtworkResolvedImage,
        loadIdentity: String
    ) async {
        guard !Task.isCancelled,
              await isCurrentArtworkLoad(identity: loadIdentity) else { return }
        await MainActor.run {
            if self.currentArtworkLoadIdentity == loadIdentity {
                self.artworkImage = resolved.image
                self.resolvedHeaderBlurCacheKey = resolved.blurCacheKey
            }
        }

        let blurredImage = await deps.artworkLoader.blurredImage(
            for: resolved.image,
            cacheKey: resolved.blurCacheKey,
            scheduler: deps.foregroundWorkScheduler
        )
        guard !Task.isCancelled,
              await isCurrentArtworkLoad(identity: loadIdentity) else { return }
        await MainActor.run {
            if self.currentArtworkLoadIdentity == loadIdentity {
                self.blurredArtworkImage = blurredImage
            }
        }
    }

    private func isCurrentArtworkLoad(identity: String) async -> Bool {
        await MainActor.run {
            self.currentArtworkLoadIdentity == identity
        }
    }

    private func playlistHeaderFallbackArtworkRequest() -> ArtworkRequest? {
        guard isPlaylistPage else { return nil }
        return makePlaylistHeaderFallbackArtworkRequest(
            playlist: (viewModel as? PlaylistDetailViewModel)?.playlist,
            track: playlistHeaderFallbackArtworkTrack,
            fallbackSourceKey: headerData.sourceKey
        )
    }

    private var headerArtworkRequests: [ArtworkRequest] {
        var seen = Set<String>()
        let all =
            [primaryHeaderArtworkRequest].compactMap { $0 }
            + headerData.artworkFallbackRequests
            + [playlistHeaderFallbackArtworkRequest()].compactMap { $0 }
        return all.filter { seen.insert($0.stableBlurCacheKey).inserted }
    }

    private var currentHeaderBlurCacheKey: String? {
        mediaHeaderBlurCacheKey(
            resolvedBlurCacheKey: currentArtworkLoadIdentity == headerArtworkContentIdentity
                ? resolvedHeaderBlurCacheKey
                : nil,
            requests: headerArtworkRequests
        )
    }

    /// Renders the subtitle text (artist name), optionally as a navigation link to the artist.
    @ViewBuilder
    private func subtitleView(alignment: TextAlignment) -> some View {
        if let subtitle = headerData.subtitle {
            if headerData.artistRatingKey != nil || mediaType == .album {
                navigationCoordinator.routeLink(
                    to: .artistNamed(
                        name: subtitle,
                        fallbackID: headerData.artistRatingKey,
                        sourceKey: headerData.sourceKey,
                        includesHidden: includesHidden
                    )
                ) {
                    Text(subtitle)
                        .font(EnsembleDesign.Typography.detailSubtitle)
                        .foregroundColor(EnsembleDesign.Color.accent)
                        .multilineTextAlignment(alignment)
                        .lineLimit(2)
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(subtitle)
                    .font(EnsembleDesign.Typography.detailSubtitle)
                    .multilineTextAlignment(alignment)
                    .lineLimit(2)
            }
        }
    }

    @ViewBuilder
    private var headerArtwork: some View {
        let artworkCornerRadius = ArtworkCornerRadius.square(for: ArtworkSize.medium)

        Group {
            if let cloudViewModel {
                SharedPlaylistArtwork(id: cloudViewModel.playlistID, size: .medium, cornerRadius: artworkCornerRadius)
            } else if let artworkImage {
                platformHeaderArtwork(artworkImage)
                    .clipShape(RoundedRectangle(cornerRadius: artworkCornerRadius, style: .continuous))
            } else {
                headerArtworkPlaceholder
                    .clipShape(RoundedRectangle(cornerRadius: artworkCornerRadius, style: .continuous))
            }
        }
        .favoriteArtworkFeedback(isEnabled: canFavoriteHeaderArtwork, onFavorite: favoriteHeaderArtwork)
    }

    private var canFavoriteHeaderArtwork: Bool {
        if let albumMenuActions {
            return albumMenuActions.isFavorite || albumMenuActions.favoriteAvailability.isAvailable
        }
        if let playlistMenuActions {
            return playlistMenuActions.isFavorite || playlistMenuActions.favoriteAvailability.isAvailable
        }
        return cloudMenuActions?.rating != nil
    }

    private var headerRating: MediaRatingControl? {
        albumMenuActions?.rating ?? playlistMenuActions?.rating ?? cloudMenuActions?.rating
    }

    /// Whether the menu has the rating row instead of a Favorite item.
    private var showsRatingRow: Bool {
        #if os(iOS)
        headerRating != nil
        #else
        false
        #endif
    }

    private func favoriteHeaderArtwork() {
        if let albumMenuActions {
            albumMenuActions.onFavorite()
        } else if let playlistMenuActions {
            playlistMenuActions.onFavorite()
        } else if let rating = cloudMenuActions?.rating, rating.selection != .favorite {
            rating.tap(.favorite)
        }
    }

    private var headerArtworkPlaceholder: some View {
        let frameSize = ArtworkSize.medium.cgSize
        let iconSize = frameSize.width * 0.3

        return ZStack {
            EnsembleDesign.Color.placeholderArtwork

            Image(systemName: EnsembleDesign.Icon.musicNote)
                .font(.system(size: iconSize))
                .foregroundColor(EnsembleDesign.Color.placeholderArtworkIcon)
        }
        .frame(width: frameSize.width, height: frameSize.height)
    }

    @ViewBuilder
    private func platformHeaderArtwork(_ image: PlatformImage) -> some View {
        #if os(macOS)
        Image(nsImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: ArtworkSize.medium.cgSize.width, height: ArtworkSize.medium.cgSize.height)
        #else
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: ArtworkSize.medium.cgSize.width, height: ArtworkSize.medium.cgSize.height)
        #endif
    }

    private func headerMetadata(alignment: HorizontalAlignment) -> some View {
        let textAlignment: TextAlignment = alignment == .center ? .center : .leading

        return VStack(alignment: alignment, spacing: EnsembleScaffold.DetailSurface.metadataSpacing) {
            Text(headerData.title)
                .font(EnsembleDesign.Typography.sectionTitle)
                .multilineTextAlignment(textAlignment)
                #if os(iOS)
            .modifier(TrackListTitleMeasurement())
                #else
                .background(TitleOffsetTracker(coordinateSpace: DetailScreen<EmptyView, EmptyView>.scrollSpace))
                #endif
                .if(headerData.titleIdentifier != nil) { $0.accessibilityIdentifier(headerData.titleIdentifier ?? "") }

            subtitleView(alignment: textAlignment)

            Text(headerData.metadataLine)
                .font(EnsembleDesign.Typography.stateMessage)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
                .multilineTextAlignment(textAlignment)

            if let description = headerData.description {
                MediaHeaderDescription(
                    text: description, alignment: alignment, isExpanded: $isDescriptionExpanded
                )
            }
        }
    }

    private var actionButtons: some View {
        MediaDetailSurface<EmptyView>.PlaybackActionRow(
            horizontalPadding: TrackListLayoutMetrics.rowHorizontalPadding,
            bottomPadding: EnsembleDesign.Spacing.lg,
            isDisabled: playableTracks.isEmpty,
            play: { playDetail(shuffle: false) },
            shuffle: { playDetail(shuffle: true) }
        ) {
            // Radio button (for Artist or Album views)
            radioButton
        }
    }

    /// Compact action buttons for the wide header layout — don't stretch to fill width.
    private func wideActionButtons(availableWidth: CGFloat) -> some View {
        MediaDetailSurface<EmptyView>.AdaptivePlaybackActionRow(
            availableWidth: availableWidth,
            isDisabled: playableTracks.isEmpty,
            includesExtraActions: hasRadioButton,
            play: { playDetail(shuffle: false) },
            shuffle: { playDetail(shuffle: true) }
        ) {
            radioButton
        }
    }

    private func playDetail(shuffle: Bool) {
        if let cloud = cloudViewModel {
            nowPlayingVM.playSharedPlaylist(cloud, action: shuffle ? .shuffle : .play)
        } else if shuffle {
            nowPlayingVM.shufflePlay(tracks: playableTracks, context: playbackStartContext)
        } else {
            nowPlayingVM.play(tracks: playableTracks, context: playbackStartContext)
        }
    }

    private var playbackStartContext: PlaybackStartContext {
        guard let mediaType, let ratingKey = headerData.ratingKey else {
            return PlaybackStartContext(playlistOrigins: viewModel.playlistOrigins)
        }

        let source: PlaybackStartSource
        switch mediaType {
        case .album:
            source = .album
        case .artist:
            source = .artist
        case .playlist:
            source = .playlist
        }

        return .media(
            source: source,
            id: ratingKey,
            sourceCompositeKey: headerData.sourceKey,
            displayName: headerData.title,
            secondaryText: headerData.subtitle,
            playlistOrigins: viewModel.playlistOrigins
        )
    }

    @ViewBuilder
    private var radioButton: some View {
        if isAlbum {
            Button {
                nowPlayingVM.enableRadio(tracks: viewModel.filteredTracks)
            } label: {
                radioButtonLabel
            }
            .mediaDetailActionButtonStyle(role: .secondary)
            #if os(macOS)
            .help("Album Radio - Queue all shuffled, enable sonically similar")
            #endif
        }
    }

    private var radioButtonLabel: some View {
        MediaDetailSurface<EmptyView>.IconActionLabel(systemImage: EnsembleDesign.Icon.radio)
    }

    /// Footer content shown when the track list is loading or empty.
    /// Displayed as the UITableView's tableFooterView so the header stays
    /// in the same position regardless of track count.
    @ViewBuilder
    private var emptyStateFooter: some View {
        if (viewModel.isLoading || !viewModel.hasLoadedTracks) && viewModel.filteredTracks.isEmpty {
            EnsembleStateScaffold(
                kind: .loading,
                title: "Loading songs…",
                presentation: .compactFooter
            )
        } else if isPlaylistPage, viewModel.tracks.isEmpty {
            EnsembleStateScaffold(
                kind: .empty,
                title: "No Songs Yet",
                message: canAddSongsToPlaylist ? "Add songs from any song’s menu with Add to Playlist." : nil,
                iconSystemName: EnsembleDesign.Icon.playlist,
                presentation: .compactFooter
            )
            .accessibilityIdentifier("playlist.detail.empty")
        } else if viewModel.filteredTracks.isEmpty {
            EnsembleStateScaffold(
                kind: .empty,
                title: viewModel.tracks.isEmpty ? "No Songs" : "No Matching Songs",
                presentation: .compactFooter
            )
        }
    }

    private var canAddSongsToPlaylist: Bool {
        if let cloudViewModel {
            return !deps.cloudPlaylistService.isViewOnly(cloudViewModel.playlistID)
        }
        return playlistMenuActions?.addItemsAvailability.isAvailable == true
    }

    /// Keeps track-row actions aligned between UIKit and SwiftUI list paths.
    private var trackInteractionModel: TrackRowInteractionModel {
        TrackRowInteractionModel(
            onStartTrackRadio: { track in
                if let cloud = cloudViewModel {
                    nowPlayingVM.playSharedPlaylist(cloud, action: .trackRadio, track: track)
                } else {
                    nowPlayingVM.startTrackRadio(track)
                }
            },
            onShuffleFromTrack: { track, tracks in
                if let cloud = cloudViewModel {
                    nowPlayingVM.playSharedPlaylist(cloud, action: .shuffleFromTrack, track: track)
                } else {
                    nowPlayingVM.shuffleFromTrack(track, in: tracks, playlistOrigins: viewModel.playlistOrigins)
                }
            },
            onPlayNext: { track in
                if let cloud = cloudViewModel {
                    nowPlayingVM.playSharedPlaylist(cloud, action: .playNext, track: track)
                } else {
                    nowPlayingVM.playNext(track)
                }
            },
            onPlayLast: { track in
                if let cloud = cloudViewModel {
                    nowPlayingVM.playSharedPlaylist(cloud, action: .playLast, track: track)
                } else {
                    nowPlayingVM.playLast(track)
                }
            },
            onAddToLibrary: { track in
                Task { await nowPlayingVM.addTrackToLibrary(track) }
            },
            onAddToPlaylist: { track in
                presentPlaylistPicker(with: [track], title: "Add to Playlist")
            },
            onAddToRecentPlaylist: { track in
                PlaylistActionPresentationHost.addToRecentPlaylist([track], nowPlayingVM: nowPlayingVM)
            },
            onSetRating: { await nowPlayingVM.setTrackRating($1, for: $0) },
            onGoToAlbum: isAlbum ? nil : { track in
                if let destination = NavigationCoordinator.Destination.album(for: track) {
                    navigationCoordinator.routeFromMenu(
                        to: destination,
                        in: navigationCoordinator.selectedTab
                    )
                }
            },
            onGoToArtist: { track in
                if let artistId = track.artistRatingKey {
                    navigationCoordinator.routeFromMenu(
                        to: track.artistName.map {
                            .artistNamed(
                                name: $0,
                                fallbackID: artistId,
                                sourceKey: track.sourceCompositeKey
                            )
                        } ?? .artist(id: artistId, sourceKey: track.sourceCompositeKey),
                        in: navigationCoordinator.selectedTab
                    )
                }
            },
            onGetInfo: { track in
                libraryItemInfoRequest = .track(track)
            },
            onEditMetadata: { track in
                presentTrackMetadataEditor(track)
            },
            onShareEnsembleLink: { track in
                ShareActions.shareEnsembleLink(track, deps: deps)
            },
            onShareLink: { track in
                ShareActions.shareTrackLink(track, deps: deps)
            },
            onShareFile: { track in
                ShareActions.shareTrackFile(track, deps: deps)
            },
            onDeleteTrack: { track in
                trackPendingDeletion = track
                isConfirmingTrackDelete = true
            },
            onToggleHidden: { track in
                track.hiddenToggleAction(deps: deps)?()
            },
            trackRating: { track in
                nowPlayingVM.trackRating(track)
            },
            isTrackHidden: { track in
                track.hiddenIdentity(deps: deps) != nil
            },
            canToggleHidden: { track in
                track.hiddenIdentity(deps: deps) != nil || track.hiddenCandidate(deps: deps) != nil
            },
            canAddToLibrary: { track in
                nowPlayingVM.canAddTrackToLibrary(track)
            },
            canAddToRecentPlaylist: { track in
                PlaylistActionPresentationHost.recentPlaylistTitle(
                    for: [track],
                    nowPlayingVM: nowPlayingVM
                ) != nil
            },
            canRemoveFromPlaylist: { track in
                guard let merged = viewModel as? MergedPlaylistDetailViewModel else { return true }
                return merged.canRemoveTrackFromPlaylist(track)
            },
            recentPlaylistTitle: lastPlaylistQuickTarget?.title,
            recentPlaylistTitleForTrack: { track in
                PlaylistActionPresentationHost.recentPlaylistTitle(
                    for: [track],
                    nowPlayingVM: nowPlayingVM
                )
            },
            mutationCandidates: viewModel.mutationCandidates(for:),
            onSelectMutationSource: { title, tracks, allAction, action in
                sourceMutationAction(
                    title: title,
                    tracks: tracks,
                    allAction: allAction,
                    presenter: sourceActionPresenter,
                    deps: deps,
                    action: action
                )?()
            }
        )
        .withMenuInfo(deps: deps)
    }

    /// The header (artwork and actions) is the table's first row, so it
    /// scrolls with the tracks while the native table keeps cell recycling.
    private var tracksSection: some View {
        TrackListHost(
            tracks: viewModel.filteredTracks,
            rowIDs: cloudViewModel?.filteredRowIDs
                ?? (viewModel as? PlaylistDetailViewModel)?.filteredRowIDs
                ?? (viewModel as? MergedPlaylistDetailViewModel)?.filteredRowIDs,
            configuration: NativeTrackListConfiguration(
                showArtwork: showArtwork,
                showTrackNumbers: showTrackNumbers,
                showAlbumName: !isAlbum,
                groupByDisc: groupByDisc,
                bottomContentInset: TrackListLayoutMetrics.miniPlayerBottomSpacing,
                supplementalMetadataWidth: trackListSupplementalMetadataWidth,
                trackSourceLabels: headerData.trackSourceLabels,
                currentTrackId: currentTrackId,
                currentRowID: cloudViewModel?.playingRow.rowID,
                selectedTrackId: selectedTrackId,
                availabilityGeneration: availabilityGeneration,
                activeDownloadTrackIdentities: activeDownloadTrackIdentities,
                interactionModel: trackInteractionModel,
                rechecksPlaybackOnTap: cloudViewModel != nil
            ),
            tableHeaderContent: AnyView(tableHeaderForTrackList),
            tableHeaderRevision: tableHeaderRevision,
            tableFooterContent: AnyView(VStack(spacing: EnsembleDesign.Spacing.none) {
                emptyStateFooter
                if let additionalFooterContent { additionalFooterContent }
            }),
            tableFooterRevision: tableFooterRevision,
            onRemoveFromPlaylist: playlistTrackRemovalHandler,
            onRowTap: cloudViewModel.map { cloud in
                // The tapped row starts, not the first row holding the same song.
                { track, _, rowID in nowPlayingVM.playSharedPlaylist(cloud, action: .play, track: track, rowID: rowID) }
            }
        ) { track, _ in
            playTrack(track)
        }
    }

    private func playTrack(_ track: Track) {
        if let cloud = cloudViewModel {
            nowPlayingVM.playSharedPlaylist(cloud, action: .play, track: track)
            return
        }
        guard let selection = viewModel.playbackSelection(for: track) else { return }
        nowPlayingVM.play(
            tracks: selection.tracks,
            startingAt: selection.index,
            context: PlaybackStartContext(playlistOrigins: viewModel.playlistOrigins)
        )
    }

    private var tableHeaderTopPadding: CGFloat {
        #if os(iOS)
        return EnsembleScaffold.DetailSurface.headerPadding
        #else
        return EnsembleScaffold.DetailSurface.macWideHeaderTopPadding
        #endif
    }

    private var tableHeaderBottomPadding: CGFloat {
        #if os(iOS)
        return EnsembleScaffold.DetailSurface.headerPadding
        #else
        return EnsembleScaffold.DetailSurface.macWideHeaderBottomPadding
        #endif
    }

    private var tableHeaderRevision: String {
        [
            headerData.title,
            headerData.subtitle ?? "",
            headerData.metadataLine,
            headerData.description ?? "",
            isDescriptionExpanded ? "expanded" : "collapsed",
            headerArtworkLoadKey,
            resolvedHeaderBlurCacheKey ?? "",
            artworkImage.map { String(describing: ObjectIdentifier($0)) } ?? "placeholder",
            playableTracks.isEmpty ? "disabled" : "enabled"
        ].joined(separator: "|")
    }

    private var tableFooterRevision: String {
        [
            viewModel.isLoading ? "loading" : "idle",
            viewModel.hasLoadedTracks ? "loaded" : "unloaded",
            viewModel.tracks.isEmpty ? "empty" : "tracks",
            viewModel.filteredTracks.isEmpty ? "filtered-empty" : "filtered-tracks",
            canAddSongsToPlaylist ? "can-add" : "no-add",
            configuration.footerRevision ?? "none"
        ].joined(separator: "|")
    }

    /// SwiftUI header content embedded as the UITableView's self-sizing first row.
    /// Scrolls with the track list while preserving cell recycling.
    /// The header is structurally identical across all states (loading, empty, populated)
    /// so the genre chips and artwork maintain consistent positioning.
    private var tableHeaderForTrackList: some View {
        MediaDetailSurface<EmptyView>.Header(
            artworkWidth: ArtworkSize.medium.cgSize.width,
            topPadding: tableHeaderTopPadding,
            bottomPadding: tableHeaderBottomPadding,
            topContent: { EmptyView() },
            artwork: {
                headerArtwork
                    .elevation(.resting)
            },
            metadata: { alignment in
                headerMetadata(alignment: alignment)
            },
            compactActions: {
                actionButtons
            },
            wideActions: { availableWidth in
                wideActionButtons(availableWidth: availableWidth)
            }
        )
        #if os(iOS)
        .coordinateSpace(name: TrackListTitleMeasurement.headerSpace)
        #endif
    }

    private func updateTrackListSupplementalMetadataWidth(_ newWidth: CGFloat) {
        if abs(trackListSupplementalMetadataWidth - newWidth) > 1 {
            trackListSupplementalMetadataWidth = newWidth
        }
    }
}

#if os(iOS)
private struct TrackListTitleMeasurement: ViewModifier {
    static let headerSpace = "trackListHeader"
    @Environment(\.collapsingToolbarScrollState) private var state

    func body(content: Content) -> some View {
        if let state {
            content.onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .named(Self.headerSpace)).maxY
            } action: { bottom in
                state.titleBottom = bottom
            }
        } else {
            content
        }
    }
}
#endif

private struct MediaHeaderDescription: View {
    let text: String
    let alignment: HorizontalAlignment
    @Binding var isExpanded: Bool
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0

    private static let collapsedLineLimit = 2

    private var isTruncated: Bool { fullHeight > shownHeight + 1 }

    var body: some View {
        VStack(alignment: alignment, spacing: EnsembleDesign.Spacing.xxs) {
            Text(text)
                .font(EnsembleDesign.Typography.detailDescription)
                .foregroundStyle(EnsembleDesign.Color.secondaryText)
                .multilineTextAlignment(alignment == .center ? .center : .leading)
                .lineLimit(isExpanded ? nil : Self.collapsedLineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { shownHeight = $0 }
                .background(alignment: .top) {
                    Text(text)
                        .font(EnsembleDesign.Typography.detailDescription)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { fullHeight = $0 }
                }
                .contentShape(Rectangle())
                .onTapGesture { if isExpanded || isTruncated { isExpanded.toggle() } }

            if !isExpanded && isTruncated {
                Button("more") { isExpanded = true }
                    .font(EnsembleDesign.Typography.detailDescription.weight(.semibold))
                    .foregroundStyle(EnsembleDesign.Color.accent)
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)
            }
        }
    }
}
