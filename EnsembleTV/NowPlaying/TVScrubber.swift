import EnsembleCore
import EnsembleUI
import GameController
import SwiftUI

/// Focusable scrubber, replacing the iPhone's drag gesture. Remote left and right click seek 10 s; swipes
/// on the touch surface scrub continuously while it has focus.
struct TVScrubber: View {
    let viewModel: NowPlayingViewModel
    let accent: Color
    let isFocused: Bool
    let onInteraction: () -> Void

    @State private var time: TimeInterval = 0
    @State private var duration: TimeInterval = 0
    @State private var nudge: String?
    /// Position under the finger while swiping; the seek is committed when the finger lifts.
    @State private var swipeProgress: Double?
    @State private var touch = TouchSurface()
    @State private var nudgeTask: Task<Void, Never>?

    private var progress: Double { swipeProgress ?? (duration > 0 ? min(1, time / duration) : 0) }
    private var shownTime: TimeInterval { swipeProgress.map { $0 * duration } ?? time }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(isFocused ? accent : .white.opacity(0.85))
                        .frame(width: max(0, geometry.size.width * progress))
                    if isFocused {
                        Circle().fill(.white)
                            .frame(width: 28, height: 28)
                            .offset(x: geometry.size.width * progress - 14)
                            .shadow(radius: 6)
                    }
                }
            }
            .frame(height: isFocused ? 16 : 8)
            HStack {
                Text(MediaFormatters.trackClock(shownTime))
                Spacer()
                if let nudge { Text(nudge).foregroundStyle(accent).transition(.opacity) }
                Spacer()
                Text(MediaFormatters.negativeTrackClock(max(0, duration - shownTime)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 12)
        .scaleEffect(isFocused ? 1.03 : 1)
        .animation(.easeOut(duration: 0.2), value: isFocused)
        .onMoveCommand { direction in
            switch direction {
            case .left: nudge(-10)
            case .right: nudge(10)
            default: break
            }
        }
        .onChange(of: isFocused) { _, isFocused in
            if isFocused {
                touch.start(onSwipe: swipe)
            } else {
                touch.stop()
                swipeProgress = nil
            }
        }
        .onDisappear {
            touch.stop()
            nudgeTask?.cancel()
        }
        .onReceive(viewModel.playbackProjection.currentTimePublisher) { time = $0 }
        .onReceive(viewModel.playbackProjection.durationPublisher) { duration = $0 }
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(MediaFormatters.trackClock(time))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(10)
            case .decrement: nudge(-10)
            @unknown default: break
            }
        }
    }

    private func nudge(_ seconds: TimeInterval) {
        guard duration > 0 else { return }
        swipeProgress = nil
        let target = min(max(0, time + seconds), duration)
        time = target
        viewModel.seek(to: target)
        onInteraction()
        withAnimation { nudge = seconds > 0 ? "+10 s" : "−10 s" }
        nudgeTask?.cancel()
        nudgeTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            withAnimation { nudge = nil }
        }
    }

    /// `dx` is the finger's horizontal travel since the last event (the touch surface spans 2 units);
    /// `speed` is units per second. A slow swipe scrubs finely, as the iPhone's vertical drag does.
    private func swipe(dx: Float, speed: Float?) {
        guard duration > 0 else { return }
        guard let speed else {
            // Finger lifted.
            if let swipeProgress { viewModel.seek(to: swipeProgress * duration) }
            swipeProgress = nil
            return
        }
        let rate = switch speed {
        case 2...: 1.0
        case 0.8...: EnsembleScaffold.NowPlaying.scrubHalfRate
        case 0.3...: EnsembleScaffold.NowPlaying.scrubQuarterRate
        default: EnsembleScaffold.NowPlaying.scrubFineRate
        }
        let start = swipeProgress ?? progress
        swipeProgress = min(1, max(0, start + Double(dx) / 2 * rate))
        onInteraction()
    }
}

/// Siri Remote touch surface through GameController. With `reportsAbsoluteDpadValues` off, x is the finger's
/// travel from where it landed, and returns to 0 when it lifts. Untested on a remote: the simulator has no touch surface.
@MainActor
private final class TouchSurface {
    private var lastX: Float = 0
    private var lastEvent = Date()
    private var onSwipe: ((Float, Float?) -> Void)?
    private var observer: NSObjectProtocol?

    func start(onSwipe: @escaping (Float, Float?) -> Void) {
        stop()
        self.onSwipe = onSwipe
        GCController.controllers().forEach(attach)
        observer = NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            MainActor.assumeIsolated { self?.attach(controller) }
        }
    }

    func stop() {
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        GCController.controllers().forEach { $0.microGamepad?.dpad.valueChangedHandler = nil }
        onSwipe = nil
        lastX = 0
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.microGamepad else { return }
        pad.reportsAbsoluteDpadValues = false
        pad.dpad.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.handle(x: x, y: y) }
        }
    }

    private func handle(x: Float, y: Float) {
        let now = Date()
        defer { lastX = x; lastEvent = now }
        // Both axes at exactly 0 is the finger lifting; x alone is also 0 when it crosses its start point.
        guard x != 0 || y != 0 else {
            onSwipe?(0, nil)
            return
        }
        let dx = x - lastX
        let seconds = Float(max(now.timeIntervalSince(lastEvent), 0.001))
        onSwipe?(dx, abs(dx) / seconds)
    }
}
