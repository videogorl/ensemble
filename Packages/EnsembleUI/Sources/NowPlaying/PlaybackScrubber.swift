#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct PlaybackScrubber: View {
    let playbackProjection: NowPlayingPlaybackProjection
    let track: Track?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.nowPlayingMetrics) private var m
    @ScaledMetric(relativeTo: .caption) private var captionBase: CGFloat = 12
    let seekToProgress: (Double) -> Void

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

    private var isLive: Bool { scenePhase != .background }
    private var captionFont: Font { .system(size: captionBase * m.scale).monospacedDigit() }

    var body: some View {
        VStack(spacing: 6 * m.scale) {
            GeometryReader { geometry in
                waveformContent(width: geometry.size.width)
            }
            .frame(height: m.waveformHeight)
            .clipped()

            HStack {
                Text(
                    isDragging
                        ? MediaFormatters.trackClock(localProgress * displayDuration)
                        : MediaFormatters.trackClock(playbackCurrentTime)
                )
                .font(captionFont)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)

                if isDragging {
                    scrubIndicator
                } else if let scanLabel {
                    Text(scanLabel)
                        .font(captionFont.weight(.semibold))
                        .foregroundStyle(EnsembleDesign.Color.primaryText)
                } else if !playbackProjection.isPlaying, let reason = playbackProjection.playbackUnavailableReason {
                    Text(reason)
                        .font(captionFont)
                        .foregroundStyle(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1)
                } else if playbackProjection.isSmartMixTransitionActive {
                    Text("Mixing")
                        .font(EnsembleDesign.Typography.statusBadgeIcon)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .transition(.opacity)
                }

                Text(
                    isDragging
                        ? MediaFormatters.trackClock((1 - localProgress) * displayDuration)
                        : MediaFormatters.negativeTrackClock(max(0, displayDuration - playbackCurrentTime))
                )
                .font(captionFont)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .gesture(scrubberGesture(width: m.column))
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

    @ViewBuilder
    private func waveformContent(width: CGFloat) -> some View {
        let waveform = WaveformView(
            progress: isDragging ? localProgress : playbackProgress,
            bufferedProgress: bufferedProgress,
            color: EnsembleDesign.Color.primaryText,
            heights: waveformHeights
        )
        .frame(width: width)
        .opacity(EnsembleScaffold.NowPlaying.waveformOpacity)

        waveform
            .id(track?.playbackIdentity)
            .transition(.opacity)
            .animation(.easeInOut, value: track?.playbackIdentity)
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
            .font(EnsembleDesign.Typography.statusBadgeIcon)
            .foregroundColor(EnsembleDesign.Color.secondaryText)

            Text(scrubLabel(verticalDistance: verticalDistance))
                .font(EnsembleDesign.Typography.statusBadgeIcon)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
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
