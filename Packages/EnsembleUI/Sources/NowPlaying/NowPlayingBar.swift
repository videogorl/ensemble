#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct NowPlayingBar: View {
    let viewModel: NowPlayingViewModel
    let supportsDrawerPull: Bool
    private let playbackProjection: NowPlayingPlaybackProjection
    private let ratingProjection: NowPlayingRatingProjection
    private let lyricsProjection: NowPlayingLyricsProjection
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(\.dismissViewportNowPlaying) private var dismissNowPlaying
    @Environment(\.dismiss) private var dismiss
    @Environment(\.nowPlayingMetrics) private var m
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @GestureState private var isPullingDrawer = false
    @State private var airPlayPresentation = AirPlayPresentationController()
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var lastPlaylistQuickTarget: Playlist?
    @State private var showingCustomizeSheet = false

    init(viewModel: NowPlayingViewModel, supportsDrawerPull: Bool = false) {
        self.viewModel = viewModel
        self.supportsDrawerPull = supportsDrawerPull
        self.playbackProjection = viewModel.playbackProjection
        self.ratingProjection = viewModel.ratingProjection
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
        .onChange(of: isPullingDrawer) { _, isPulling in
            guard !isPulling else { return }
            Task { @MainActor in
                guard !isPullingDrawer, viewModel.drawerPull != nil else { return }
                withAnimation(.nowPlayingDrawer(reduceMotion: reduceMotion)) {
                    viewModel.finishDrawerPull(open: false)
                }
            }
        }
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
        .sheet(isPresented: $showingCustomizeSheet) {
            customizeSheet
                .environment(\.hasMiniPlayer, false)
        }
    }

    private var customizeSheet: some View {
        #if os(macOS)
        NowPlayingActionsSettingsView()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack {
                    Spacer()
                    customizeDoneButton.keyboardShortcut(.defaultAction)
                }
                .padding(EnsembleDesign.Spacing.lg)
                .background(.bar)
            }
            .frame(minWidth: 420, idealWidth: 460, minHeight: 360, idealHeight: 420)
        #else
        NowPlayingActionsSettingsView()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    customizeDoneButton
                }
            }
            .nativeSheetNavigationContainer()
        #endif
    }

    private var customizeDoneButton: some View {
        Button("Done") {
            showingCustomizeSheet = false
        }
    }

    private func drawerPullGesture(for drawer: NowPlayingDrawer) -> some Gesture {
        let travelsRight = (drawer == .queue) == (layoutDirection == .leftToRight)
        let direction: CGFloat = travelsRight ? 1 : -1
        let distance = max((m.column - m.barButton) / 2, 1)

        return DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .updating($isPullingDrawer) { _, isPulling, _ in isPulling = true }
            .onChanged { value in
                let inward = direction * value.translation.width
                guard viewModel.drawerPull?.drawer == drawer || inward > abs(value.translation.height) else { return }
                viewModel.updateDrawerPull(for: drawer, progress: inward / distance)
            }
            .onEnded { value in
                guard let pull = viewModel.drawerPull, pull.drawer == drawer else { return }
                let opens = pull.progress >= 1.0 / 3.0
                let remaining = (opens ? 1 : 0) - pull.progress
                let speed = direction * value.velocity.width / distance
                let velocity = abs(remaining) > 0.01 ? min(max(speed / remaining, -8), 8) : 0
                withAnimation(.nowPlayingDrawer(reduceMotion: reduceMotion, velocity: velocity)) {
                    viewModel.finishDrawerPull(open: opens)
                }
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

    private func navigationButton(_ card: NowPlayingDrawer, symbol: String, label: String) -> some View {
        let isActive = viewModel.drawer == card
        return Button {
            viewModel.toggleDrawer(card, reduceMotion: reduceMotion)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: m.barGlyph, weight: .semibold))
                .foregroundStyle(isActive ? Color.black : EnsembleDesign.Color.primaryText)
                .frame(width: m.barButton, height: m.barButton)
                .contentShape(Circle())
                .barGlass(Circle(), isActive: isActive)
        }
        .nowPlayingBarButtonStyle()
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .highPriorityGesture(
            drawerPullGesture(for: card), including: supportsDrawerPull && !isActive ? .all : .none
        )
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
    }

    private var slotActions: [NowPlayingSecondaryAction] {
        settingsManager.nowPlayingSecondaryLayout.slots.compactMap { $0 }
    }

    private var pinnedActions: [NowPlayingSecondaryAction] {
        Array(slotActions.prefix(m.capsuleSlotCapacity))
    }

    private var foldedActions: [NowPlayingSecondaryAction] {
        Array(slotActions.dropFirst(m.capsuleSlotCapacity))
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
                perform(action)
            } label: {
                Image(systemName: icon(for: action))
                    .font(.system(size: m.barGlyph, weight: .semibold))
                    .foregroundStyle(isActive(action) ? EnsembleDesign.Color.accent : EnsembleDesign.Color.primaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .nowPlayingBarButtonStyle()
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
        case .info where viewModel.drawer == .info: return action.systemImage + ".fill"
        default: return action.systemImage
        }
    }

    private func isActive(_ action: NowPlayingSecondaryAction) -> Bool {
        switch action {
        case .favorite: return ratingProjection.currentRating != .unrated
        case .visualizer: return settingsManager.visualizerEnabled
        case .info: return viewModel.drawer == .info
        default: return false
        }
    }

    private func isInOverflowMenu(_ action: NowPlayingSecondaryAction) -> Bool {
        #if os(iOS)
        if action == .favorite { return false }
        #endif
        return isAvailable(action)
    }

    private var overflowMenu: some View {
        Menu {
            ForEach(NowPlayingSecondaryMenuSection.allCases) { section in
                let actions = section.actions(folded: foldedActions, pinned: pinnedActions).filter(isInOverflowMenu)
                Section {
                    #if os(iOS)
                    if section == .primary,
                        let track = playbackProjection.currentTrack,
                        let rating = MediaRatingControl(track: track, nowPlayingVM: viewModel)
                    {
                        if pinnedActions.contains(.favorite) {
                            let availability = rating.availability(for: .disliked)
                            Toggle(
                                isOn: Binding(
                                    get: { rating.selection == .disliked },
                                    set: { _ in rating.tap(.disliked) }
                                )
                            ) {
                                Label("Dislike", systemImage: "hand.thumbsdown")
                            }
                            .disabled(!availability.isAvailable)
                            .accessibilityHint(availability.reason ?? "")
                        } else {
                            MediaRatingMenuRow(control: rating)
                        }
                    }
                    #endif
                    if section == .share {
                        if !actions.isEmpty {
                            Menu {
                                ForEach(actions) { overflowRow($0) }
                            } label: {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                        }
                    } else {
                        ForEach(actions) { overflowRow($0) }
                    }
                    if section == .playlistsAndQueue {
                        if let (origin, remove) = viewModel.currentPlaylistRemoval {
                            Button(role: .destructive, action: remove) {
                                MediaActionLabel(kind: .removeFromPlaylist(named: origin.title))
                            }
                            .accessibilityIdentifier("menu.removeFromPlaylist")
                        }
                        NowPlayingQueueMenuItems(
                            viewModel: viewModel,
                            showsClear: viewModel.drawer == .queue,
                            playlistRequest: $playlistActionRequest
                        )
                    }
                }
            }
        } label: {
            Image(systemName: EnsembleDesign.Icon.more)
                .font(.system(size: m.barGlyph, weight: .semibold))
                .foregroundStyle(EnsembleDesign.Color.primaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .nowPlayingBarButtonStyle()
        .accessibilityLabel("More Actions")
        .accessibilityIdentifier("nowPlaying.secondary.overflow")
    }

    @ViewBuilder
    private func overflowRow(_ action: NowPlayingSecondaryAction) -> some View {
        if action == .visualizer {
            Toggle(isOn: Bindable(settingsManager).visualizerEnabled) {
                menuLabel(action)
            }
        } else {
            Button {
                perform(action)
            } label: {
                menuLabel(action)
            }
        }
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
            Label(
                "Add to \(recentPlaylistTitle ?? String(localized: "Recent Playlist"))", systemImage: action.systemImage
            )
        case .addToLibrary: MediaActionLabel(kind: .addToLibrary)
        case .goToAlbum: MediaActionLabel(kind: .goToAlbum)
        case .goToArtist: MediaActionLabel(kind: .goToArtist)
        case .shareEnsembleLink: Label("Link for Ensemble", systemImage: action.systemImage)
        case .shareLink:
            if let track = playbackProjection.currentTrack, providerLink(for: track) != nil {
                Label(track.isAppleMusic ? "Apple Music Link" : "Plex Link", systemImage: action.systemImage)
            } else {
                Label("Streaming Link", systemImage: action.systemImage)
            }
        case .shareAudioFile: Label("Audio File", systemImage: action.systemImage)
        case .visualizer, .info, .customize: Label(action.title, systemImage: action.systemImage)
        }
    }

    private func perform(_ action: NowPlayingSecondaryAction) {
        guard isAvailable(action) else { return }
        if action == .airPlay {
            airPlayPresentation.present()
            return
        }
        if action == .customize {
            showingCustomizeSheet = true
            return
        }
        guard let track = playbackProjection.currentTrack else { return }
        switch action {
        case .airPlay, .customize: break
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
        case .shareLink:
            if let url = providerLink(for: track) {
                ShareSheetPresenter.present(items: [url])
            } else {
                ShareActions.shareTrackLink(track, deps: deps)
            }
        case .shareAudioFile: ShareActions.shareTrackFile(track, deps: deps)
        case .visualizer: settingsManager.visualizerEnabled.toggle()
        case .info: viewModel.toggleDrawer(.info, reduceMotion: reduceMotion)
        }
    }

    private func providerLink(for track: Track) -> URL? {
        if track.isAppleMusic {
            guard let link = track.streamKey.flatMap(URL.init(string:)),
                link.scheme == "https", link.host == "music.apple.com"
            else { return nil }
            return link
        }

        guard let source = MediaSourceIdentity.parse(track.sourceCompositeKey), source.sourceType == .plex,
            let server = source.serverId.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
            !track.id.isEmpty, track.id.utf8.allSatisfy({ (48...57).contains($0) })
        else { return nil }
        return URL(
            string: "https://app.plex.tv/desktop/#!/server/\(server)/details?key=%2Flibrary%2Fmetadata%2F\(track.id)")
    }

    private func open(_ destination: NavigationCoordinator.Destination) {
        navigationCoordinator.navigateFromNowPlaying(to: destination)
        if let dismissNowPlaying {
            dismissNowPlaying()
        } else {
            dismiss()
        }
    }
}

extension View {
    @ViewBuilder
    fileprivate func nowPlayingBarButtonStyle() -> some View {
        if #available(iOS 26, macOS 26, *) {
            buttonStyle(.plain)
        } else {
            buttonStyle(NowPlayingPressStyle())
        }
    }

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
