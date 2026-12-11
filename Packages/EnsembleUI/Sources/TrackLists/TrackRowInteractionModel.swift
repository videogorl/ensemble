import EnsembleCore

/// Resolves per-track row actions so SwiftUI and UIKit lists share the same
/// menu availability, favorite state, and recent-playlist gating logic.
public struct TrackRowInteractionModel {
    public struct ResolvedActions {
        public let onStartTrackRadio: (() -> Void)?
        public let onShuffleFromTrack: (() -> Void)?
        public let onPlayNext: (() -> Void)?
        public let onPlayLast: (() -> Void)?
        public let onAddToLibrary: (() -> Void)?
        public let onAddToPlaylist: (() -> Void)?
        public let onAddToRecentPlaylist: (() -> Void)?
        public let onToggleFavorite: (() -> Void)?
        public let onGoToAlbum: (() -> Void)?
        public let onGoToArtist: (() -> Void)?
        public let onGetInfo: (() -> Void)?
        public let onEditMetadata: (() -> Void)?
        public let onShareEnsembleLink: (() -> Void)?
        public let onShareLink: (() -> Void)?
        public let onShareFile: (() -> Void)?
        public let onDeleteTrack: (() -> Void)?
        public let onToggleHidden: (() -> Void)?
        let rating: MediaRatingControl?
        public let isFavorited: Bool
        public let isHidden: Bool
        public let hideRequiresSourceSelection: Bool
        public let recentPlaylistTitle: String?
        public let favoriteAvailability: MusicItemActionAvailability
        public let editMetadataAvailability: MusicItemActionAvailability
        public let deleteAvailability: MusicItemActionAvailability
        /// The Stats and Sources sections shown after the actions.
        var infoSections: [MediaMenuInfoSection] = []

        public var hasContextMenu: Bool {
            onStartTrackRadio != nil ||
            onShuffleFromTrack != nil ||
            onPlayNext != nil ||
            onPlayLast != nil ||
            onAddToLibrary != nil ||
            onAddToPlaylist != nil ||
            onAddToRecentPlaylist != nil ||
            onToggleFavorite != nil ||
            onGoToAlbum != nil ||
            onGoToArtist != nil ||
            onGetInfo != nil ||
            onEditMetadata != nil ||
            onShareEnsembleLink != nil ||
            onShareLink != nil ||
            onShareFile != nil ||
            onDeleteTrack != nil ||
            onToggleHidden != nil
        }
    }

    public let onStartTrackRadio: ((Track) -> Void)?
    public let onShuffleFromTrack: ((Track, [Track]) -> Void)?
    public let onPlayNext: ((Track) -> Void)?
    public let onPlayLast: ((Track) -> Void)?
    public let onAddToLibrary: ((Track) -> Void)?
    public let onAddToPlaylist: ((Track) -> Void)?
    public let onAddToRecentPlaylist: ((Track) -> Void)?
    public let onSetRating: (@MainActor (Track, MediaRating) async -> Void)?
    public let onGoToAlbum: ((Track) -> Void)?
    public let onGoToArtist: ((Track) -> Void)?
    public let onGetInfo: ((Track) -> Void)?
    public let onEditMetadata: ((Track) -> Void)?
    public let onShareEnsembleLink: ((Track) -> Void)?
    public let onShareLink: ((Track) -> Void)?
    public let onShareFile: ((Track) -> Void)?
    public let onDeleteTrack: ((Track) -> Void)?
    public let onToggleHidden: ((Track) -> Void)?
    public let trackRating: ((Track) -> MediaRating)?
    public let isTrackHidden: ((Track) -> Bool)?
    public let canToggleHidden: ((Track) -> Bool)?
    public let canAddToLibrary: ((Track) -> Bool)?
    public let canAddToRecentPlaylist: ((Track) -> Bool)?
    public let canRemoveFromPlaylist: ((Track) -> Bool)?
    public let recentPlaylistTitle: String?
    public let recentPlaylistTitleForTrack: ((Track) -> String?)?
    public let mutationCandidates: ((Track) -> [Track])?
    public let onSelectMutationSource: ((String, [Track], (([Track]) -> Void)?, @escaping (Track) -> Void) -> Void)?
    /// Builds the menu's Stats and Sources sections from a song's copies, preferred first.
    var menuInfo: (([Track]) -> [MediaMenuInfoSection])?

    public init(
        onStartTrackRadio: ((Track) -> Void)? = nil,
        onShuffleFromTrack: ((Track, [Track]) -> Void)? = nil,
        onPlayNext: ((Track) -> Void)? = nil,
        onPlayLast: ((Track) -> Void)? = nil,
        onAddToLibrary: ((Track) -> Void)? = nil,
        onAddToPlaylist: ((Track) -> Void)? = nil,
        onAddToRecentPlaylist: ((Track) -> Void)? = nil,
        onSetRating: (@MainActor (Track, MediaRating) async -> Void)? = nil,
        onGoToAlbum: ((Track) -> Void)? = nil,
        onGoToArtist: ((Track) -> Void)? = nil,
        onGetInfo: ((Track) -> Void)? = nil,
        onEditMetadata: ((Track) -> Void)? = nil,
        onShareEnsembleLink: ((Track) -> Void)? = nil,
        onShareLink: ((Track) -> Void)? = nil,
        onShareFile: ((Track) -> Void)? = nil,
        onDeleteTrack: ((Track) -> Void)? = nil,
        onToggleHidden: ((Track) -> Void)? = nil,
        trackRating: ((Track) -> MediaRating)? = nil,
        isTrackHidden: ((Track) -> Bool)? = nil,
        canToggleHidden: ((Track) -> Bool)? = nil,
        canAddToLibrary: ((Track) -> Bool)? = nil,
        canAddToRecentPlaylist: ((Track) -> Bool)? = nil,
        canRemoveFromPlaylist: ((Track) -> Bool)? = nil,
        recentPlaylistTitle: String? = nil,
        recentPlaylistTitleForTrack: ((Track) -> String?)? = nil,
        mutationCandidates: ((Track) -> [Track])? = nil,
        onSelectMutationSource: ((String, [Track], (([Track]) -> Void)?, @escaping (Track) -> Void) -> Void)? = nil
    ) {
        self.onStartTrackRadio = onStartTrackRadio
        self.onShuffleFromTrack = onShuffleFromTrack
        self.onPlayNext = onPlayNext
        self.onPlayLast = onPlayLast
        self.onAddToLibrary = onAddToLibrary
        self.onAddToPlaylist = onAddToPlaylist
        self.onAddToRecentPlaylist = onAddToRecentPlaylist
        self.onSetRating = onSetRating
        self.onGoToAlbum = onGoToAlbum
        self.onGoToArtist = onGoToArtist
        self.onGetInfo = onGetInfo
        self.onEditMetadata = onEditMetadata
        self.onShareEnsembleLink = onShareEnsembleLink
        self.onShareLink = onShareLink
        self.onShareFile = onShareFile
        self.onDeleteTrack = onDeleteTrack
        self.onToggleHidden = onToggleHidden
        self.trackRating = trackRating
        self.isTrackHidden = isTrackHidden
        self.canToggleHidden = canToggleHidden
        self.canAddToLibrary = canAddToLibrary
        self.canAddToRecentPlaylist = canAddToRecentPlaylist
        self.canRemoveFromPlaylist = canRemoveFromPlaylist
        self.recentPlaylistTitle = recentPlaylistTitle
        self.recentPlaylistTitleForTrack = recentPlaylistTitleForTrack
        self.mutationCandidates = mutationCandidates
        self.onSelectMutationSource = onSelectMutationSource
    }

    public func isFavorited(_ track: Track) -> Bool {
        rating(of: track) == .favorite
    }

    private func rating(of track: Track) -> MediaRating {
        trackRating?(track) ?? track.mediaRating
    }

    public func allowsRemovalFromPlaylist(_ track: Track) -> Bool {
        canRemoveFromPlaylist?(track) ?? true
    }

    public func canAddTrackToLibrary(_ track: Track) -> Bool {
        track.canAddToSourceLibrary && (canAddToLibrary?(track) ?? true)
    }

    public func hasContextMenu(for track: Track) -> Bool {
        guard track.isLibraryAvailable else { return false }
        let allowRecentPlaylist = onAddToRecentPlaylist != nil && (canAddToRecentPlaylist?(track) ?? true)

        return onStartTrackRadio != nil ||
            onShuffleFromTrack != nil ||
            onPlayNext != nil ||
            onPlayLast != nil ||
            (canAddTrackToLibrary(track) && onAddToLibrary != nil) ||
            onAddToPlaylist != nil ||
            allowRecentPlaylist ||
            onSetRating != nil ||
            onGoToAlbum != nil ||
            onGoToArtist != nil ||
            onGetInfo != nil ||
            onEditMetadata != nil ||
            onShareEnsembleLink != nil ||
            onShareLink != nil ||
            onShareFile != nil ||
            onDeleteTrack != nil ||
            ((canToggleHidden?(track) ?? true) && onToggleHidden != nil)
    }

    func hasHandler(for action: TrackSwipeAction) -> Bool {
        switch action {
        case .playNext:
            return onPlayNext != nil
        case .playLast:
            return onPlayLast != nil
        case .addToPlaylist:
            return onAddToPlaylist != nil
        case .favoriteToggle:
            return onSetRating != nil
        }
    }

    public func resolve(for track: Track, in tracks: [Track] = []) -> ResolvedActions {
        guard track.isLibraryAvailable else {
            return ResolvedActions(
                onStartTrackRadio: nil,
                onShuffleFromTrack: nil,
                onPlayNext: nil,
                onPlayLast: nil,
                onAddToLibrary: nil,
                onAddToPlaylist: nil,
                onAddToRecentPlaylist: nil,
                onToggleFavorite: nil,
                onGoToAlbum: nil,
                onGoToArtist: nil,
                onGetInfo: nil,
                onEditMetadata: nil,
                onShareEnsembleLink: nil,
                onShareLink: nil,
                onShareFile: nil,
                onDeleteTrack: nil,
                onToggleHidden: nil,
                rating: nil,
                isFavorited: false,
                isHidden: false,
                hideRequiresSourceSelection: false,
                recentPlaylistTitle: nil,
                favoriteAvailability: .unavailable(reason: track.unavailableReason ?? "This track is unavailable."),
                editMetadataAvailability: .unavailable(reason: track.unavailableReason ?? "This track is unavailable."),
                deleteAvailability: .unavailable(reason: track.unavailableReason ?? "This track is unavailable.")
            )
        }
        let allowRecentPlaylist = onAddToRecentPlaylist != nil && (canAddToRecentPlaylist?(track) ?? true)
        let isFavorited = isFavorited(track)
        let candidates = mutationCandidates?(track) ?? [track]
        let addToLibraryCandidates = candidates.filter(canAddTrackToLibrary)
        let favoriteCandidates = candidates.filter {
            $0.actionAvailability(for: .favorite, isFavorited: self.isFavorited($0)).isAvailable
        }
        let editCandidates = candidates.filter {
            $0.actionAvailability(for: .editMetadata).isAvailable
        }
        let deleteCandidates = candidates.filter {
            $0.actionAvailability(for: .delete).isAvailable
        }
        let hiddenCandidates = candidates.filter { canToggleHidden?($0) ?? true }

        return ResolvedActions(
            onStartTrackRadio: onStartTrackRadio.map { callback in { callback(track) } },
            onShuffleFromTrack: tracks.isEmpty ? nil : onShuffleFromTrack.map { callback in { callback(track, tracks) } },
            onPlayNext: onPlayNext.map { callback in { callback(track) } },
            onPlayLast: onPlayLast.map { callback in { callback(track) } },
            onAddToLibrary: mutationAction(
                title: "Add Song to Library",
                candidates: addToLibraryCandidates,
                callback: onAddToLibrary
            ),
            onAddToPlaylist: mutationAction(
                title: "Add Song to Playlist",
                candidates: candidates,
                callback: onAddToPlaylist
            ),
            onAddToRecentPlaylist: allowRecentPlaylist ? onAddToRecentPlaylist.map { callback in { callback(track) } } : nil,
            onToggleFavorite: mutationAction(
                title: isFavorited ? "Unfavorite Song" : "Favorite Song",
                candidates: favoriteCandidates.isEmpty ? candidates : favoriteCandidates,
                callback: onSetRating.map { setRating in
                    { track in
                        let rating: MediaRating = self.isFavorited(track) ? .unrated : .favorite
                        Task { await setRating(track, rating) }
                    }
                }
            ),
            onGoToAlbum: onGoToAlbum.map { callback in { callback(track) } },
            onGoToArtist: onGoToArtist.map { callback in { callback(track) } },
            onGetInfo: onGetInfo.map { callback in { callback(track) } },
            onEditMetadata: mutationAction(
                title: "Edit Song Metadata",
                candidates: editCandidates.isEmpty ? candidates : editCandidates,
                callback: onEditMetadata
            ),
            onShareEnsembleLink: onShareEnsembleLink.map { callback in { callback(track) } },
            onShareLink: onShareLink.map { callback in { callback(track) } },
            onShareFile: track.sourceCapabilities.supportsAudioFileSharing ? onShareFile.map { callback in { callback(track) } } : nil,
            onDeleteTrack: mutationAction(
                title: "Delete Song",
                candidates: deleteCandidates.isEmpty ? candidates : deleteCandidates,
                callback: onDeleteTrack
            ),
            onToggleHidden: mutationAction(
                title: "Hide Song",
                candidates: hiddenCandidates,
                callback: onToggleHidden,
                allAction: onToggleHidden.map { callback in
                    { tracks in tracks.forEach(callback) }
                }
            ),
            rating: ratingControl(for: track, copies: candidates),
            isFavorited: isFavorited,
            isHidden: isTrackHidden?(track) ?? false,
            hideRequiresSourceSelection: hiddenCandidates.count > 1,
            recentPlaylistTitle: allowRecentPlaylist
                ? recentPlaylistTitleForTrack?(track) ?? recentPlaylistTitle
                : nil,
            favoriteAvailability: .combined(candidates.map {
                $0.actionAvailability(for: .favorite, isFavorited: self.isFavorited($0))
            }),
            editMetadataAvailability: .combined(candidates.map {
                $0.actionAvailability(for: .editMetadata)
            }),
            deleteAvailability: .combined(candidates.map {
                $0.actionAvailability(for: .delete)
            }),
            infoSections: menuInfo?(candidates) ?? []
        )
    }

    private func ratingControl(for track: Track, copies: [Track]) -> MediaRatingControl? {
        guard let onSetRating else { return nil }
        return MediaRatingControl(
            for: track,
            copies: onSelectMutationSource == nil ? Array(copies.prefix(1)) : copies,
            rating: rating(of:),
            availability: { $0.ratingAvailability(for: $1, current: $2) },
            chooseCopy: { title, copies, action in onSelectMutationSource?(title, copies, nil, action) },
            setRating: { track, rating in Task { await onSetRating(track, rating) } }
        )
    }

    private func mutationAction(
        title: String,
        candidates: [Track],
        callback: ((Track) -> Void)?,
        allAction: (([Track]) -> Void)? = nil
    ) -> (() -> Void)? {
        guard let callback, let first = candidates.first else { return nil }
        guard candidates.count > 1, let onSelectMutationSource else {
            return { callback(first) }
        }
        return { onSelectMutationSource(title, candidates, allAction, callback) }
    }
}

extension TrackRowInteractionModel {
    @MainActor
    static func nowPlayingActions(
        nowPlayingVM: NowPlayingViewModel,
        deps: DependencyContainer,
        navigationCoordinator: NavigationCoordinator? = nil,
        includeAlbumNavigation: Bool = true,
        includeArtistNavigation: Bool = true,
        includeMenuInfo: Bool = true,
        onNavigate: ((NavigationCoordinator.Destination) -> Void)? = nil,
        recentPlaylistTitle: String?,
        playlistOrigins: PlaylistQueueOrigins = PlaylistQueueOrigins(),
        mutationCandidates: ((Track) -> [Track])? = nil,
        sourceActionPresenter: MediaSourceActionPresenter? = nil,
        onAddToPlaylist: @escaping ([Track]) -> Void,
        onGetInfo: @escaping (Track) -> Void
    ) -> TrackRowInteractionModel {
        let navigate = onNavigate ?? navigationCoordinator.map { navigationCoordinator in
            { destination in
                navigationCoordinator.routeFromMenu(
                    to: destination,
                    in: navigationCoordinator.selectedTab
                )
            }
        }
        let goToAlbum: ((Track) -> Void)?
        if includeAlbumNavigation, let navigate {
            goToAlbum = { track in
                guard let destination = NavigationCoordinator.Destination.album(for: track) else { return }
                navigate(destination)
            }
        } else {
            goToAlbum = nil
        }
        let goToArtist: ((Track) -> Void)?
        if includeArtistNavigation, let navigate {
            goToArtist = { track in
                guard let artistId = track.artistRatingKey else { return }
                navigate(.artist(id: artistId, sourceKey: track.sourceCompositeKey))
            }
        } else {
            goToArtist = nil
        }

        let model = TrackRowInteractionModel(
            onStartTrackRadio: { nowPlayingVM.startTrackRadio($0) },
            onShuffleFromTrack: { nowPlayingVM.shuffleFromTrack($0, in: $1, playlistOrigins: playlistOrigins) },
            onPlayNext: { track in
                nowPlayingVM.playNext(track)
            },
            onPlayLast: { track in
                nowPlayingVM.playLast(track)
            },
            onAddToLibrary: { track in
                Task { await nowPlayingVM.addTrackToLibrary(track) }
            },
            onAddToPlaylist: { track in
                onAddToPlaylist([track])
            },
            onAddToRecentPlaylist: { track in
                PlaylistActionPresentationHost.addToRecentPlaylist([track], nowPlayingVM: nowPlayingVM)
            },
            onSetRating: { await nowPlayingVM.setTrackRating($1, for: $0) },
            onGoToAlbum: goToAlbum,
            onGoToArtist: goToArtist,
            onGetInfo: onGetInfo,
            onShareEnsembleLink: { track in
                ShareActions.shareEnsembleLink(track, deps: deps)
            },
            onShareLink: { track in
                ShareActions.shareTrackLink(track, deps: deps)
            },
            onShareFile: { track in
                ShareActions.shareTrackFile(track, deps: deps)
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
                PlaylistActionPresentationHost.recentPlaylistTitle(for: [track], nowPlayingVM: nowPlayingVM) != nil
            },
            recentPlaylistTitle: recentPlaylistTitle,
            recentPlaylistTitleForTrack: { track in
                PlaylistActionPresentationHost.recentPlaylistTitle(
                    for: [track],
                    nowPlayingVM: nowPlayingVM
                )
            },
            mutationCandidates: mutationCandidates,
            onSelectMutationSource: sourceActionPresenter.map { presenter in
                { title, tracks, allAction, action in
                    sourceMutationAction(
                        title: title,
                        tracks: tracks,
                        allAction: allAction,
                        presenter: presenter,
                        deps: deps,
                        action: action
                    )?()
                }
            }
        )
        return includeMenuInfo ? model.withMenuInfo(deps: deps) : model
    }

    /// Adds the Stats and Sources sections to the rows' context menus.
    @MainActor
    func withMenuInfo(deps: DependencyContainer) -> TrackRowInteractionModel {
        var model = self
        model.menuInfo = { copies in
            MediaMenuInfo.sections(
                stats: .song(copies: copies),
                sourceKeys: copies.map(\.sourceCompositeKey),
                deps: deps
            )
        }
        return model
    }
}
