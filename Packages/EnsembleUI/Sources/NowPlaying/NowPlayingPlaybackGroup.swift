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
    @State private var showLoadingIndicator = false
    @State private var wasPlayingBeforeTransition = false
    @State private var loadingIndicatorDelay: Debouncer?

    init(viewModel: NowPlayingViewModel) {
        self.viewModel = viewModel
        self.playbackProjection = viewModel.playbackProjection
    }

    var body: some View {
        VStack(spacing: m.playbackGroupSpacing) {
            PlaybackScrubber(
                playbackProjection: playbackProjection,
                track: playbackProjection.currentTrack,
                seekToProgress: viewModel.seekToProgress
            )
            .frame(width: m.column, height: m.scrubberHeight)

            transportRow
        }
        .disabled(!playbackProjection.hasCurrentTrack)
        .opacity(playbackProjection.hasCurrentTrack ? 1 : EnsembleScaffold.NowPlaying.disabledControlsOpacity)
        .foregroundStyle(EnsembleDesign.Color.primaryText)
        .chromelessMediaControlButton()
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
            transportButton(
                EnsembleDesign.Icon.previous, size: m.skipGlyph, label: "Previous", action: viewModel.previous)
            Spacer(minLength: 0)
            playPauseButton
            Spacer(minLength: 0)
            transportButton(EnsembleDesign.Icon.forward, size: m.skipGlyph, label: "Next", action: viewModel.next)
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
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(isActive ? EnsembleDesign.Color.accent : EnsembleDesign.Color.primaryText)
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
                        .progressViewStyle(CircularProgressViewStyle(tint: EnsembleDesign.Color.primaryText))
                        .scaleEffect(EnsembleScaffold.NowPlaying.loadingIndicatorScale)
                } else {
                    Image(systemName: shouldShowPauseIcon ? EnsembleDesign.Icon.pause : EnsembleDesign.Icon.play)
                        .font(.system(size: m.playGlyph, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .animation(.default, value: shouldShowPauseIcon)
                }
            }
            .frame(minWidth: 64, minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(NowPlayingPressStyle())
        .accessibilityLabel(shouldShowPauseIcon ? "Pause" : "Play")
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
#endif
