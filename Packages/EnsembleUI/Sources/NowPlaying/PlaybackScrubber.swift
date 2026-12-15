#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct PlaybackScrubber: View {
    enum Style {
        case nowPlaying
        case waveformOnly(color: Color, opacity: Double)
    }

    let playbackProjection: NowPlayingPlaybackProjection
    let style: Style
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.nowPlayingMetrics) private var m
    @Environment(\.nowPlayingAccentColor) private var nowPlayingAccentColor
    let seekToProgress: (Double) -> Void

    @State private var width: CGFloat = 0
    @State private var isDragging = false
    @State private var dragStartY: CGFloat = 0
    @State private var lastDragX: CGFloat = 0
    @State private var currentDragY: CGFloat = 0
    @State private var localProgress: Double = 0
    @State private var lastScrubRate: Double = 1
    @State private var waveformHeights: [Double] = []
    @State private var playbackProgress: Double = 0
    @State private var bufferedProgress: Double = 0
    @State private var playbackCurrentTime: TimeInterval = 0
    @State private var playbackDuration: TimeInterval = 0

    init(
        playbackProjection: NowPlayingPlaybackProjection,
        style: Style = .nowPlaying,
        seekToProgress: @escaping (Double) -> Void
    ) {
        self.playbackProjection = playbackProjection
        self.style = style
        self.seekToProgress = seekToProgress
        _waveformHeights = State(initialValue: playbackProjection.waveformHeights)
    }

    private var isLive: Bool { scenePhase != .background }
    private var captionFont: Font { .system(size: m.fontSizes.caption).monospacedDigit() }

    var body: some View {
        content
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                width = $0
            }
            .gesture(scrubberGesture(width: width))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Swipe up or down to seek")
        .accessibilityAdjustableAction(adjustScrubber)
        .onChange(of: scanLabel) { _, label in
            if let label { AccessibilityNotification.Announcement(label).post() }
        }
        .onAppear(perform: syncPlaybackSnapshot)
        .onChange(of: isLive) { _, isLive in
            guard isLive else { return }
            syncPlaybackSnapshot()
        }
        .onReceive(playbackProjection.waveformPublisher) { heights in
            guard isLive, waveformHeights != heights else { return }
            waveformHeights = heights
        }
        .onReceive(playbackProjection.progressPublisher) { progress in
            guard isLive, !isDragging, abs(playbackProgress - progress) > 0.0005 else { return }
            playbackProgress = progress
        }
        .onReceive(playbackProjection.bufferedProgressPublisher) { progress in
            guard isLive, abs(bufferedProgress - progress) > 0.0005 else { return }
            bufferedProgress = progress
        }
        .onReceive(playbackProjection.currentTimePublisher) { time in
            guard isLive, abs(playbackCurrentTime - time) > 0.05 else { return }
            playbackCurrentTime = time
        }
        .onReceive(playbackProjection.durationPublisher) { duration in
            guard isLive, abs(playbackDuration - duration) > 0.001 else { return }
            playbackDuration = duration
            }
    }

    @ViewBuilder
    private var content: some View {
        switch style {
        case .nowPlaying:
            VStack(spacing: m.scrubberLineSpacing) {
                waveform
                    .frame(height: m.waveformHeight)
                    .clipped()

                HStack(spacing: 4 * m.scale) {
                    Text(
                        isDragging
                            ? MediaFormatters.trackClock(localProgress * displayDuration)
                            : MediaFormatters.trackClock(playbackCurrentTime)
                    )
                    .lineLimit(1)
                    .fixedSize()

                    status
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .frame(maxWidth: .infinity)

                    Text(
                        isDragging
                            ? MediaFormatters.trackClock((1 - localProgress) * displayDuration)
                            : MediaFormatters.negativeTrackClock(max(0, displayDuration - playbackCurrentTime))
                    )
                    .lineLimit(1)
                    .fixedSize()
                }
                .font(captionFont)
                .foregroundStyle(EnsembleDesign.Color.secondaryText)
                .frame(height: m.captionLineHeight)
            }
            .frame(height: m.scrubberHeight)
        case .waveformOnly:
            waveform
        }
    }

    private var waveform: some View {
        GeometryReader { geometry in
            waveformContent(width: geometry.size.width)
        }
    }

    @ViewBuilder
    private var status: some View {
        if isDragging {
            scrubIndicator
        } else if let scanLabel {
            Text(scanLabel)
                .fontWeight(.semibold)
                .foregroundStyle(EnsembleDesign.Color.primaryText)
        } else if !playbackProjection.isPlaying, let reason = playbackProjection.playbackUnavailableReason {
            Text(reason)
        } else if playbackProjection.isSmartMixTransitionActive {
            Text("Mixing")
                .transition(.opacity)
        } else {
            Color.clear
        }
    }

    private var scanLabel: String? {
        switch playbackProjection.scanStatus {
        case .forward2x: String(localized: "2×")
        case .forward4x: String(localized: "4×")
        case .rewinding: String(localized: "Rewinding")
        case nil: nil
        }
    }

    private var accessibilityValue: String {
        let time = MediaFormatters.trackClock(accessibilityProgress * displayDuration)
        guard let scanLabel else { return time }
        return String(localized: "\(time), \(scanLabel)")
    }

    private var displayDuration: TimeInterval {
        max(0, playbackDuration)
    }

    private var accessibilityProgress: Double {
        isDragging ? localProgress : playbackProgress
    }

    private func adjustScrubber(_ direction: AccessibilityAdjustmentDirection) {
        guard displayDuration > 0 else { return }

        let adjustedProgress: Double
        switch direction {
        case .increment:
            adjustedProgress = min(1, accessibilityProgress + 0.05)
        case .decrement:
            adjustedProgress = max(0, accessibilityProgress - 0.05)
        @unknown default:
            return
        }

        localProgress = adjustedProgress
        seekToProgress(adjustedProgress)
    }

    private func scrubberGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let width = max(width, 1)
                if !isDragging {
                    isDragging = true
                    dragStartY = value.location.y
                    lastDragX = value.location.x
                    localProgress = max(0, min(1, value.location.x / width))
                }

                currentDragY = value.location.y
                let scrubRate = scrubRate(verticalDistance: abs(currentDragY - dragStartY))
                if scrubRate != lastScrubRate {
                    #if os(iOS)
                    UISelectionFeedbackGenerator().selectionChanged()
                    #endif
                    lastScrubRate = scrubRate
                }

                let progressChange = ((value.location.x - lastDragX) / width) * scrubRate
                localProgress = max(0, min(1, localProgress + progressChange))
                lastDragX = value.location.x
            }
            .onEnded { _ in
                seekToProgress(localProgress)
                isDragging = false
            }
    }

    private func waveformContent(width: CGFloat) -> some View {
        let appearance = waveformAppearance
        return WaveformView(
            progress: isDragging ? localProgress : playbackProgress,
            bufferedProgress: bufferedProgress,
            color: appearance.color,
            heights: waveformHeights
        )
        .frame(width: width)
        .opacity(appearance.opacity)
    }

    private var waveformAppearance: (color: Color, opacity: Double) {
        switch style {
        case .nowPlaying:
            (nowPlayingAccentColor ?? EnsembleDesign.Color.primaryText, EnsembleScaffold.NowPlaying.waveformOpacity)
        case let .waveformOnly(color, opacity):
            (color, opacity)
        }
    }

    private var scrubIndicator: some View {
        let isMovingUp = currentDragY < dragStartY
        let verticalDistance = abs(currentDragY - dragStartY)
        let isMaxFine = verticalDistance >= EnsembleScaffold.NowPlaying.scrubFineDistance

        return HStack(spacing: EnsembleScaffold.NowPlaying.scrubIndicatorSpacing) {
            Image(
                systemName: isMaxFine
                    ? EnsembleDesign.Icon.scrubFine
                    : (isMovingUp ? EnsembleDesign.Icon.scrubUp : EnsembleDesign.Icon.scrubDown)
            )

            Text(scrubLabel(verticalDistance: verticalDistance))
        }
        .transition(.opacity)
    }

    private func syncPlaybackSnapshot() {
        waveformHeights = playbackProjection.waveformHeights
        playbackProgress = playbackProjection.progress
        bufferedProgress = playbackProjection.bufferedProgress
        playbackCurrentTime = playbackProjection.currentTime
        playbackDuration = playbackProjection.scrubberDuration
    }

    private func scrubRate(verticalDistance: CGFloat) -> Double {
        switch verticalDistance {
        case 0..<EnsembleScaffold.NowPlaying.scrubFullSpeedDistance:
            return 1
        case EnsembleScaffold.NowPlaying.scrubFullSpeedDistance..<EnsembleScaffold.NowPlaying.scrubHalfSpeedDistance:
            return EnsembleScaffold.NowPlaying.scrubHalfRate
        case EnsembleScaffold.NowPlaying.scrubHalfSpeedDistance..<EnsembleScaffold.NowPlaying.scrubFineDistance:
            return EnsembleScaffold.NowPlaying.scrubQuarterRate
        default:
            return EnsembleScaffold.NowPlaying.scrubFineRate
        }
    }

    private func scrubLabel(verticalDistance: CGFloat) -> String {
        switch verticalDistance {
        case 0..<EnsembleScaffold.NowPlaying.scrubFullSpeedDistance:
            return "Hi-Speed Scrubbing"
        case EnsembleScaffold.NowPlaying.scrubFullSpeedDistance..<EnsembleScaffold.NowPlaying.scrubHalfSpeedDistance:
            return "Half-Speed Scrubbing"
        case EnsembleScaffold.NowPlaying.scrubHalfSpeedDistance..<EnsembleScaffold.NowPlaying.scrubFineDistance:
            return "Quarter-Speed Scrubbing"
        default:
            return "Fine Scrubbing"
        }
    }
}
#endif
