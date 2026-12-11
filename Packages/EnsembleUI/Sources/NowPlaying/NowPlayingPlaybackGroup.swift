#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import EnsembleSupport
import SwiftUI

struct NowPlayingPlaybackGroup: View {
    let viewModel: NowPlayingViewModel
    private let playbackProjection: NowPlayingPlaybackProjection
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.nowPlayingMetrics) private var m
    @Environment(\.nowPlayingHasAccent) private var hasAccent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showLoadingIndicator = false
    @State private var wasPlayingBeforeTransition = false
    @State private var loadingIndicatorDelay: Debouncer?

    init(viewModel: NowPlayingViewModel) {
        self.viewModel = viewModel
        self.playbackProjection = viewModel.playbackProjection
    }

    var body: some View {
        VStack(spacing: m.playbackSpacing) {
            scrubber
            transportRow
        }
        .disabled(!playbackProjection.hasCurrentTrack)
        .opacity(playbackProjection.hasCurrentTrack ? 1 : EnsembleScaffold.NowPlaying.disabledControlsOpacity)
        .foregroundStyle(hasAccent ? EnsembleDesign.Color.accent : EnsembleDesign.Color.primaryText)
        .chromelessMediaControlButton()
    }

    private var scrubber: some View {
        PlaybackScrubber(
            playbackProjection: playbackProjection,
            track: playbackProjection.currentTrack,
            seekToProgress: viewModel.seekToProgress
        )
        .frame(width: m.column)
    }

    private var transportRow: some View {
        HStack(spacing: 0) {
            transportButton(
                playbackProjection.repeatMode.icon,
                size: m.auxGlyph,
                isActive: playbackProjection.repeatMode.isActive,
                label: "Repeat",
                value: repeatAccessibilityValue,
                alignment: .leading,
                action: viewModel.cycleRepeatMode
            )
            Spacer(minLength: 0)
            NowPlayingScanButton(
                viewModel: viewModel, direction: .backward, symbol: EnsembleDesign.Icon.previous,
                label: "Previous", skip: viewModel.previous
            )
            Spacer(minLength: 0)
            playPauseButton
            Spacer(minLength: 0)
            NowPlayingScanButton(
                viewModel: viewModel, direction: .forward, symbol: EnsembleDesign.Icon.forward,
                label: "Next", skip: viewModel.next
            )
            Spacer(minLength: 0)
            transportButton(
                EnsembleDesign.Icon.shuffle,
                size: m.auxGlyph,
                isActive: playbackProjection.isShuffleEnabled,
                label: "Shuffle",
                value: playbackProjection.isShuffleEnabled ? "On" : "Off",
                alignment: .trailing,
                action: viewModel.toggleShuffle
            )
        }
        .frame(width: m.column, height: m.transportHeight)
    }

    private func transportButton(
        _ symbol: String,
        size: CGFloat,
        isActive: Bool = false,
        label: String,
        value: String = "",
        alignment: Alignment = .center,
        action: @escaping () -> Void
    ) -> some View {
        let activeColor = hasAccent ? EnsembleDesign.Color.accent : EnsembleDesign.Color.primaryText
        let inactiveColor = activeColor.opacity(EnsembleScaffold.NowPlaying.inactiveControlOpacity)
        let backdropDiameter = 36 * min(m.scale, 1.15)
        let toggleAnimation: Animation =
            reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.25, dampingFraction: 0.55)
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(isActive ? activeColor : inactiveColor)
                .frame(width: backdropDiameter, height: backdropDiameter)
                .background {
                    Circle()
                        .fill(activeColor.opacity(0.18))
                        .scaleEffect(reduceMotion || isActive ? 1 : 0.72)
                        .opacity(isActive ? 1 : 0)
                }
                .animation(toggleAnimation, value: isActive)
                .frame(minWidth: 44, minHeight: 44, alignment: alignment)
                .contentShape(Rectangle())
        }
        .buttonStyle(NowPlayingPressStyle())
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    private var playPauseButton: some View {
        let canStart = playbackProjection.isPlaying || playbackProjection.isCurrentTrackPlayable
        return Button(action: viewModel.togglePlayPause) {
            ZStack {
                if showLoadingIndicator {
                    ProgressView()
                        .progressViewStyle(
                            CircularProgressViewStyle(
                                tint: hasAccent ? EnsembleDesign.Color.accent : EnsembleDesign.Color.primaryText
                            )
                        )
                        .scaleEffect(EnsembleScaffold.NowPlaying.loadingIndicatorScale)
                } else {
                    Image(systemName: shouldShowPauseIcon ? EnsembleDesign.Icon.pause : EnsembleDesign.Icon.play)
                        .font(.system(size: m.playGlyph, weight: .semibold))
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: shouldShowPauseIcon)
                }
            }
            .frame(minWidth: 64, minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(NowPlayingPressStyle())
        .accessibilityLabel(shouldShowPauseIcon ? "Pause" : "Play")
        .accessibilityHint(canStart ? "" : playbackProjection.playbackUnavailableReason ?? "")
        .disabled(!canStart)
        .opacity(canStart ? 1 : 0.4)
        .onChange(of: playbackProjection.playbackState, initial: true) { _, state in
            updateLoadingIndicator(for: state)
        }
    }

    private var shouldShowPauseIcon: Bool {
        playbackProjection.isPlaying
            || ((playbackProjection.playbackState == .loading || playbackProjection.playbackState == .buffering)
                && wasPlayingBeforeTransition)
    }

    private var repeatAccessibilityValue: String {
        switch playbackProjection.repeatMode {
        case .off: return "Off"
        case .all: return "All"
        case .one: return "One"
        }
    }

    private func updateLoadingIndicator(for state: PlaybackState) {
        let delay =
            loadingIndicatorDelay
            ?? Debouncer(
                delay: EnsembleScaffold.NowPlaying.loadingIndicatorDelay,
                clock: dependencies.clock
            )
        loadingIndicatorDelay = delay
        if state == .loading || state == .buffering {
            delay.schedule { showLoadingIndicator = true }
        } else {
            delay.cancel()
            showLoadingIndicator = false
            wasPlayingBeforeTransition = (state == .playing)
        }
    }
}
private struct NowPlayingScanButton: View {
    let viewModel: NowPlayingViewModel
    let direction: PlaybackScanDirection
    let symbol: String
    let label: String
    let skip: () -> Void
    @Environment(\.nowPlayingMetrics) private var m
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(DependencyContainer.self) private var dependencies
    @State private var scanDelay: Debouncer?
    @State private var isPressed = false
    @State private var didScan = false
    @State private var isScanning = false
    @State private var skipCount = 0

    var body: some View {
        Button {
            stopScanning()
            if !didScan { performSkip() }
        } label: {
            skipGlyph
                .font(.system(size: m.skipGlyph, weight: .semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(NowPlayingPressStyle(onPressChanged: handlePress))
        .accessibilityLabel(label)
        .accessibilityAction { if isEnabled { performSkip() } }
        .onDisappear(perform: stopScanning)
        .onChange(of: isEnabled) { if !isEnabled { stopScanning() } }
        .onChange(of: scenePhase) { if scenePhase != .active { stopScanning() } }
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .light), trigger: isScanning) { _, scanning in scanning }
        #endif
    }

    @ViewBuilder
    private var skipGlyph: some View {
        if reduceMotion {
            Image(systemName: symbol)
        } else {
            let nudge: CGFloat = direction == .forward ? 3 : -3
            Image(systemName: symbol)
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: skipCount) { glyph, offset in
                    glyph.offset(x: offset)
                } keyframes: { _ in
                    CubicKeyframe(nudge, duration: 0.09)
                    CubicKeyframe(0, duration: 0.16)
                }
        }
    }

    private func performSkip() {
        if !reduceMotion { skipCount &+= 1 }
        skip()
    }

    private func handlePress(_ pressed: Bool) {
        guard pressed else {
            stopScanning()
            return
        }
        isPressed = true
        didScan = false
        let delay = scanDelay ?? Debouncer(delay: .milliseconds(350), clock: dependencies.clock)
        scanDelay = delay
        delay.schedule {
            guard isPressed, isEnabled, scenePhase == .active,
                viewModel.beginScanning(direction)
            else { return }
            didScan = true
            isScanning = true
        }
    }

    private func stopScanning() {
        isPressed = false
        scanDelay?.cancel()
        guard isScanning else { return }
        isScanning = false
        viewModel.endScanning()
    }
}
#endif
