import EnsembleCloud
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

/// A Shared Playlist's page: the shared track page with Play, Shuffle and a menu of Play Next and Play Last.
/// Rows show the copy this device plays; a song none of its sources has stays dimmed and says why when tapped.
struct CloudPlaylistDetailView: View {
    @State private var viewModel: CloudPlaylistDetailViewModel
    let nowPlayingVM: NowPlayingViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var detailsTarget: PlaylistDetailsTarget?
    @State private var deleting: SharedPlaylistActionTarget?
    @State private var leaving: SharedPlaylistActionTarget?
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var itemsEdit: ItemsEdit?
    @State private var isRetrying = false
    @Environment(DependencyContainer.self) private var deps

    private struct ItemsEdit {
        let target: SharedPlaylistActionTarget
        let original: [PlaylistItem]
        var items: [PlaylistItem]
    }

    init(playlistID: CloudPlaylistID, nowPlayingVM: NowPlayingViewModel, dependencies: DependencyContainer) {
        _viewModel = State(initialValue: CloudPlaylistDetailViewModel(
            playlistID: playlistID,
            service: dependencies.cloudPlaylistService,
            context: dependencies.cloudPlaylistResolverContext,
            accountManager: dependencies.accountManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            settingsManager: dependencies.settingsManager,
            availabilityResolver: dependencies.trackAvailabilityResolver,
            libraryChanges: dependencies.libraryChanges
        ))
        self.nowPlayingVM = nowPlayingVM
    }

    var body: some View {
        content
            .accessibilityIdentifier("cloudPlaylist.detail")
            .task { await viewModel.appeared() }
            .onChange(of: viewModel.service.revision) { viewModel.savedCopyChanged() }
            // Apple Music authorization changes in Settings, which backgrounds the app.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { viewModel.savedCopyChanged() }
            }
            .onDisappear { viewModel.disappeared() }
            .sharedPlaylistEditing(deleting: $deleting, leaving: $leaving)
            .playlistDetailsEditing($detailsTarget)
            .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: nowPlayingVM)
            .onChange(of: nowPlayingVM.queueProjection.queue, initial: true) { _, _ in updatePlayingRow() }
            .onChange(of: nowPlayingVM.queueProjection.currentQueueIndex) { _, _ in updatePlayingRow() }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.state == .failed {
            EnsembleStateScaffold(
                kind: .error, title: "Couldn’t Load Playlist",
                message: viewModel.service.unreadableReason
                    ?? "It isn’t saved on this device yet, or it is no longer shared with you."
            ) {
                Button {
                    isRetrying = true
                    Task {
                        await viewModel.retry()
                        isRetrying = false
                    }
                } label: {
                    if isRetrying {
                        ProgressView()
                    } else {
                        EnsembleStateActionLabel("Retry", systemImage: EnsembleDesign.Icon.retry)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isRetrying)
                .accessibilityIdentifier("cloudPlaylist.detail.retry")
            }
            .accessibilityIdentifier("cloudPlaylist.detail.failed")
        } else if let itemsEdit {
            PlaylistItemsEditor(
                title: viewModel.title,
                items: Binding(get: { itemsEdit.items }, set: { self.itemsEdit?.items = $0 }),
                isSaving: false, onSave: saveEdits, onCancel: { self.itemsEdit = nil }
            )
        } else {
            let service = viewModel.service
            let target = SharedPlaylistActionTarget(id: viewModel.playlistID, service: service).flatMap {
                $0.generation == viewModel.generation ? $0 : nil
            }
            MediaDetailView(
                viewModel: viewModel,
                nowPlayingVM: nowPlayingVM,
                headerData: MediaHeaderData(
                    title: viewModel.title,
                    metadataLine: MediaHeaderData.playlistMetadataLine(
                        kind: target?.summary.sharingLine ?? "Shared Playlist",
                        songCount: viewModel.tracks.count,
                        duration: viewModel.totalDuration
                    ),
                    description: target?.summary.summary,
                    artworkPath: nil,
                    sourceKey: nil,
                    titleIdentifier: "cloudPlaylist.detail.title"
                ),
                navigationTitle: viewModel.title,
                configuration: DetailConfiguration(
                    menu: .cloud(CloudDetailMenuActions(
                        pinID: viewModel.playlistID.playlistRowID,
                            rating: MediaRatingControl(
                                playlists: [
                                    Playlist(
                                        id: viewModel.playlistID.playlistRowID, key: Playlist.cloudPlaylistKey,
                                        title: viewModel.title
                                    )
                                ],
                                deps: deps
                            ),
                        onPlayNext: { nowPlayingVM.playSharedPlaylist(viewModel, action: .playNext) },
                        onPlayLast: { nowPlayingVM.playSharedPlaylist(viewModel, action: .playLast) },
                        onAddToPlaylist: {
                            let row = Playlist(
                                id: viewModel.playlistID.playlistRowID, key: Playlist.cloudPlaylistKey, title: viewModel.title
                            )
                            Task { playlistActionRequest = await PlaylistActionPresentationHost.request(copyingShared: row, deps: deps) }
                        },
                            edit: target.flatMap { target -> MusicItemActionAvailability? in
                                guard target.summary.access != .view else { return nil }
                                return target.editBlockedReason.map { .unavailable(reason: $0) } ?? .available
                            },
                            onEdit: {
                                if let target {
                                    itemsEdit = ItemsEdit(
                                        target: target, original: viewModel.items, items: viewModel.items)
                                }
                            },
                        editing: target.map {
                            SharedPlaylistEditButtons(
                                target: $0, identifierPrefix: "cloudPlaylist.detail.menu",
                                    editingDetails: $detailsTarget, deleting: $deleting, leaving: $leaving
                            )
                        }
                    )),
                    menuInfo: MediaMenuInfoSections(
                        sourceKeys: viewModel.tracks.map(\.sourceCompositeKey),
                        stats: .collection(songs: viewModel.tracks, allCopies: viewModel.tracks, countsPlays: false)
                    )
                )
            )
        }
    }

    private func saveEdits() {
        guard let itemsEdit else { return }
        self.itemsEdit = nil
        let kept = Set(itemsEdit.items.map(\.id))
        let target = itemsEdit.target
        Task {
            _ = await deps.mutationCoordinator.saveCloudPlaylistEdits(
                id: target.id, title: target.title,
                removing: itemsEdit.original.map(\.id).filter { !kept.contains($0) },
                order: itemsEdit.items.map(\.id), service: deps.cloudPlaylistService, generation: target.generation
            )
        }
    }

    private func updatePlayingRow() {
        let queue = nowPlayingVM.queueProjection
        viewModel.playingRow.queueChanged(queue.queue, currentIndex: queue.currentQueueIndex)
    }
}

extension CloudPlaylistSummary {
    var sharingLine: String? {
        id.isOwned ? ownerSharingText : ownerName.map { "Shared by \($0)" }
    }
}
