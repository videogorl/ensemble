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
                    let basePalette = blendsColors ? transition.colors(at: context.date) : transition.target
                    let phase = reduceMotion ? 0 : NowPlayingColorMesh.phase(at: time)
                    let meshColors = NowPlayingColorMesh.colors(
                        from: basePalette,
                        atPhase: phase,
                        morphs: !reduceMotion
                    ).map { $0.color() }
                    MeshGradient(
                        width: NowPlayingColorMesh.gridSize,
                        height: NowPlayingColorMesh.gridSize,
                        points: NowPlayingColorMesh.points(atPhase: phase, animates: !reduceMotion),
                        colors: meshColors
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
            let blend = NowPlayingColorMesh.smoothstep(progress)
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
