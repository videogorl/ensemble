import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

public struct NowPlayingQueueMenuItems: View {
    private let viewModel: NowPlayingViewModel
    private let queueProjection: NowPlayingQueueProjection
    private let showsClear: Bool
    @Binding private var playlistRequest: PlaylistActionPresentationRequest?
    @Environment(DependencyContainer.self) private var deps

    public init(
        viewModel: NowPlayingViewModel,
        showsClear: Bool = true,
        playlistRequest: Binding<PlaylistActionPresentationRequest?>
    ) {
        self.viewModel = viewModel
        self.queueProjection = viewModel.queueProjection
        self.showsClear = showsClear
        self._playlistRequest = playlistRequest
    }

    public var body: some View {
        Button(action: saveQueueAsPlaylist) {
            Label("Save Queue as Playlist", systemImage: EnsembleDesign.Icon.saveQueue)
        }
        if showsClear {
            Button(role: .destructive) {
                viewModel.clearQueue()
            } label: {
                Label("Clear Queue", systemImage: EnsembleDesign.Icon.clearQueue)
            }
            .disabled(!hasUpcomingItems)
            .accessibilityIdentifier("nowPlaying.queue.clear")
        }
    }

    private var hasUpcomingItems: Bool {
        queueProjection.queue.count > queueProjection.currentQueueIndex + 1
    }

    private func saveQueueAsPlaylist() {
        let tracks = viewModel.queueSnapshotForPlaylistSave()
        guard !tracks.isEmpty else {
            deps.toastCenter.show(
                ToastPayload(
                    style: .warning,
                    iconSystemName: EnsembleDesign.Icon.error,
                    title: "No tracks available",
                    message: "Try again in a moment.",
                    dedupeKey: "playlist-picker-empty-Save Queue as Playlist"
                )
            )
            return
        }
        playlistRequest = PlaylistActionPresentationHost.request(
            for: tracks,
            title: "Save Queue as Playlist",
            createsPlaylistAcrossSources: true
        )
    }
}
