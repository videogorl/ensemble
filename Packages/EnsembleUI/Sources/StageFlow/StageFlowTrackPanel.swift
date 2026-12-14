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
    var visibleCatalogPool: VisibleCatalogPool? = nil
    var canPlay: (@Sendable (Track) -> Bool)? = nil

    /// The tracks, and for a playlist the entries behind them, so playing from the panel can offer to remove one.
    @MainActor
    func loadPlayback(for contentType: StageFlowContentType) async throws -> (
        tracks: [Track], sourceTracks: [Track], origins: PlaylistQueueOrigins
    ) {
        switch contentType {
        case .album(let id, let sourceCompositeKey):
            guard let sourceCompositeKey,
                MediaSourceIdentity.parse(sourceCompositeKey) != nil
            else { return ([], [], PlaylistQueueOrigins()) }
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
            let visible = visibleCatalogPool?.filterTracks(sorted) ?? sorted
            return (visible, visible, PlaylistQueueOrigins())

        case .albumGroup(let albums):
            guard let first = albums.first else { return ([], [], PlaylistQueueOrigins()) }
            let candidateAlbums = visibleCatalogPool?.filterAlbums(albums) ?? albums
            var rawTracks: [Track] = []
            var lastError: Error?
            for album in candidateAlbums {
                do {
                    rawTracks.append(contentsOf: try await album.resolvedTracks(using: libraryRepository))
                } catch {
                    lastError = error
                }
            }
            if rawTracks.isEmpty, let lastError { throw lastError }
            let visible = visibleCatalogPool?.filterTracks(rawTracks) ?? rawTracks
            let projected = MergingProjection.albumTracks(visible, preferences: mergingPreferences, canPlay: canPlay)
            return (projected, visible, PlaylistQueueOrigins())

        case .playlist(let id, let sourceCompositeKey):
            guard let playlist = try await playlistRepository.fetchPlaylist(
                ratingKey: id,
                sourceCompositeKey: sourceCompositeKey
            ) else {
                return ([], [], PlaylistQueueOrigins())
            }

            let resolved = DisplayPlaylist.resolvedTracksWithOrigins(from: [playlist], title: playlist.title)
            let visible = visibleCatalogPool?.filterPlaylistTracks(resolved.tracks) ?? resolved.tracks
            return (visible, visible, resolved.origins)

        case .mergedPlaylist(let playlists):
            let resolved = try await DisplayPlaylist.resolvedTracksWithOrigins(
                for: playlists,
                title: playlists.first?.title ?? "",
                using: playlistRepository
            )
            let visible = visibleCatalogPool?.filterPlaylistTracks(resolved.tracks) ?? resolved.tracks
            return (visible, visible, resolved.origins)
        }
    }
}

/// Scrollable trailing panel that shows the centered StageFlow item's tracks.
struct StageFlowTrackPanel: View {
    let contentType: StageFlowContentType
    let nowPlayingVM: NowPlayingViewModel

    @Environment(DependencyContainer.self) private var deps

    private struct LoadIdentity: Equatable {
        let contentType: StageFlowContentType
        let availabilityGeneration: UInt64
    }

    @State private var tracks: [Track] = []
    @State private var sourceTracks: [Track] = []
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
        .task(id: loadIdentity) {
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

    private var loadIdentity: LoadIdentity {
        let generation: UInt64
        if case .albumGroup = contentType {
            generation = availabilityGeneration
        } else {
            generation = 0
        }
        return LoadIdentity(contentType: contentType, availabilityGeneration: generation)
    }

    private func loadTracks() async {
        isLoading = true
        error = nil

        do {
            let playability = deps.trackAvailabilityResolver.makePlayabilitySnapshot()
            let loader = StageFlowTrackLoader(
                libraryRepository: deps.libraryRepository,
                playlistRepository: deps.playlistRepository,
                mergingPreferences: deps.settingsManager.mergingPreferences,
                visibleCatalogPool: deps.visibleCatalogPool,
                canPlay: playability.canPlay
            )
            let result = try await loader.loadPlayback(for: contentType)
            guard !Task.isCancelled else { return }
            tracks = result.tracks
            sourceTracks = result.sourceTracks
            playlistOrigins = result.origins
            isLoading = false
        } catch {
            guard !Task.isCancelled else { return }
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
            recentPlaylistTitle: recentPlaylistTitle,
            playlistOrigins: playlistOrigins,
            mutationCandidates: { track in
                guard case .albumGroup = contentType else { return [track] }
                return MergingProjection.mutationCandidates(
                    for: track,
                    in: sourceTracks,
                    preferences: deps.settingsManager.mergingPreferences
                )
            }
        ) { tracks in
            presentPlaylistPicker(with: tracks)
        } onGetInfo: { track in
            libraryItemInfoRequest = .track(track)
        }
    }
}
