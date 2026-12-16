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

    private struct ScrubDrag {
        var queueItemID: String?
        let startY: CGFloat
        var lastLocation: CGPoint
        var progress: Double
        var rate: Double = 1
    }

    let viewModel: NowPlayingViewModel
    let style: Style
    private var playbackProjection: NowPlayingPlaybackProjection { viewModel.playbackProjection }
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.nowPlayingMetrics) private var m
    @Environment(\.nowPlayingAccentColor) private var nowPlayingAccentColor

    @State private var width: CGFloat = 0
    @GestureState private var isGestureActive = false
    @State private var drag: ScrubDrag?
    @State private var waveformHeights: [Double] = []
    @State private var playbackProgress: Double = 0
    @State private var bufferedProgress: Double = 0
    @State private var playbackCurrentTime: TimeInterval = 0
    @State private var playbackDuration: TimeInterval = 0

    init(
        viewModel: NowPlayingViewModel,
        style: Style = .nowPlaying
    ) {
        self.viewModel = viewModel
        self.style = style
        _waveformHeights = State(initialValue: viewModel.playbackProjection.waveformHeights)
    }

    private var isLive: Bool { scenePhase != .background }
    private var captionFont: Font { .system(size: m.fontSizes.caption).monospacedDigit() }
    private var activeDrag: ScrubDrag? {
        guard isGestureActive, let drag, let id = drag.queueItemID,
            id == viewModel.queueProjection.currentQueueItem?.id
        else { return nil }
        return drag
    }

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
            .onChange(of: isGestureActive) { _, active in
                if !active { drag = nil }
            }
            .onChange(of: viewModel.queueProjection.currentQueueItem?.id) { _, id in
                if drag?.queueItemID != id { drag?.queueItemID = nil }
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
                guard isLive, abs(playbackProgress - progress) > 0.0005 else { return }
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
            let dragProgress = activeDrag?.progress
            VStack(spacing: m.scrubberLineSpacing) {
                waveform
                    .frame(height: m.waveformHeight)
                    .clipped()

                HStack(spacing: 4 * m.scale) {
                    Text(
                        MediaFormatters.trackClock(dragProgress.map { $0 * displayDuration } ?? playbackCurrentTime)
                    )
                    .lineLimit(1)
                    .fixedSize()

                    status
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .frame(maxWidth: .infinity)

                    Text(
                        dragProgress.map { MediaFormatters.trackClock((1 - $0) * displayDuration) }
                            ?? MediaFormatters.negativeTrackClock(max(0, displayDuration - playbackCurrentTime))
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
                .frame(height: EnsembleScaffold.MiniPlayer.waveformHeight)
                .frame(height: EnsembleScaffold.MiniPlayer.waveformTouchSize)
        }
    }

    private var waveform: some View {
        GeometryReader { geometry in
            waveformContent(width: geometry.size.width)
        }
    }

    @ViewBuilder
    private var status: some View {
        if let activeDrag {
            scrubIndicator(for: activeDrag)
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
        activeDrag?.progress ?? playbackProgress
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

        viewModel.seekToProgress(adjustedProgress)
    }

    private func scrubberGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isGestureActive) { _, active, _ in
                active = true
            }
            .onChanged { value in
                let width = max(width, 1)
                let id = viewModel.currentQueueItemID
                var drag =
                    self.drag
                    ?? ScrubDrag(
                        queueItemID: id,
                        startY: value.location.y,
                        lastLocation: value.location,
                        progress: max(0, min(1, value.location.x / width))
                    )
                guard let id, drag.queueItemID == id else {
                    drag.queueItemID = nil
                    self.drag = drag
                    return
                }

                let rate = scrubRate(verticalDistance: abs(value.location.y - drag.startY))
                if rate != drag.rate {
                    #if os(iOS)
                    UISelectionFeedbackGenerator().selectionChanged()
                    #endif
                }

                let progressChange = ((value.location.x - drag.lastLocation.x) / width) * rate
                drag.progress = max(0, min(1, drag.progress + progressChange))
                drag.lastLocation = value.location
                drag.rate = rate
                self.drag = drag
            }
            .onEnded { _ in
                defer { drag = nil }
                guard let drag, let id = drag.queueItemID, id == viewModel.currentQueueItemID else { return }
                viewModel.seekToProgress(drag.progress)
            }
    }

    private func waveformContent(width: CGFloat) -> some View {
        let appearance = waveformAppearance
        return WaveformView(
            progress: accessibilityProgress,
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
            (nowPlayingAccentColor, EnsembleScaffold.NowPlaying.waveformOpacity)
        case let .waveformOnly(color, opacity):
            (color, opacity)
        }
    }

    private func scrubIndicator(for drag: ScrubDrag) -> some View {
        let isMovingUp = drag.lastLocation.y < drag.startY
        let verticalDistance = abs(drag.lastLocation.y - drag.startY)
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
