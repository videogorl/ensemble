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
                let remaining = (opens ? 1 : 0) - nowPlayingDrawerEase(pull.progress)
                let speed = direction * value.velocity.width / distance * 6 * pull.progress * (1 - pull.progress)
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
            NowPlayingNavigationGlyph(symbol: symbol, size: m.barGlyph, isActive: isActive)
                .frame(width: m.barButton, height: m.barButton)
                .contentShape(Circle())
                .barGlass(Circle(), fill: isActive ? EnsembleDesign.Color.accent : nil)
                .nowPlayingAccentScope()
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
            NowPlayingOverflowMenu(
                viewModel: viewModel,
                foldedActions: foldedActions,
                recentPlaylistTitle: recentPlaylistTitle,
                lastPlaylistQuickTarget: lastPlaylistQuickTarget,
                glyphSize: m.barGlyph,
                airPlayPresentation: airPlayPresentation,
                playlistActionRequest: $playlistActionRequest,
                showingCustomizeSheet: $showingCustomizeSheet
            )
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
        settingsManager.nowPlayingSecondaryLayout.visibleSlots.compactMap { $0 }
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
            NowPlayingAirPlayBarButton()
        } else {
            Button {
                perform(action)
            } label: {
                NowPlayingSecondaryBarGlyph(
                    symbol: icon(for: action),
                    size: m.barGlyph,
                    isActive: isActive(action)
                )
                .nowPlayingAccentScope()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .nowPlayingBarButtonStyle()
            .accessibilityLabel(
                action == .favorite && ratingProjection.currentRating != .unrated ? "Unfavorite" : action.title
            )
            .accessibilityIdentifier("nowPlaying.secondary.\(action.rawValue)")
            .disabled(!isAvailable(action))
            .opacity(isAvailable(action) ? 1 : EnsembleScaffold.NowPlaying.unavailableControlOpacity)
        }
    }

    private func icon(for action: NowPlayingSecondaryAction) -> String {
        switch action {
        case .favorite: return ratingProjection.currentRating.nowPlayingIcon
        case .info where viewModel.drawer == .info: return action.systemImage + ".fill"
        default: return action.systemImage
        }
    }

    private func isActive(_ action: NowPlayingSecondaryAction) -> Bool {
        switch action {
        case .favorite: return ratingProjection.currentRating != .unrated
        case .info: return viewModel.drawer == .info
        default: return false
        }
    }

    private func perform(_ action: NowPlayingSecondaryAction) {
        Self.performSecondaryAction(
            action,
            isAvailable: isAvailable(action),
            viewModel: viewModel,
            deps: deps,
            navigationCoordinator: navigationCoordinator,
            dismissNowPlaying: dismissNowPlaying,
            dismiss: dismiss,
            reduceMotion: reduceMotion,
            airPlayPresentation: airPlayPresentation,
            lastPlaylistQuickTarget: lastPlaylistQuickTarget,
            playlistActionRequest: $playlistActionRequest,
            showingCustomizeSheet: $showingCustomizeSheet
        )
    }

    static func performSecondaryAction(
        _ action: NowPlayingSecondaryAction,
        isAvailable: Bool,
        viewModel: NowPlayingViewModel,
        deps: DependencyContainer,
        navigationCoordinator: NavigationCoordinator,
        dismissNowPlaying: ViewportNowPlayingDismissal?,
        dismiss: DismissAction,
        reduceMotion: Bool,
        airPlayPresentation: AirPlayPresentationController,
        lastPlaylistQuickTarget: Playlist?,
        playlistActionRequest: Binding<PlaylistActionPresentationRequest?>,
        showingCustomizeSheet: Binding<Bool>
    ) {
        guard isAvailable else { return }
        if action == .airPlay {
            airPlayPresentation.present()
            return
        }
        if action == .customize {
            showingCustomizeSheet.wrappedValue = true
            return
        }
        guard let track = viewModel.playbackProjection.currentTrack else { return }
        func open(_ destination: NavigationCoordinator.Destination) {
            navigationCoordinator.navigateFromNowPlaying(to: destination)
            if let dismissNowPlaying {
                dismissNowPlaying()
            } else {
                dismiss()
            }
        }
        switch action {
        case .airPlay, .customize: break
        case .favorite: viewModel.toggleRating()
        case .addToPlaylist:
            playlistActionRequest.wrappedValue = PlaylistActionPresentationHost.request(
                for: [track], title: "Add to Playlist"
            )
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
        case .info: viewModel.toggleDrawer(.info, reduceMotion: reduceMotion)
        }
    }
}

private struct NowPlayingNavigationGlyph: View {
    let symbol: String
    let size: CGFloat
    let isActive: Bool
    @Environment(\.nowPlayingHasAccent) private var hasAccent
    @Environment(\.nowPlayingAccentColor) private var nowPlayingAccentColor
    @Environment(\.nowPlayingAccentState) private var accentState
    @Environment(\.self) private var environment

    var body: some View {
        let accent = EnsembleDesign.Color.accent
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(
                isActive
                    ? activeForeground
                    : (hasAccent ? accent : EnsembleDesign.Color.primaryText)
            )
    }

    private var activeForeground: Color {
        let fill =
            nowPlayingAccentColor
            ?? accentState.map { Color(.sRGBLinear, red: $0.color.red, green: $0.color.green, blue: $0.color.blue) }
            ?? EnsembleDesign.Color.accent
        return fill.nowPlayingLabelColor(in: environment)
    }
}

private struct NowPlayingAirPlayBarButton: View {
    @Environment(\.nowPlayingAccentState) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let color = state?.color ?? ArtworkPalette.RGB(red: 1, green: 1, blue: 1)
        let hasAccent = state?.hasAccent == true
        let duration = state?.duration ?? 0
        NowPlayingAnimatedAirPlayButton(
            red: color.red,
            green: color.green,
            blue: color.blue,
            hasAccent: hasAccent
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: duration), value: color)
    }
}

@Animatable
private struct NowPlayingAnimatedAirPlayButton: View {
    var red: Double
    var green: Double
    var blue: Double
    @AnimatableIgnored var hasAccent: Bool

    var body: some View {
        let accent = Color(.sRGBLinear, red: red, green: green, blue: blue)
        AirPlayButton(
            tintColor: hasAccent ? accent.opacity(0.82) : nil,
            activeTintColor: hasAccent ? accent : nil
        )
        .accessibilityLabel("AirPlay")
    }
}

private struct NowPlayingSecondaryBarGlyph: View {
    let symbol: String
    let size: CGFloat
    let isActive: Bool
    @Environment(\.nowPlayingHasAccent) private var hasAccent

    var body: some View {
        let inactive = hasAccent ? EnsembleDesign.Color.accent.opacity(0.82) : EnsembleDesign.Color.primaryText
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(isActive ? EnsembleDesign.Color.accent : inactive)
    }
}

private struct NowPlayingOverflowGlyph: View {
    let size: CGFloat
    @Environment(\.nowPlayingHasAccent) private var hasAccent

    var body: some View {
        Image(systemName: EnsembleDesign.Icon.more)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(
                hasAccent ? EnsembleDesign.Color.accent.opacity(0.82) : EnsembleDesign.Color.primaryText
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
    }
}

private struct NowPlayingOverflowMenu: View {
    let viewModel: NowPlayingViewModel
    let foldedActions: [NowPlayingSecondaryAction]
    let recentPlaylistTitle: String?
    let lastPlaylistQuickTarget: Playlist?
    let glyphSize: CGFloat
    let airPlayPresentation: AirPlayPresentationController
    @Binding var playlistActionRequest: PlaylistActionPresentationRequest?
    @Binding var showingCustomizeSheet: Bool
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(\.dismissViewportNowPlaying) private var dismissNowPlaying
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var playbackProjection: NowPlayingPlaybackProjection { viewModel.playbackProjection }
    private var ratingProjection: NowPlayingRatingProjection { viewModel.ratingProjection }

    var body: some View {
        #if os(iOS)
        menu
            .overlay {
                NowPlayingOverflowGlyph(size: glyphSize)
                    .nowPlayingAccentScope()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        #else
        menu
        #endif
    }

    private var menu: some View {
        Menu {
            ForEach(NowPlayingSecondaryMenuSection.allCases) { section in
                let actions = section.actions(folded: foldedActions)
                if section == .share {
                    Menu {
                        ForEach(actions) { overflowRow($0) }
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                } else {
                    Section {
                        ForEach(actions) { action in
                            if action == .favorite,
                                let track = playbackProjection.currentTrack,
                                let rating = MediaRatingControl(track: track, nowPlayingVM: viewModel)
                            {
                                MediaRatingMenuRow(control: rating)
                            } else {
                                overflowRow(action)
                            }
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
            }
        } label: {
            #if os(iOS)
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            #else
            NowPlayingOverflowGlyph(size: glyphSize)
                .nowPlayingAccentScope()
            #endif
        }
        .menuOrder(.fixed)
        .nowPlayingBarButtonStyle()
        .accessibilityLabel("More Actions")
        .accessibilityIdentifier("nowPlaying.secondary.overflow")
    }

    private func isAvailable(_ action: NowPlayingSecondaryAction) -> Bool {
        action.isAvailable(
            for: playbackProjection.currentTrack,
            isFavorited: ratingProjection.currentRating != .unrated,
            canAddToLibrary: playbackProjection.currentTrack.map(viewModel.canAddTrackToLibrary) ?? false,
            hasRecentPlaylist: recentPlaylistTitle != nil
        )
    }

    private func overflowRow(_ action: NowPlayingSecondaryAction) -> some View {
        Button {
            NowPlayingBar.performSecondaryAction(
                action,
                isAvailable: isAvailable(action),
                viewModel: viewModel,
                deps: deps,
                navigationCoordinator: navigationCoordinator,
                dismissNowPlaying: dismissNowPlaying,
                dismiss: dismiss,
                reduceMotion: reduceMotion,
                airPlayPresentation: airPlayPresentation,
                lastPlaylistQuickTarget: lastPlaylistQuickTarget,
                playlistActionRequest: $playlistActionRequest,
                showingCustomizeSheet: $showingCustomizeSheet
            )
        } label: {
            menuLabel(action)
        }
        .disabled(!isAvailable(action))
    }

    @ViewBuilder
    private func menuLabel(_ action: NowPlayingSecondaryAction) -> some View {
        switch action {
        case .airPlay: Label("AirPlay…", systemImage: action.systemImage)
        case .addToPlaylist: MediaActionLabel(kind: .addToPlaylist)
        case .addToRecentPlaylist:
            Label(
                "Add to \(recentPlaylistTitle ?? String(localized: "Recent Playlist"))", systemImage: action.systemImage
            )
        case .addToLibrary: MediaActionLabel(kind: .addToLibrary)
        case .goToAlbum: MediaActionLabel(kind: .goToAlbum)
        case .goToArtist: MediaActionLabel(kind: .goToArtist)
        case .shareEnsembleLink: Label("Ensemble Link", systemImage: action.systemImage)
        case .shareLink: Label("Streaming Link", systemImage: action.systemImage)
        case .shareAudioFile: Label("Audio File", systemImage: action.systemImage)
        default: Label(action.title, systemImage: action.systemImage)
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
    fileprivate func barGlass<S: Shape>(_ shape: S, fill: Color? = nil) -> some View {
        if let fill {
            background(fill, in: shape)
        } else if #available(iOS 26, macOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(EnsembleDesign.Material.Role.floatingControl.fallbackMaterial, in: shape)
        }
    }
}
#endif
