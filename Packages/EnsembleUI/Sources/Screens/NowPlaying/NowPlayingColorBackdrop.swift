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
    @ViewBuilder let fallback: Fallback
    @State private var transition: PaletteTransition?

    var body: some View {
        Group {
            if let transition {
                TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !animates)) { context in
                    let colors = (animates ? transition.colors(at: context.date) : transition.target).map { $0.color() }
                    MeshGradient(
                        width: 4,
                        height: 4,
                        points: Self.points(at: animates ? context.date : nil),
                        colors: Self.colorIndices.map { colors[$0] }
                    )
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
                    origin: animates ? transition?.colors(at: now) ?? palette.colors : palette.colors,
                    target: palette.colors,
                    start: now
                )
            }
        }
        .onChange(of: animates) { _, animates in
            guard !animates, let current = transition else { return }
            transition = PaletteTransition(origin: current.target, target: current.target, start: .now)
        }
    }

    private static var colorIndices: [Int] { [0, 1, 1, 0, 2, 1, 3, 3, 2, 4, 0, 3, 0, 4, 4, 0] }

    private static func points(at date: Date?) -> [SIMD2<Float>] {
        let elapsed = date?.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 90) ?? 0
        return (0..<16).map { index in
            let row = index / 4
            let column = index % 4
            let position = SIMD2(Float(column) / 3, Float(row) / 3)
            let canMoveHorizontally = column > 0 && column < 3
            let canMoveVertically = row > 0 && row < 3
            guard canMoveHorizontally || canMoveVertically else { return position }

            let path = Double(index)
            let quarter = elapsed / 22.5 + path * 0.79
            let waypoint = floor(quarter)
            let eased = smoothstep(quarter - waypoint)
            let angle = (waypoint + eased) * .pi / 2
            let x = canMoveHorizontally ? Float(cos(angle)) * (0.065 + Float(path) * 0.002) : 0
            let y = canMoveVertically ? Float(sin(angle)) * (0.102 - Float(path) * 0.002) : 0
            return position + SIMD2(x, y)
        }
    }

    private static func smoothstep(_ progress: Double) -> Double {
        progress * progress * (3 - 2 * progress)
    }

    private struct PaletteTransition {
        let origin: [ArtworkPalette.RGB]
        let target: [ArtworkPalette.RGB]
        let start: Date

        func colors(at date: Date) -> [ArtworkPalette.RGB] {
            let progress = min(1, max(0, date.timeIntervalSince(start) / 4))
            guard progress < 1, origin != target else { return target }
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
