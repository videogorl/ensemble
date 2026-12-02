import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

/// The basic Shared Playlist page: title, share icon and the songs as plain rows. Playback, menus and
/// edits arrive with the full detail model.
struct CloudPlaylistDetailView: View {
    @State private var viewModel: CloudPlaylistDetailViewModel

    init(playlistID: UUID, dependencies: DependencyContainer) {
        _viewModel = State(initialValue: CloudPlaylistDetailViewModel(
            playlistID: playlistID, service: dependencies.cloudPlaylistService
        ))
    }

    var body: some View {
        content
            .navigationTitle(viewModel.title)
            .accessibilityIdentifier("cloudPlaylist.detail")
            .task { await viewModel.appeared() }
            .onChange(of: viewModel.service.playlists) { Task { await viewModel.load() } }
            .onDisappear { viewModel.disappeared() }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.state {
        case .loading:
            EnsembleStateScaffold(kind: .loading, title: "Loading…")
                .accessibilityIdentifier("cloudPlaylist.detail.loading")
        case .failed:
            EnsembleStateScaffold(
                kind: .error, title: "Couldn't Load Playlist",
                message: "This Shared Playlist isn't available right now."
            )
            .accessibilityIdentifier("cloudPlaylist.detail.failed")
        case .loaded:
            List {
                header
                if viewModel.songs.isEmpty {
                    Text("No songs yet")
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .accessibilityIdentifier("cloudPlaylist.detail.empty")
                }
                ForEach(viewModel.songs) { song in
                    VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                        Text(song.title)
                            .font(EnsembleDesign.Typography.rowPrimary)
                            .lineLimit(1)
                            .foregroundColor(EnsembleDesign.Color.primaryText)
                        if let detail = [song.artist, song.album].compactMap({ $0 }).joined(separator: " — ").nilIfEmpty {
                            Text(detail)
                                .font(EnsembleDesign.Typography.rowSecondary)
                                .lineLimit(1)
                                .foregroundColor(EnsembleDesign.Color.secondaryText)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("cloudPlaylist.song.\(song.id)")
                }
            }
            .listStyle(.plain)
            .miniPlayerBottomSpacing()
        }
    }

    private var header: some View {
        HStack(spacing: EnsembleDesign.Spacing.sm) {
            Image(systemName: EnsembleDesign.Icon.sharedPlaylist)
                .accessibilityLabel("Shared Playlist")
            Text(viewModel.title)
                .font(EnsembleDesign.Typography.rowPrimary)
                .accessibilityIdentifier("cloudPlaylist.detail.title")
            Spacer()
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
