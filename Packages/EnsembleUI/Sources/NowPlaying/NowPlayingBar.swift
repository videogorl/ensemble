#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct NowPlayingBar: View {
    let viewModel: NowPlayingViewModel
    let navigation: NowPlayingCardNavigation
    let onSwipe: ((Int) -> Void)?
    private let playbackProjection: NowPlayingPlaybackProjection
    private let ratingProjection: NowPlayingRatingProjection
    private let queueProjection: NowPlayingQueueProjection
    private let lyricsProjection: NowPlayingLyricsProjection
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(\.dismissViewportNowPlaying) private var dismissNowPlaying
    @Environment(\.dismiss) private var dismiss
    @Environment(\.nowPlayingMetrics) private var m
    @State private var airPlayPresentation = AirPlayPresentationController()
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var lastPlaylistQuickTarget: Playlist?

    private static let swipeDistance: CGFloat = 40

    init(viewModel: NowPlayingViewModel, navigation: NowPlayingCardNavigation, onSwipe: ((Int) -> Void)? = nil) {
        self.viewModel = viewModel
        self.navigation = navigation
        self.onSwipe = onSwipe
        self.playbackProjection = viewModel.playbackProjection
        self.ratingProjection = viewModel.ratingProjection
        self.queueProjection = viewModel.queueProjection
        self.lyricsProjection = viewModel.lyricsProjection
    }

    private var settingsManager: SettingsManager { deps.settingsManager }

    var body: some View {
        glassContainer {
            HStack(spacing: 0) {
                navigationButton(.queue, symbol: "list.bullet", label: "Queue")
                Spacer(minLength: 8)
                capsule
                Spacer(minLength: 8)
                navigationButton(
                    .lyrics,
                    symbol: lyricsProjection.lyricsState.isAvailable ? EnsembleDesign.Icon.lyrics : "quote.bubble",
                    label: "Lyrics"
                )
            }
        }
        .frame(width: m.column, height: m.barButton)
        .contentShape(Rectangle())
        .simultaneousGesture(swipeGesture)
        .foregroundStyle(EnsembleDesign.Color.primaryText)
        .background {
            AirPlayButton(presentation: airPlayPresentation)
                .frame(
                    width: EnsembleScaffold.NowPlaying.routePickerSize,
                    height: EnsembleScaffold.NowPlaying.routePickerSize
                )
                .opacity(airPlayPresentation.showsFallbackButton ? 1 : 0)
                .offset(y: airPlayPresentation.showsFallbackButton ? -36 : 0)
                .allowsHitTesting(airPlayPresentation.showsFallbackButton)
                .accessibilityHidden(!airPlayPresentation.showsFallbackButton)
        }
        .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: viewModel)
        .recentPlaylistTargetObservation(
            nowPlayingVM: viewModel,
            tracks: playbackProjection.currentTrack.map { [$0] } ?? [],
            target: $lastPlaylistQuickTarget
        )
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onEnded { value in
                guard let onSwipe,
                    abs(value.translation.width) >= Self.swipeDistance,
                    abs(value.translation.width) > abs(value.translation.height)
                else { return }
                onSwipe(value.translation.width < 0 ? 1 : -1)
            }
    }

    @ViewBuilder
    private func glassContainer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            GlassEffectContainer(spacing: 12) { content() }
        } else {
            content()
        }
    }

    private func navigationButton(_ card: NowPlayingDetailCard, symbol: String, label: String) -> some View {
        let isActive = navigation.active == card
        return Button {
            navigation.toggle(card)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: m.barGlyph, weight: .semibold))
                .foregroundStyle(isActive ? Color.black : EnsembleDesign.Color.primaryText)
                .frame(width: m.barButton, height: m.barButton)
                .contentShape(Circle())
                .barGlass(Circle(), isActive: isActive)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier("nowPlaying.bar.\(card.rawValue)")
    }

    private var capsule: some View {
        HStack(spacing: 0) {
            ForEach(pinnedActions) { action in
                secondaryActionButton(action)
                    .frame(width: m.capsuleItemWidth, height: m.barButton)
            }
            overflowMenu
                .frame(width: m.capsuleItemWidth, height: m.barButton)
        }
        .padding(.horizontal, 4)
        .frame(height: m.barButton)
        .chromelessMediaControlButton()
        .chromelessMediaControlMenu()
        .barGlass(Capsule())
        .animation(.default, value: settingsManager.nowPlayingSecondaryLayout)
        .disabled(!playbackProjection.hasCurrentTrack)
        .opacity(playbackProjection.hasCurrentTrack ? 1 : EnsembleScaffold.NowPlaying.disabledControlsOpacity)
    }

    private var pinnedActions: [NowPlayingSecondaryAction] {
        Array(settingsManager.nowPlayingSecondaryLayout.slots.compactMap { $0 }.prefix(m.capsuleSlotCapacity))
    }

    private func isAvailable(_ action: NowPlayingSecondaryAction) -> Bool {
        action.isAvailable(
            for: playbackProjection.currentTrack,
            isFavorited: ratingProjection.currentRating != .unrated,
            canAddToLibrary: playbackProjection.currentTrack.map(viewModel.canAddTrackToLibrary) ?? false,
            hasRecentPlaylist: recentPlaylistTitle != nil
        )
    }

    private var recentPlaylistTitle: String? {
        guard let track = playbackProjection.currentTrack else { return nil }
        return PlaylistActionPresentationHost.recentPlaylistTitle(
            for: [track], target: lastPlaylistQuickTarget, nowPlayingVM: viewModel
        )
    }

    @ViewBuilder
    private func secondaryActionButton(_ action: NowPlayingSecondaryAction) -> some View {
        if action == .airPlay {
            AirPlayButton()
                .accessibilityLabel("AirPlay")
        } else {
            Button {
                perform(action, togglesCard: true)
            } label: {
                Image(systemName: icon(for: action))
                    .font(.system(size: m.barGlyph, weight: .semibold))
                    .foregroundStyle(isActive(action) ? EnsembleDesign.Color.accent : EnsembleDesign.Color.primaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                action == .favorite && ratingProjection.currentRating != .unrated ? "Unfavorite" : action.title
            )
            .accessibilityValue(action == .visualizer ? (settingsManager.visualizerEnabled ? "On" : "Off") : "")
            .accessibilityIdentifier("nowPlaying.secondary.\(action.rawValue)")
            .disabled(!isAvailable(action))
            .opacity(isAvailable(action) ? 1 : EnsembleScaffold.NowPlaying.unavailableControlOpacity)
        }
    }

    private func icon(for action: NowPlayingSecondaryAction) -> String {
        switch action {
        case .favorite: return ratingProjection.currentRating.nowPlayingIcon
        case .visualizer where settingsManager.visualizerEnabled: return action.systemImage + ".fill"
        case .info where navigation.active == .info: return action.systemImage + ".fill"
        default: return action.systemImage
        }
    }

    private func isActive(_ action: NowPlayingSecondaryAction) -> Bool {
        switch action {
        case .favorite: return ratingProjection.currentRating != .unrated
        case .visualizer: return settingsManager.visualizerEnabled
        case .info: return navigation.active == .info
        default: return false
        }
    }

    private func isInOverflowMenu(_ action: NowPlayingSecondaryAction) -> Bool {
        #if os(iOS)
        if action == .favorite { return false }
        #endif
        return isAvailable(action)
    }

    private var hasUpcomingItems: Bool {
        queueProjection.queue.count > queueProjection.currentQueueIndex + 1
    }

    private var overflowMenu: some View {
        Menu {
            Section {
                Button(action: saveQueueAsPlaylist) {
                    Label("Save Queue as Playlist", systemImage: EnsembleDesign.Icon.saveQueue)
                }
                if navigation.active == .queue {
                    Button(role: .destructive) {
                        viewModel.clearQueue()
                    } label: {
                        Label("Clear Queue", systemImage: EnsembleDesign.Icon.clearQueue)
                    }
                    .disabled(!hasUpcomingItems)
                    .accessibilityIdentifier("nowPlaying.queue.clear")
                }
            }
            #if os(iOS)
            if let track = playbackProjection.currentTrack,
                let rating = MediaRatingControl(track: track, nowPlayingVM: viewModel)
            {
                MediaRatingMenuRow(control: rating)
            }
            #endif
            ForEach(Array(NowPlayingSecondaryMenu.sections.enumerated()), id: \.offset) { _, actions in
                Section {
                    ForEach(actions.filter(isInOverflowMenu)) { action in
                        if action == .visualizer {
                            Toggle(isOn: Bindable(settingsManager).visualizerEnabled) {
                                menuLabel(action)
                            }
                        } else {
                            Button {
                                perform(action, togglesCard: false)
                            } label: {
                                menuLabel(action)
                            }
                        }
                    }
                }
            }
            if let (origin, remove) = viewModel.currentPlaylistRemoval {
                Section {
                    Button(role: .destructive, action: remove) {
                        MediaActionLabel(kind: .removeFromPlaylist(named: origin.title))
                    }
                    .accessibilityIdentifier("menu.removeFromPlaylist")
                }
            }
            if let track = playbackProjection.currentTrack {
                MediaMenuInfoSections(sourceKeys: [track.sourceCompositeKey], stats: .song(copies: [track]))
            }
        } label: {
            Image(systemName: EnsembleDesign.Icon.more)
                .font(.system(size: m.barGlyph, weight: .semibold))
                .foregroundStyle(EnsembleDesign.Color.primaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More Actions")
        .accessibilityIdentifier("nowPlaying.secondary.overflow")
    }

    @ViewBuilder
    private func menuLabel(_ action: NowPlayingSecondaryAction) -> some View {
        switch action {
        case .airPlay: Label("AirPlay…", systemImage: action.systemImage)
        case .favorite:
            MediaActionLabel(
                kind: .favorite(isFavorited: ratingProjection.currentRating != .unrated, usesFilledIcon: false))
        case .addToPlaylist: MediaActionLabel(kind: .addToPlaylist)
        case .addToRecentPlaylist:
            MediaActionLabel(kind: .addToRecentPlaylist(recentPlaylistTitle ?? "Recent Playlist"))
        case .addToLibrary: MediaActionLabel(kind: .addToLibrary)
        case .goToAlbum: MediaActionLabel(kind: .goToAlbum)
        case .goToArtist: MediaActionLabel(kind: .goToArtist)
        case .shareEnsembleLink: MediaActionLabel(kind: .shareEnsembleLink)
        case .shareLink: MediaActionLabel(kind: .shareLink)
        case .shareAudioFile: MediaActionLabel(kind: .shareAudioFile)
        case .visualizer, .info: Label(action.title, systemImage: action.systemImage)
        }
    }

    private func perform(_ action: NowPlayingSecondaryAction, togglesCard: Bool) {
        guard isAvailable(action) else { return }
        if action == .airPlay {
            airPlayPresentation.present()
            return
        }
        guard let track = playbackProjection.currentTrack else { return }
        switch action {
        case .airPlay: break
        case .favorite: viewModel.toggleRating()
        case .addToPlaylist:
            playlistActionRequest = PlaylistActionPresentationHost.request(for: [track], title: "Add to Playlist")
        case .addToRecentPlaylist:
            PlaylistActionPresentationHost.addToRecentPlaylist(
                [track], target: lastPlaylistQuickTarget, nowPlayingVM: viewModel)
        case .addToLibrary: Task { await viewModel.addTrackToLibrary(track) }
        case .goToAlbum:
            if let destination = NavigationCoordinator.Destination.album(for: track) { open(destination) }
        case .goToArtist:
            if let artistId = track.artistRatingKey {
                open(.artist(id: artistId, sourceKey: track.sourceCompositeKey))
            }
        case .shareEnsembleLink: ShareActions.shareEnsembleLink(track, deps: deps)
        case .shareLink: ShareActions.shareTrackLink(track, deps: deps)
        case .shareAudioFile: ShareActions.shareTrackFile(track, deps: deps)
        case .visualizer: settingsManager.visualizerEnabled.toggle()
        case .info:
            if togglesCard { navigation.toggle(.info) } else { navigation.show(.info) }
        }
    }

    private func open(_ destination: NavigationCoordinator.Destination) {
        navigationCoordinator.navigateFromNowPlaying(to: destination)
        if let dismissNowPlaying {
            dismissNowPlaying()
        } else {
            dismiss()
        }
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
        playlistActionRequest = PlaylistActionPresentationHost.request(
            for: tracks,
            title: "Save Queue as Playlist",
            createsPlaylistAcrossSources: true
        )
    }
}

extension View {
    @ViewBuilder
    fileprivate func barGlass<S: Shape>(_ shape: S, isActive: Bool = false) -> some View {
        if #available(iOS 26, macOS 26, *) {
            glassEffect(isActive ? .regular.tint(.white).interactive() : .regular.interactive(), in: shape)
        } else {
            background(
                isActive
                    ? AnyShapeStyle(Color.white)
                    : AnyShapeStyle(EnsembleDesign.Material.Role.floatingControl.fallbackMaterial),
                in: shape
            )
        }
    }
}
#endif
