import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Shared sizing rules for album-focused card grids so the larger artwork stays
/// consistent between shelves and full-screen album browsing surfaces.
public enum AlbumCardLayoutMetrics {
    case compact
    case shelf
    case prominent

    public var artworkSize: ArtworkSize {
        switch self {
        case .compact:
            return .thumbnail
        case .shelf:
            return .card
        case .prominent:
            return .small
        }
    }

    public var gridSpacing: CGFloat {
        switch self {
        case .shelf:
            return EnsembleScaffold.MediaCard.albumShelfSpacing
        case .compact, .prominent:
            return EnsembleScaffold.MediaCard.gridSpacing
        }
    }
    public var rowSpacing: CGFloat { EnsembleScaffold.MediaCard.albumGridRowSpacing }

    public var columnMinimum: CGFloat {
        switch self {
        case .compact:
            return EnsembleScaffold.MediaCard.compactColumnMinimum
        case .shelf:
            return EnsembleScaffold.MediaCard.shelfColumnMinimum
        case .prominent:
            return EnsembleScaffold.MediaCard.prominentColumnMinimum
        }
    }

    public var columnMaximum: CGFloat {
        switch self {
        case .compact:
            return EnsembleScaffold.MediaCard.compactColumnMaximum
        case .shelf:
            return EnsembleScaffold.MediaCard.shelfColumnMaximum
        case .prominent:
            return EnsembleScaffold.MediaCard.prominentColumnMaximum
        }
    }

    public var horizontalScrollHeight: CGFloat {
        artworkSize.cgSize.height + EnsembleScaffold.MediaCard.horizontalScrollMetadataHeight
    }

    public var constrainsToArtworkWidth: Bool {
        self == .shelf
    }

    public var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: columnMinimum, maximum: columnMaximum), spacing: gridSpacing, alignment: .top)]
    }
}

public struct AlbumCard: View {
    let displayAlbum: DisplayAlbum
    let layout: AlbumCardLayoutMetrics
    let allowsDragExport: Bool

    public init(
        album: Album,
        layout: AlbumCardLayoutMetrics = .compact,
        allowsDragExport: Bool = true
    ) {
        self.displayAlbum = .single(album)
        self.layout = layout
        self.allowsDragExport = allowsDragExport
    }

    public init(
        displayAlbum: DisplayAlbum,
        layout: AlbumCardLayoutMetrics = .compact,
        allowsDragExport: Bool = true
    ) {
        self.displayAlbum = displayAlbum
        self.layout = layout
        self.allowsDragExport = allowsDragExport
    }

    public var body: some View {
        let album = displayAlbum.primaryAlbum
        let artworkCornerRadius = ArtworkCornerRadius.square(for: layout.artworkSize)
        let artistLine = album.artistName ?? " "
        let yearLine = displayAlbum.year.map(String.init) ?? " "
        let artworkWidth = layout.artworkSize.cgSize.width

        let cardContent = VStack(alignment: .leading, spacing: EnsembleScaffold.MediaCard.contentSpacing) {
            ArtworkView(
                displayAlbum: displayAlbum,
                size: layout.artworkSize,
                cornerRadius: artworkCornerRadius,
                isResponsive: true
            )
            .mediaNavigationTransitionSource(id: displayAlbum.id)

            VStack(alignment: .leading, spacing: EnsembleScaffold.MediaCard.textSpacing) {
                Text(album.title)
                    .font(EnsembleDesign.Typography.cardTitle)
                    .lineLimit(2)
                    .foregroundColor(EnsembleDesign.Color.primaryText)

                if let artist = album.artistName {
                    Text(artist)
                        .font(EnsembleDesign.Typography.cardSubtitle)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1)
                } else {
                    Text(artistLine)
                        .font(EnsembleDesign.Typography.cardSubtitle)
                        .foregroundColor(.clear)
                        .lineLimit(1)
                }

                if let year = displayAlbum.year {
                    Text(String(year))
                        .font(EnsembleDesign.Typography.cardMetadata)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1)
                } else {
                    Text(yearLine)
                        .font(EnsembleDesign.Typography.cardMetadata)
                        .foregroundColor(.clear)
                        .lineLimit(1)
                }
            }
            .frame(height: EnsembleScaffold.MediaCard.metadataTextHeight, alignment: .topLeading)
        }
        .multilineTextAlignment(.leading)

        Group {
            if layout.constrainsToArtworkWidth {
                cardContent
                    .frame(width: artworkWidth, alignment: .topLeading)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            } else {
                cardContent
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        #if !os(tvOS)
        .if(allowsDragExport) { view in
            view.onDrag {
                MediaDragExportPolicy.itemProvider(for: MediaDragPayload.album(album))
            }
        }
        #endif
    }

}

// MARK: - Album Grid

struct AlbumGridBoundsKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct TracksAlbumGridPositionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var tracksAlbumGridPosition: Bool {
        get { self[TracksAlbumGridPositionKey.self] }
        set { self[TracksAlbumGridPositionKey.self] = newValue }
    }
}

public struct AlbumGrid: View {
    let albums: [DisplayAlbum]
    let sections: [LibraryViewModel.AlbumSection]?
    let rawAlbums: [Album]?
    let nowPlayingVM: NowPlayingViewModel
    let navigationCoordinator: NavigationCoordinator
    let onAlbumTap: ((DisplayAlbum) -> Void)?
    let layout: AlbumCardLayoutMetrics
    let horizontalPadding: CGFloat
    let includesHidden: Bool

    @Environment(\.tracksAlbumGridPosition) private var tracksPosition
    @Environment(DependencyContainer.self) private var deps
    private var settingsManager: SettingsManager { deps.settingsManager }
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var libraryItemInfoRequest: LibraryItemInfoRequest?
    @State private var metadataEditorRequest: ContextMenuMetadataEditorRequest?
    @State private var pendingAlbumDeletion: Album?

    public init(
        albums: [DisplayAlbum],
        sections: [LibraryViewModel.AlbumSection]? = nil,
        nowPlayingVM: NowPlayingViewModel,
        navigationCoordinator: NavigationCoordinator,
        layout: AlbumCardLayoutMetrics = .prominent,
        horizontalPadding: CGFloat = TrackListLayoutMetrics.rowHorizontalPadding,
        includesHidden: Bool = false,
        onAlbumTap: ((DisplayAlbum) -> Void)? = nil
    ) {
        self.albums = albums
        self.sections = sections
        self.rawAlbums = nil
        self.nowPlayingVM = nowPlayingVM
        self.navigationCoordinator = navigationCoordinator
        self.layout = layout
        self.horizontalPadding = horizontalPadding
        self.includesHidden = includesHidden
        self.onAlbumTap = onAlbumTap
    }

    public init(
        albums: [Album],
        nowPlayingVM: NowPlayingViewModel,
        navigationCoordinator: NavigationCoordinator,
        layout: AlbumCardLayoutMetrics = .prominent,
        horizontalPadding: CGFloat = TrackListLayoutMetrics.rowHorizontalPadding,
        includesHidden: Bool = false,
        onAlbumTap: ((DisplayAlbum) -> Void)? = nil
    ) {
        self.albums = []
        self.sections = nil
        self.rawAlbums = albums
        self.nowPlayingVM = nowPlayingVM
        self.navigationCoordinator = navigationCoordinator
        self.layout = layout
        self.horizontalPadding = horizontalPadding
        self.includesHidden = includesHidden
        self.onAlbumTap = onAlbumTap
    }

    private var displayedAlbums: [DisplayAlbum] {
        rawAlbums.map { DisplayAlbum.group($0, preferences: settingsManager.mergingPreferences) } ?? albums
    }

    public var body: some View {
        LazyVGrid(
            columns: layout.gridColumns,
            spacing: sections == nil ? layout.rowSpacing : EnsembleDesign.Spacing.none
        ) {
            if let sections {
                ForEach(sections) { section in
                    Section {
                        cards(section.albums)
                    } header: {
                        EnsembleBrowseSectionHeader(section.letter)
                            .padding(.horizontal, -horizontalPadding)
                            .padding(.bottom, -layout.rowSpacing)
                            .id(section.letter)
                    }
                }
            } else {
                cards(displayedAlbums)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: nowPlayingVM)
        .libraryItemInfoPresentation(request: $libraryItemInfoRequest)
        .metadataEditorSheet(request: $metadataEditorRequest)
        .modifier(
            AlbumDeletionConfirmationModifier(album: $pendingAlbumDeletion) { album in
                Task {
                    await deleteAlbum(album)
                }
            }
        )
    }

    private func cards(_ albums: [DisplayAlbum]) -> some View {
        ForEach(albums) { displayAlbum in
            Group {
                if let onAlbumTap {
                    Button {
                        onAlbumTap(displayAlbum)
                    } label: {
                        AlbumCard(displayAlbum: displayAlbum, layout: layout)
                    }
                } else {
                    navigationCoordinator.routeLink(
                        to: .albumDetail(displayAlbum, includesHidden: includesHidden)
                    ) {
                        AlbumCard(displayAlbum: displayAlbum, layout: layout)
                    }
                }
            }
            .buttonStyle(.plain)
            .contextMenu {
                albumContextMenu(for: displayAlbum)
            }
            .if(tracksPosition) { card in
                card.id(displayAlbum.id)
                    .anchorPreference(key: AlbumGridBoundsKey.self, value: .bounds) {
                        [displayAlbum.id: $0]
                    }
            }
            .padding(.top, sections == nil ? EnsembleDesign.Spacing.none : layout.rowSpacing)
        }
    }

    @ViewBuilder
    private func albumContextMenu(for displayAlbum: DisplayAlbum) -> some View {
        let album = displayAlbum.primaryAlbum
        AlbumActionsContextMenu(
            album: album,
            sourceAlbums: displayAlbum.albums,
            nowPlayingVM: nowPlayingVM,
            presentPlaylistPicker: { tracks, title in
                playlistActionRequest = PlaylistActionPresentationHost.request(for: tracks, title: title)
            },
            onGetInfo: {
                libraryItemInfoRequest = .album(album)
            },
            onEditMetadata: { selectedAlbum in
                presentAlbumMetadataEditor(selectedAlbum)
            },
            onDelete: { selectedAlbum in
                pendingAlbumDeletion = selectedAlbum
            },
            customPinAction: { isPinned in
                if isPinned {
                    deps.pinManager.unpinAll(identities: Set(displayAlbum.albums.map(\.sourceScopedID)))
                } else {
                    deps.pinManager.pinAll(items: displayAlbum.albums.map { album in
                        (id: album.id, sourceKey: album.sourceCompositeKey ?? "", type: .album, title: displayAlbum.title)
                    })
                }
            },
            customIsPinned: {
                displayAlbum.albums.allSatisfy {
                    deps.pinManager.isPinned(id: $0.id, sourceKey: $0.sourceCompositeKey ?? "")
                }
            },
            includesHidden: includesHidden
        )
    }

    private func presentAlbumMetadataEditor(_ album: Album) {
        metadataEditorRequest = ContextMenuMetadataEditorRequest(
            kind: .album,
            currentTitle: album.title
        ) { newTitle in
            do {
                let toast = try await deps.metadataMutationService.editAlbum(album, title: newTitle)
                await MainActor.run {
                    deps.toastCenter.show(toast)
                }
            } catch {
                await MainActor.run {
                    deps.toastCenter.show(
                        deps.metadataMutationService.editFailureToast(
                            noun: "Album",
                            itemID: album.sourceScopedID,
                            error: error,
                            scope: .album
                        )
                    )
                }
                throw error
            }
        }
    }

    private func deleteAlbum(_ album: Album) async {
        do {
            let toast = try await deps.metadataMutationService.deleteAlbum(album)
            await MainActor.run {
                deps.toastCenter.show(toast)
                pendingAlbumDeletion = nil
            }
        } catch {
            await MainActor.run {
                deps.toastCenter.show(
                    deps.metadataMutationService.deleteFailureToast(
                        noun: "Album",
                        itemID: album.sourceScopedID,
                        error: error,
                        scope: .album
                    )
                )
                pendingAlbumDeletion = nil
            }
        }
    }
}

private struct AlbumDeletionConfirmationModifier: ViewModifier {
    @Binding var album: Album?
    let delete: (Album) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.0, macOS 27.0, watchOS 27.0, *) {
            content.confirmationDialog(
                "Delete Album?",
                item: $album,
                titleVisibility: .visible
            ) { album in
                Button("Delete Album", role: .destructive) {
                    delete(album)
                }
                Button("Cancel", role: .cancel) {}
            } message: { album in
                deletionMessage(for: album)
            }
        } else {
            content.confirmationDialog(
                "Delete Album?",
                isPresented: Binding(
                    get: { album != nil },
                    set: { if !$0 { album = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let album {
                    Button("Delete Album", role: .destructive) {
                        delete(album)
                    }
                }
                Button("Cancel", role: .cancel) {
                    album = nil
                }
            } message: {
                if let album {
                    deletionMessage(for: album)
                }
            }
        }
    }

    private func deletionMessage(for album: Album) -> Text {
        Text("This permanently deletes \"\(album.title)\" from the Plex server and removes its local cache.")
    }
}
