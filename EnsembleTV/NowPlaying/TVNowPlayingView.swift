import EnsembleCore
import EnsembleUI
import OSLog
import SwiftUI
import UIKit

enum TVNowPlayingFocus: Hashable {
    case scrubber, shuffle, previous, playPause, next, repeatMode
    case favorite, more
    case panel(NowPlayingPanelPage)
    case browse
    case wake
}

/// Settings > Now Playing > Ambient Mode After. The UI tests override it with `-ambientDelay <seconds>`.
enum TVAmbientDelay {
    static let key = "ambientDelay"
    static let defaultSeconds = 300
    static let options: [(seconds: Int, title: String)] = [(30, "30 Seconds"), (60, "1 Minute"), (300, "5 Minutes")]
}

/// tvOS Now Playing: controls on the left, the shared Queue, Lyrics and Info panels on the right, the
/// shared backdrop behind. After an idle delay it fades to ambient mode.
///
/// The visualizers run only while the screen is engaged (focus is inside it) and audio plays, so a
/// screen that is shown but not focused costs nothing. Ambient mode is entered only from here.
struct TVNowPlayingView: View {
    let viewModel: NowPlayingViewModel
    let onBrowse: () -> Void

    @FocusState private var focus: TVNowPlayingFocus?
    @State private var lastFocus: TVNowPlayingFocus?
    @State private var page = NowPlayingPanelPage.queue
    @State private var isAmbient = false
    @State private var lastInteraction = Date()
    @State private var idleTimerDisabled = false
    /// Focus on a queue row, which the shared card does not bind, still counts as inside the screen.
    @FocusState private var isPanelFocused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(TVAmbientDelay.key) private var ambientSeconds = TVAmbientDelay.defaultSeconds

    private var playback: NowPlayingPlaybackProjection { viewModel.playbackProjection }
    private var isEngaged: Bool { focus != nil || isPanelFocused }
    /// Released when the scene leaves the foreground (Home), re-taken on return.
    private var holdsScreen: Bool { isAmbient && playback.isPlaying && scenePhase == .active }
    private var canStartAmbient: Bool {
        if case .failed = playback.playbackState { return false }
        return playback.hasCurrentTrack
    }

    var body: some View {
        ZStack {
            if let track = playback.currentTrack {
                if !isAmbient {
                    HStack(alignment: .top, spacing: 80) {
                        TVNowPlayingControls(
                            viewModel: viewModel,
                            track: track,
                            focus: $focus,
                            startAmbient: startAmbient,
                            onInteraction: noteInteraction
                        )
                        .frame(width: 760)
                        .focusSection()

                        TVNowPlayingPanels(viewModel: viewModel, page: $page, focus: $focus)
                            // While scrubbing, left and right must seek rather than move focus into the panel.
                            .disabled(focus == .scrubber)
                            .focused($isPanelFocused)
                            .focusSection()
                    }
                    .padding(.horizontal, 80)
                    .padding(.vertical, 48)
                    // Moving between queue rows changes no focus state, so every move counts as interaction.
                    .onMoveCommand { _ in noteInteraction() }
                    .transition(.opacity)
                } else {
                    TVAmbientOverlay(viewModel: viewModel, track: track)
                        .transition(.opacity)
                    // Invisible focus target: it catches the first click or swipe and wakes the controls.
                    Button(action: wake) { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                        .buttonStyle(TVWakeButtonStyle())
                        .focused($focus, equals: .wake)
                        .onMoveCommand { _ in wake() }
                        // On the wake target only: an onExitCommand anywhere else, even with a nil action,
                        // would swallow Back, which must reach the tab bar.
                        .onExitCommand(perform: wake)
                        .accessibilityIdentifier("nowPlaying.wake")
                        // The UI tests read the screen-saver hold from here.
                        .accessibilityValue(idleTimerDisabled ? "idle timer off" : "idle timer on")
                }
            } else {
                EnsembleStateScaffold(
                    kind: .empty,
                    title: "Nothing Playing",
                    message: "Play an album, playlist or song and it shows up here.",
                    iconSystemName: "waveform"
                ) {
                    Button("Browse Library", action: onBrowse)
                        .focused($focus, equals: .browse)
                        .accessibilityIdentifier("nowPlaying.browse")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            NowPlayingBackdrop(
                viewModel: viewModel,
                consumer: .tvNowPlaying,
                activeContentMaxWidth: nil,
                forceDarkPresentation: true,
                isLive: isEngaged && playback.isPlaying,
                isAmbient: isAmbient
            )
        }
        .animation(.easeInOut(duration: 1.2), value: isAmbient)
        .defaultFocus($focus, playback.hasCurrentTrack ? .playPause : .browse)
        .onPlayPauseCommand {
            viewModel.togglePlayPause()
            if !isAmbient { noteInteraction() }
        }
        .onChange(of: focus) { oldValue, newValue in
            if newValue != .wake { noteInteraction() }
            // Down from the tab bar enters on the default control, not on whichever one is nearest. A menu
            // closing hands focus back to the control that opened it, which stays where it was.
            let target: TVNowPlayingFocus = playback.hasCurrentTrack ? .playPause : .browse
            if oldValue == nil, let newValue, newValue != lastFocus, newValue != target, newValue != .wake { focus = target }
            if let newValue { lastFocus = newValue }
        }
        // Ambient mode with music playing replaces the screen saver; paused, the system may take over.
        .onChange(of: holdsScreen, initial: true) { _, holdsScreen in setIdleTimerDisabled(holdsScreen) }
        .onDisappear {
            setIdleTimerDisabled(false)
            isAmbient = false
        }
        .task(id: isEngaged && !isAmbient && canStartAmbient) { await watchForIdle() }
        .preferredColorScheme(.dark)
    }

    /// Sleeps until the idle deadline; any interaction moves the deadline, so the loop re-checks.
    private func watchForIdle() async {
        guard isEngaged, !isAmbient, canStartAmbient else { return }
        let delay = TimeInterval(ambientSeconds)
        while !Task.isCancelled {
            let remaining = delay - Date().timeIntervalSince(lastInteraction)
            if remaining <= 0 { return startAmbient() }
            try? await Task.sleep(for: .seconds(remaining))
        }
    }

    private func setIdleTimerDisabled(_ disabled: Bool) {
        idleTimerDisabled = disabled
        UIApplication.shared.isIdleTimerDisabled = disabled
    }

    private func noteInteraction() { lastInteraction = Date() }

    private func startAmbient() {
        guard canStartAmbient else { return }
        TVRoot.logger.info("Ambient mode started")
        isAmbient = true
        // The wake target is inserted this frame; focus it on the next one.
        Task { focus = .wake }
    }

    private func wake() {
        isAmbient = false
        noteInteraction()
        // The controls are inserted this frame; move focus on the next one.
        Task { focus = .playPause }
    }
}

private struct TVWakeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// Queue, Lyrics and Info selector over the shared panels. Focus selects, as in tvOS Settings.
private struct TVNowPlayingPanels: View {
    let viewModel: NowPlayingViewModel
    @Binding var page: NowPlayingPanelPage
    var focus: FocusState<TVNowPlayingFocus?>.Binding
    @Environment(DependencyContainer.self) private var container

    private static let tabs: [NowPlayingPanelPage] = [.queue, .lyrics, .info]

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            HStack(spacing: 16) {
                ForEach(Self.tabs, id: \.self) { tab in
                    Button { page = tab } label: {
                        Text(tab.title())
                            .font(.callout.weight(page == tab ? .semibold : .regular))
                            .padding(.horizontal, 16)
                    }
                    .focused(focus, equals: .panel(tab))
                    .foregroundStyle(page == tab ? .primary : .secondary)
                    .accessibilityIdentifier("nowPlaying.panel.\(tab.title())")
                }
            }
            // Full width, so Up from anywhere in the panel finds the selector.
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
            .onChange(of: focus.wrappedValue) { oldValue, newValue in
                guard case let .panel(tab) = newValue else { return }
                if case .panel = oldValue {
                    page = tab  // moving along the selector selects
                } else if tab != page {
                    focus.wrappedValue = .panel(page)  // entering from below lands on the selected tab
                }
            }

            NowPlayingDetailPanel(
                viewModel: viewModel,
                currentPage: Binding(get: { page.rawValue }, set: { page = NowPlayingPanelPage(rawValue: $0) ?? .queue }),
                isLowPowerMode: container.powerStateMonitor.isLowPowerMode,
                showsLyricsTransportControls: false,
                keepsQueueAlwaysVisible: true
            )
        }
    }
}
