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
    @State private var renaming: CloudPlaylistService.EditTarget?
    @State private var deleting: CloudPlaylistService.EditTarget?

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
            .sharedPlaylistEditing(renaming: $renaming, deleting: $deleting)
            .onChange(of: nowPlayingVM.queueProjection.queue, initial: true) { _, _ in updatePlayingRow() }
            .onChange(of: nowPlayingVM.queueProjection.currentQueueIndex) { _, _ in updatePlayingRow() }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.state == .failed {
            EnsembleStateScaffold(
                kind: .error, title: "Couldn't Load Playlist",
                message: "This Shared Playlist isn't available right now."
            )
            .accessibilityIdentifier("cloudPlaylist.detail.failed")
        } else {
            let service = viewModel.service
            let target = service.editTarget(id: viewModel.playlistID).flatMap {
                $0.generation == viewModel.generation ? $0 : nil
            }
            MediaDetailView(
                viewModel: viewModel,
                nowPlayingVM: nowPlayingVM,
                headerData: MediaHeaderData(
                    title: viewModel.title,
                    metadataLine: metadataLine,
                    artworkPath: nil,
                    sourceKey: nil,
                    titleIdentifier: "cloudPlaylist.detail.title"
                ),
                navigationTitle: viewModel.title,
                configuration: DetailConfiguration(
                    menu: .cloud(CloudDetailMenuActions(
                        onPlayNext: { nowPlayingVM.playSharedPlaylist(viewModel, action: .playNext) },
                        onPlayLast: { nowPlayingVM.playSharedPlaylist(viewModel, action: .playLast) },
                        onRename: { renaming = target },
                        onDelete: { deleting = target },
                        editBlockedReason: service.editBlockedReason(forPlaylist: viewModel.playlistID)
                            ?? (target == nil ? "This Shared Playlist is unavailable." : nil)
                    ))
                )
            )
        }
    }

    private func updatePlayingRow() {
        let queue = nowPlayingVM.queueProjection
        viewModel.playingRow.queueChanged(queue.queue, currentIndex: queue.currentQueueIndex)
    }

    private var metadataLine: String {
        let count = viewModel.tracks.count
        return "Shared Playlist · \(count) \(count == 1 ? "song" : "songs") · \(viewModel.totalDuration)"
    }
}
