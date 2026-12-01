import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Supported detail sources for the StageFlow track panel.
enum StageFlowContentType: Equatable {
    case album(id: String, sourceCompositeKey: String?)
    case albumGroup([Album])
    case playlist(id: String, sourceCompositeKey: String?)
    case mergedPlaylist(playlists: [Playlist])
}

/// Repository-backed track loading for StageFlow panels.
struct StageFlowTrackLoader {
    let libraryRepository: LibraryRepositoryProtocol
    let playlistRepository: PlaylistRepositoryProtocol
    let mergingPreferences: EnsembleMergingPreferences

    /// The tracks, and for a playlist the entries behind them, so playing from the panel can offer to remove one.
    func loadPlayback(for contentType: StageFlowContentType) async throws -> (tracks: [Track], origins: PlaylistQueueOrigins) {
        switch contentType {
        case .album(let id, let sourceCompositeKey):
            guard let sourceCompositeKey,
                  MediaSourceIdentity.parse(sourceCompositeKey) != nil else { return ([], PlaylistQueueOrigins()) }
            let tracks = try await libraryRepository.fetchTracks(
                forAlbum: id,
                sourceCompositeKey: sourceCompositeKey
            )

            let sorted = tracks
                .map { Track(from: $0) }
                .sorted { lhs, rhs in
                    if lhs.discNumber != rhs.discNumber {
                        return lhs.discNumber < rhs.discNumber
                    }
                    if lhs.trackNumber != rhs.trackNumber {
                        return lhs.trackNumber < rhs.trackNumber
                    }
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }
            return (sorted, PlaylistQueueOrigins())

        case .albumGroup(let albums):
            guard let first = albums.first else { return ([], PlaylistQueueOrigins()) }
            let tracks = try await DisplayAlbum(id: first.sourceScopedID, albums: albums).resolvedTracks(
                using: libraryRepository,
                preferences: mergingPreferences
            )
            return (tracks, PlaylistQueueOrigins())

        case .playlist(let id, let sourceCompositeKey):
            guard let playlist = try await playlistRepository.fetchPlaylist(
                ratingKey: id,
                sourceCompositeKey: sourceCompositeKey
            ) else {
                return ([], PlaylistQueueOrigins())
            }

            let cached = Playlist(from: playlist)
            return try await DisplayPlaylist.resolvedTracksWithOrigins(for: [cached], title: cached.title, using: playlistRepository)

        case .mergedPlaylist(let playlists):
            return try await DisplayPlaylist.resolvedTracksWithOrigins(
                for: playlists,
                title: playlists.first?.title ?? "",
                using: playlistRepository
            )
        }
    }
}

/// Scrollable trailing panel that shows the centered StageFlow item's tracks.
struct StageFlowTrackPanel: View {
    let contentType: StageFlowContentType
    let nowPlayingVM: NowPlayingViewModel

    @Environment(DependencyContainer.self) private var deps

    @State private var tracks: [Track] = []
    @State private var playlistOrigins = PlaylistQueueOrigins()
    @State private var isLoading = true
    @State private var error: Error?
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var libraryItemInfoRequest: LibraryItemInfoRequest?
    private var activeDownloadTrackIdentities: Set<String> { deps.offlineDownloadService.activeDownloadTrackIdentities }
    private var availabilityGeneration: UInt64 { deps.trackAvailabilityResolver.availabilityGeneration }
    @State private var currentTrackId: String?
    @State private var recentPlaylistTitle: String?

    var body: some View {
        Group {
            if isLoading {
                EnsembleStateScaffold(kind: .loading, title: "Loading tracks…")
            } else if let error {
                errorState(error)
            } else if tracks.isEmpty {
                emptyState
            } else {
                TrackListHost(
                    tracks: tracks,
                    configuration: NativeTrackListConfiguration(
                        showArtwork: true,
                        showTrackNumbers: true,
                        showAlbumName: false,
                        rowHeight: 58,
                        bottomContentInset: 4,
                        currentTrackId: currentTrackId,
                        availabilityGeneration: availabilityGeneration,
                        activeDownloadTrackIdentities: activeDownloadTrackIdentities,
                        interactionModel: trackInteractionModel
                    )
                ) { _, index in
                    nowPlayingVM.play(tracks: tracks, startingAt: index, context: PlaybackStartContext(playlistOrigins: playlistOrigins))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.leading, EnsembleDesign.Spacing.md)
        .padding(.trailing, EnsembleDesign.Spacing.md)
        .padding(.vertical, EnsembleDesign.Spacing.sm)
        .nowPlayingTrackListObservation(
            nowPlayingVM: nowPlayingVM,
            currentTrackId: $currentTrackId,
            recentPlaylistTitle: $recentPlaylistTitle
        )
        .task(id: contentType) {
            await loadTracks()
        }
        .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: nowPlayingVM)
        .libraryItemInfoPresentation(request: $libraryItemInfoRequest)
    }

    private func errorState(_ error: Error) -> some View {
        EnsembleStateScaffold(
            kind: .error,
            title: "Couldn’t load tracks",
            message: error.localizedDescription
        )
    }

    private var emptyState: some View {
        EnsembleStateScaffold(
            kind: .empty,
            title: "No tracks available",
            message: "This item doesn’t have any cached tracks yet.",
            iconSystemName: EnsembleDesign.Icon.playlist
        )
    }

    private func loadTracks() async {
        isLoading = true
        error = nil

        do {
            let loader = StageFlowTrackLoader(
                libraryRepository: deps.libraryRepository,
                playlistRepository: deps.playlistRepository,
                mergingPreferences: deps.settingsManager.mergingPreferences
            )
            (tracks, playlistOrigins) = try await loader.loadPlayback(for: contentType)
            isLoading = false
        } catch {
            self.error = error
            isLoading = false
        }
    }

    private func presentPlaylistPicker(with tracks: [Track]) {
        playlistActionRequest = PlaylistActionPresentationHost.request(for: tracks)
    }

    private var trackInteractionModel: TrackRowInteractionModel {
        .nowPlayingActions(
            nowPlayingVM: nowPlayingVM,
            deps: deps,
            includeAlbumNavigation: false,
            includeArtistNavigation: false,
            recentPlaylistTitle: recentPlaylistTitle
        ) { tracks in
            presentPlaylistPicker(with: tracks)
        } onGetInfo: { track in
            libraryItemInfoRequest = .track(track)
        }
    }
}
