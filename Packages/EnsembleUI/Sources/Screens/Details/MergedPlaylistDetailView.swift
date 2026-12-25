import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Detail view for a merged playlist — shows interleaved tracks from all constituent
/// playlists across sources, with source chips and exact-source mutation flows.
public struct MergedPlaylistDetailView: View {
    @State private var viewModel: MergedPlaylistDetailViewModel
    let nowPlayingVM: NowPlayingViewModel
    private let displayPlaylist: DisplayPlaylist

    @State private var detailsTarget: PlaylistDetailsTarget?
    @State private var showDeleteConfirmation = false
    @State private var deleteTarget: Playlist?
    @State private var editTarget: Playlist?
    @Environment(DependencyContainer.self) private var deps
    @Environment(MediaSourceActionPresenter.self) private var sourceActionPresenter

    public init(displayPlaylist: DisplayPlaylist, nowPlayingVM: NowPlayingViewModel, dependencies: DependencyContainer) {
        self._viewModel = State(initialValue: MergedPlaylistDetailViewModel(
            displayPlaylist: displayPlaylist,
            playlistRepository: dependencies.playlistRepository,
            syncCoordinator: dependencies.syncCoordinator,
            mutationCoordinator: dependencies.mutationCoordinator,
                accountManager: dependencies.accountManager,
                visibilityStore: dependencies.libraryVisibilityStore,
                hiddenMediaStore: dependencies.hiddenMediaStore,
            libraryChanges: dependencies.libraryChanges
        ))
        self.nowPlayingVM = nowPlayingVM
        self.displayPlaylist = displayPlaylist
    }

    public var body: some View {
        let playlists = viewModel.displayPlaylist.playlists
        let downloadAvailabilities = playlists.map { playlist in
            playlist.actionAvailability(for: .download)
        }
        let downloadState = deps.offlineDownloadService.batchState(for: playlists)
        MediaDetailView(
            viewModel: viewModel,
            nowPlayingVM: nowPlayingVM,
            headerData: headerData,
            navigationTitle: viewModel.displayPlaylist.title,
            configuration: DetailConfiguration(
                mediaType: .playlist,
                menu: .playlist(
                    PlaylistDetailMenuActions(
                        rating: MediaRatingControl(playlists: playlists, deps: deps),
                        favoriteAvailability: .combined(
                            playlists.map { $0.actionAvailability(for: .favorite) }
                        ),
                        isFavorite: isFavorite,
                        downloadAvailability: resolvedMergedDownloadMenuAvailability(
                            isAnyDownloaded: downloadState.enabledCount > 0,
                            sourceAvailabilities: downloadAvailabilities
                        ),
                        isDownloaded: downloadState.isEnabled,
                        renameAvailability: .combined(
                            playlists.map { $0.actionAvailability(for: .rename) }
                        ),
                        addItemsAvailability: .combined(
                            playlists.map { $0.actionAvailability(for: .addItems) }
                        ),
                        editAvailability: .combined(
                            playlists.map { viewModel.editAvailability(for: $0) }
                        ),
                        deleteAvailability: .combined(
                            playlists.map { $0.actionAvailability(for: .delete) }
                        ),
                        onToggleFavorite: {
                            setFavorite(!isFavorite)
                        },
                        onFavorite: {
                            guard !isFavorite else { return }
                            setFavorite(true)
                        },
                        onToggleDownload: {
                            Task {
                                await deps.offlineDownloadService.toggleDownloads(for: playlists)
                            }
                        },
                        onRename: {
                            sourceMutationAction(
                                title: "Edit Details",
                                items: viewModel.displayPlaylist.editablePlaylists,
                                id: \.sourceScopedID,
                                itemTitle: \.title,
                                sourceKey: \.sourceCompositeKey,
                                presenter: sourceActionPresenter,
                                deps: deps
                            ) { playlist in
                                detailsTarget = .source(playlist)
                            }?()
                        },
                        onEdit: {
                            sourceMutationAction(
                                title: "Edit Playlist",
                                items: playlists.filter { viewModel.editAvailability(for: $0).isAvailable },
                                id: \.sourceScopedID,
                                itemTitle: \.title,
                                sourceKey: \.sourceCompositeKey,
                                presenter: sourceActionPresenter,
                                deps: deps
                            ) { playlist in
                                editTarget = playlist
                            }?()
                        },
                        onDelete: {
                            sourceMutationAction(
                                title: "Delete Playlist",
                                items: viewModel.displayPlaylist.deletablePlaylists,
                                id: \.sourceScopedID,
                                itemTitle: \.title,
                                sourceKey: \.sourceCompositeKey,
                                presenter: sourceActionPresenter,
                                deps: deps
                            ) { playlist in
                                deleteTarget = playlist
                                showDeleteConfirmation = true
                            }?()
                        },
                        onPlayNext: {
                            nowPlayingVM.playNext(viewModel.filteredTracks, playlistOrigins: viewModel.playlistOrigins)
                        },
                        onPlayLast: {
                            nowPlayingVM.playLast(viewModel.filteredTracks, playlistOrigins: viewModel.playlistOrigins)
                        }
                    )
                ),
                hiddenCandidates: playlists.compactMap { $0.hiddenCandidate(deps: deps) },
                menuInfo: .playlists(playlists, deps: deps),
                // Pin/unpin ALL constituent playlists as a batch
                pin: .init(
                toggle: { isPinned in
                    let dp = viewModel.displayPlaylist
                    if isPinned {
                        deps.pinManager.unpinAll(identities: Set(dp.playlists.map(\.sourceScopedID)))
                    } else {
                        deps.pinManager.pinAll(items: dp.playlists.map { playlist in
                            (id: playlist.id, sourceKey: playlist.sourceCompositeKey ?? "", type: .playlist, title: dp.title)
                        })
                    }
                },
                isPinned: { pinnedIdentities in
                    let identities = Set(viewModel.displayPlaylist.playlists.map(\.sourceScopedID))
                    return identities.allSatisfy { pinnedIdentities.contains($0) }
                }
                )
            )
        )
        .onChange(of: displayPlaylist) { updated in
            Task { await viewModel.updateDisplayPlaylist(updated) }
        }
        .playlistDetailsEditing($detailsTarget, renameSource: renamePlaylist(_:to:))
        .alert(
            "Delete “\(deleteTarget?.title ?? viewModel.displayPlaylist.title)”?", isPresented: $showDeleteConfirmation
        ) {
            Button("Cancel", role: .cancel) {
                deleteTarget = nil
            }
            Button("Delete", role: .destructive) {
                deleteSelectedPlaylist()
            }
        } message: {
            Text(
                "This will permanently delete “\(deleteTarget?.title ?? viewModel.displayPlaylist.title)” from the selected source."
            )
        }
        .sheet(item: $editTarget) { playlist in
            PlaylistDetailView(
                playlist: playlist,
                nowPlayingVM: nowPlayingVM, dependencies: deps,
                startInEditMode: true
            )
            .nativeSheetNavigationContainer()
        }
        .refreshable {
            await viewModel.refreshFromServer()
        }
        .refreshCommand {
            await viewModel.refreshFromServer()
        }
    }

    // MARK: - Header

    private var isFavorite: Bool {
        deps.mutationCoordinator.rating(for: viewModel.displayPlaylist.playlists) == .favorite
    }

    private func setFavorite(_ isFavorite: Bool) {
        deps.mutationCoordinator.setRating(isFavorite ? .favorite : .unrated, for: viewModel.displayPlaylist.playlists)
    }

    private func renamePlaylist(_ playlist: Playlist, to newTitle: String) {
        guard let start = deps.mutationCoordinator.beginRename(
            playlist: playlist,
            to: newTitle
        ) else { return }

        let renamingToast = start.pendingToast
        deps.toastCenter.show(renamingToast)
        Task {
            do {
                let result = try await deps.mutationCoordinator.finishRename(
                    playlist: playlist,
                    trimmedTitle: start.trimmedTitle
                )
                if result.outcome == .completed {
                    deps.pinManager.updateTitle(
                        id: playlist.id,
                        sourceKey: playlist.sourceCompositeKey ?? "",
                        title: start.trimmedTitle
                    )
                }
                deps.toastCenter.dismiss(id: renamingToast.id)
                deps.toastCenter.show(result.successToast)
                await viewModel.refreshFromServer()
            } catch {
                deps.toastCenter.dismiss(id: renamingToast.id)
                deps.toastCenter.show(
                    deps.mutationCoordinator.renameFailureToast(
                        playlist: playlist,
                        error: error
                    )
                )
            }
        }
    }

    private func deleteSelectedPlaylist() {
        guard let playlist = deleteTarget,
              let start = deps.mutationCoordinator.beginDelete(playlist: playlist) else { return }
        deleteTarget = nil
        let deletingToast = start
        deps.toastCenter.show(deletingToast)
        Task {
            do {
                let result = try await deps.mutationCoordinator.finishDelete(playlist: playlist)
                deps.pinManager.unpin(id: playlist.id, sourceKey: playlist.sourceCompositeKey ?? "")
                deps.toastCenter.dismiss(id: deletingToast.id)
                deps.toastCenter.show(result.successToast)
                await viewModel.refreshFromServer()
            } catch {
                deps.toastCenter.dismiss(id: deletingToast.id)
                deps.toastCenter.show(
                    deps.mutationCoordinator.deleteFailureToast(
                        playlist: playlist,
                        errorMessage: error.localizedDescription
                    )
                )
            }
        }
    }

    private var headerData: MediaHeaderData {
        let dp = viewModel.displayPlaylist
        let artworkPlaylist = dp.artworkPlaylist
        let fallbackArtworkRequests = dp.artworkCandidates.dropFirst().compactMap { candidate -> ArtworkRequest? in
            guard let path = candidate.compositePath, !path.isEmpty else { return nil }
            return ArtworkRequest(
                path: path,
                sourceKey: candidate.sourceCompositeKey,
                ratingKey: candidate.id,
                fallbackPath: nil,
                fallbackRatingKey: nil,
                identity: ArtworkRequest.Identity(playlist: candidate),
                fallbackIdentity: nil,
                tier: .hero,
                priority: .high
            )
        }
        return MediaHeaderData(
            title: dp.title,
            metadataLine: MediaHeaderData.playlistMetadataLine(
                kind: dp.isSmart ? "Smart Playlist" : nil,
                songCount: viewModel.tracks.count,
                duration: viewModel.totalDuration
            ),
            description: dp.summary,
            artworkPath: artworkPlaylist.compositePath,
            artworkSourceKey: artworkPlaylist.sourceCompositeKey,
            artworkRatingKey: artworkPlaylist.id,
            artworkFallbackRequests: fallbackArtworkRequests,
            sourceKey: dp.primaryPlaylist.sourceCompositeKey,
            ratingKey: dp.primaryPlaylist.id,
            trackSourceLabels: mediaDetailTrackSourceLabels(
                tracks: viewModel.tracks,
                accountManager: deps.accountManager,
                demoModeEnabled: deps.settingsManager.demoModeEnabled
            )
        )
    }
}

// MARK: - Merged Playlist Detail Loader

/// Loader that resolves a merged playlist by title+type from the PlaylistViewModel,
/// then shows the MergedPlaylistDetailView. Falls back to a single playlist view
/// if the merge state has changed since navigation.
public struct MergedPlaylistDetailLoader: View {
    @Environment(DependencyContainer.self) private var dependencies
    let title: String
    let isSmart: Bool
    let nowPlayingVM: NowPlayingViewModel

    private let playlistsVM: PlaylistViewModel

    public init(
        title: String,
        isSmart: Bool,
        nowPlayingVM: NowPlayingViewModel,
        playlistsVM: PlaylistViewModel
    ) {
        self.title = title
        self.isSmart = isSmart
        self.nowPlayingVM = nowPlayingVM
        self.playlistsVM = playlistsVM
    }

    public var body: some View {
        Group {
            // Look up the matching DisplayPlaylist from the current ViewModel state
            if let dp = findDisplayPlaylist() {
                if dp.isMerged {
                    MergedPlaylistDetailView(displayPlaylist: dp, nowPlayingVM: nowPlayingVM, dependencies: dependencies)
                } else {
                    // Merge was toggled off — fall back to the primary playlist's detail view
                    PlaylistDetailLoader(
                        playlistId: dp.primaryPlaylist.id,
                        playlistSourceKey: dp.primaryPlaylist.sourceCompositeKey,
                        nowPlayingVM: nowPlayingVM
                    )
                }
            } else if isPipelinePending {
                ProgressView()
            } else {
                // Playlist no longer exists (deleted, etc.)
                VStack(spacing: EnsembleDesign.Spacing.lg) {
                    Image(systemName: EnsembleDesign.Icon.playlist)
                        .font(EnsembleDesign.Typography.mediaPlaceholderIcon)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                    Text("Playlist not found")
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                }
            }
        }
        .task {
            if playlistsVM.playlists.isEmpty {
                await playlistsVM.loadPlaylists()
            }
        }
    }

    /// True while playlists are loading or the displayPlaylists Combine pipeline hasn't fired yet.
    /// The displayPlaylists pipeline has a 50ms debounce, so there's a brief window after
    /// playlists load where displayPlaylists is still empty.
    private var isPipelinePending: Bool {
        playlistsVM.isLoading
            || (!playlistsVM.playlists.isEmpty && playlistsVM.displayPlaylists.isEmpty)
    }

    private func findDisplayPlaylist() -> DisplayPlaylist? {
        let normalizedTitle = DisplayPlaylist.normalizedTitle(title)
        // Check displayPlaylists (merge-aware) — authoritative source once pipeline has fired
        if let dp = playlistsVM.displayPlaylists.first(where: {
            $0.cloudPlaylistID == nil && DisplayPlaylist.normalizedTitle($0.title) == normalizedTitle && $0.isSmart == isSmart
        }) {
            return dp
        }
        // If playlists exist but displayPlaylists is still empty, the Combine pipeline
        // hasn't fired yet (50ms debounce). Return nil to show loading state rather
        // than prematurely wrapping as .single() which causes wrong navigation.
        if !playlistsVM.playlists.isEmpty && playlistsVM.displayPlaylists.isEmpty {
            return nil
        }
        // displayPlaylists is populated but no match — merge state may have changed
        // since navigation. Fall back to raw playlists wrapped as single.
        return DisplayPlaylist.group(
            playlistsVM.playlists.filter { DisplayPlaylist.normalizedTitle($0.title) == normalizedTitle },
            merge: true,
            preferences: SettingsManager.storedMergingPreferences()
        ).first { $0.isSmart == isSmart }
    }
}
