#if !os(tvOS)
import EnsembleCore
import SwiftUI

enum NowPlayingColorSource: Equatable {
    case loading
    case unavailable
    case palette(ArtworkPalette)
}

@available(iOS 18, macOS 15, *)
struct NowPlayingColorBackdrop<Fallback: View>: View {
    let source: NowPlayingColorSource
    let animates: Bool
    let reduceMotion: Bool
    @ViewBuilder let fallback: Fallback
    @State private var transition: PaletteTransition?
    @State private var clock = NowPlayingBackdropClock()

    var body: some View {
        Group {
            if let transition {
                let blendsColors = !reduceMotion && transition.isBlending
                TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !animates && !blendsColors)) { context in
                    let time = clock.time(at: context.date, isRunning: animates)
                    let colors = (blendsColors ? transition.colors(at: context.date) : transition.target).map {
                        $0.color()
                    }
                    MeshGradient(
                        width: 4,
                        height: 4,
                        points: Self.points(at: reduceMotion ? 0 : time),
                        colors: Self.colorIndices.map { colors[$0] }
                    )
                    .onChange(of: time, initial: true) { _, time in
                        clock.recordFrame(at: time)
                    }
                    .onChange(of: blendsColors && context.date >= transition.end, initial: true) { _, finished in
                        guard finished, let current = self.transition, context.date >= current.end else { return }
                        self.transition?.origin = current.target
                    }
                }
            } else {
                fallback
            }
        }
        .onChange(of: source, initial: true) { _, source in
            switch source {
            case .loading:
                break
            case .unavailable:
                transition = nil
            case .palette(let palette):
                let now = Date.now
                transition = PaletteTransition(
                    origin: reduceMotion ? palette.colors : transition?.colors(at: now) ?? palette.colors,
                    target: palette.colors,
                    start: now
                )
            }
        }
        .onChange(of: animates && transition != nil, initial: true) { _, running in
            clock.setRunning(running)
        }
        .onChange(of: reduceMotion) { _, reduceMotion in
            guard reduceMotion, let target = transition?.target else { return }
            transition?.origin = target
        }
    }

    private static var colorIndices: [Int] { [0, 1, 1, 0, 2, 1, 3, 3, 2, 4, 0, 3, 0, 4, 4, 0] }

    private static func points(at time: TimeInterval) -> [SIMD2<Float>] {
        let elapsed = time.truncatingRemainder(dividingBy: 50)
        return (0..<16).map { index in
            let row = index / 4
            let column = index % 4
            let position = SIMD2(Float(column) / 3, Float(row) / 3)
            let canMoveHorizontally = column > 0 && column < 3
            let canMoveVertically = row > 0 && row < 3
            guard canMoveHorizontally || canMoveVertically else { return position }

            let path = Double(index)
            let quarter = elapsed / 12.5 + path * 0.79
            let waypoint = floor(quarter)
            let eased = smoothstep(quarter - waypoint)
            let angle = (waypoint + eased) * .pi / 2
            let x = canMoveHorizontally ? Float(cos(angle)) * (0.10 + Float(path) * 0.002) : 0
            let y = canMoveVertically ? Float(sin(angle)) * (0.13 - Float(path) * 0.002) : 0
            return position + SIMD2(x, y)
        }
    }

    private static func smoothstep(_ progress: Double) -> Double {
        progress * progress * (3 - 2 * progress)
    }

    private struct PaletteTransition {
        var origin: [ArtworkPalette.RGB]
        let target: [ArtworkPalette.RGB]
        let start: Date

        private static var duration: TimeInterval { NowPlayingBackdrop.colorCrossfadeDuration }
        var end: Date { start.addingTimeInterval(Self.duration) }
        var isBlending: Bool { origin != target }

        func colors(at date: Date) -> [ArtworkPalette.RGB] {
            let progress = min(1, max(0, date.timeIntervalSince(start) / Self.duration))
            guard progress < 1, isBlending else { return target }
            let blend = NowPlayingColorBackdrop.smoothstep(progress)
            return zip(origin, target).map { from, to in
                ArtworkPalette.RGB(
                    red: from.red + (to.red - from.red) * blend,
                    green: from.green + (to.green - from.green) * blend,
                    blue: from.blue + (to.blue - from.blue) * blend
                )
            }
        }
    }
}
#endif
