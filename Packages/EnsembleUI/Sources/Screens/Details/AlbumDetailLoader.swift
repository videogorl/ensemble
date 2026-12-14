import EnsembleCore
import SwiftUI

struct AlbumDetailLoader: View {
    let albumId: String
    let albumSourceKey: String?
    let selectedTrackId: String?
    let nowPlayingVM: NowPlayingViewModel
    let exactSource: Bool
    @State private var displayAlbum: DisplayAlbum?
    @State private var initialTracks: [Track]?
    @State private var isLoading = true
    @State private var error: Error?
    
    @Environment(DependencyContainer.self) private var deps

    init(
        albumId: String,
        albumSourceKey: String? = nil,
        selectedTrackId: String? = nil,
        nowPlayingVM: NowPlayingViewModel,
        exactSource: Bool = false
    ) {
        self.albumId = albumId
        self.albumSourceKey = albumSourceKey
        self.selectedTrackId = selectedTrackId
        self.nowPlayingVM = nowPlayingVM
        self.exactSource = exactSource
    }
    
    var body: some View {
        Group {
            if let displayAlbum {
                AlbumDetailView(
                    displayAlbum: displayAlbum,
                    nowPlayingVM: nowPlayingVM, dependencies: deps,
                    initialTracks: initialTracks,
                    selectedTrackId: selectedTrackId,
                    exactSource: exactSource
                )
            } else if isLoading {
                MediaDetailSurface<EmptyView>.LoadingState(title: "Loading album…")
            } else if let error = error {
                EnsembleStateScaffold(
                    kind: .error,
                    title: "Failed to load album",
                    message: error.localizedDescription
                )
            } else {
                EnsembleStateScaffold(kind: .empty, title: "Album not found")
            }
        }
        .task {
            await loadAlbum()
        }
    }
    
    @MainActor
    private func loadAlbum() async {
        EnsembleLogger.debug("💿 AlbumDetailLoader: loading album \(albumId)")
        do {
            async let albumFetch = deps.libraryRepository.fetchAlbum(
                ratingKey: albumId,
                sourceCompositeKey: albumSourceKey
            )
            async let trackFetch = loadCachedTracks(albumId: albumId, sourceKey: albumSourceKey)

            guard let cdAlbum = try await albumFetch else {
                finishLoading(displayAlbum: nil, initialTracks: nil, error: nil)
                EnsembleLogger.debug("💿 AlbumDetailLoader: finished loading album \(albumId)")
                return
            }

            let loadedAlbum = Album(from: cdAlbum)
            let loadedTracks = await trackFetch
            guard let displayAlbum = await resolveDisplayAlbum(containing: loadedAlbum) else {
                finishLoading(displayAlbum: nil, initialTracks: nil, error: nil)
                EnsembleLogger.debug("💿 AlbumDetailLoader: album \(albumId) is not visible")
                return
            }
            finishLoading(
                displayAlbum: displayAlbum,
                initialTracks: displayAlbum.isMerged ? nil : loadedTracks,
                error: nil
            )
        } catch {
            finishLoading(displayAlbum: nil, initialTracks: nil, error: error)
        }
        EnsembleLogger.debug("💿 AlbumDetailLoader: finished loading album \(albumId)")
    }

    private func resolveDisplayAlbum(containing album: Album) async -> DisplayAlbum? {
        if exactSource {
            return .single(album)
        }
        let initialPreferences = deps.settingsManager.mergingPreferences
        let candidateAlbums: [Album]
        if initialPreferences.isEnabled, initialPreferences.mergeAlbums,
            let fetched = try? await deps.libraryRepository.fetchAlbums()
        {
            candidateAlbums = fetched.map(Album.init(from:))
        } else {
            candidateAlbums = [album]
        }
        let preferences = deps.settingsManager.mergingPreferences
        let sourceConfiguration = deps.accountManager.sourceConfigurationSnapshot
        let activeSourceFilter =
            sourceConfiguration.hasAnySources || !sourceConfiguration.isAuthoritative
            ? sourceConfiguration
            : nil
        let hiddenSourceKeys = deps.libraryVisibilityStore.effectiveHiddenSourceCompositeKeys(
            enabledSourceCompositeKeys: sourceConfiguration.enabledSourceKeys
        )
        return DisplayAlbum.displayedGroup(
            for: album,
            among: candidateAlbums,
            hiddenSourceCompositeKeys: hiddenSourceKeys,
            sourceConfiguration: activeSourceFilter,
            hiddenMedia: deps.hiddenMediaStore.snapshot,
            preferences: preferences
        )
    }

    private func loadCachedTracks(albumId: String, sourceKey: String?) async -> [Track]? {
        guard let sourceKey,
              MediaSourceIdentity.parse(sourceKey) != nil else { return nil }
        do {
            let cachedTracks = try await deps.libraryRepository
                .fetchTracks(forAlbum: albumId, sourceCompositeKey: sourceKey)
                .map { Track(from: $0) }
            return cachedTracks.isEmpty ? nil : cachedTracks
        } catch {
            EnsembleLogger.debug("💿 AlbumDetailLoader: cached track load failed for \(albumId): \(error.localizedDescription)")
        }

        return nil
    }

    @MainActor
    private func finishLoading(displayAlbum: DisplayAlbum?, initialTracks: [Track]?, error: Error?) {
        guard !Task.isCancelled else { return }

        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true

        withTransaction(transaction) {
            self.initialTracks = initialTracks
            self.displayAlbum = displayAlbum
            self.error = error
            self.isLoading = false
        }
    }
}
