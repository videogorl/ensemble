import Foundation
import simd

public enum NowPlayingColorMesh {
    public static let gridSize = 4
    public static let loopDuration: TimeInterval = 40
    public static let colorIndices: [Int] = [0, 1, 1, 0, 2, 1, 3, 3, 2, 4, 0, 3, 0, 4, 4, 0]

    public static func phase(at time: TimeInterval) -> Double {
        let raw = (time / loopDuration).truncatingRemainder(dividingBy: 1)
        return raw < 0 ? raw + 1 : raw
    }

    public static func points(atPhase phase: Double, animates: Bool = true) -> [SIMD2<Float>] {
        let normalized = animates ? (phase - floor(phase)) : 0
        let tau = 2 * Double.pi
        return (0..<(gridSize * gridSize)).map { index in
            let row = index / gridSize
            let column = index % gridSize
            let position = SIMD2(Float(column) / 3, Float(row) / 3)
            let canMoveHorizontally = column > 0 && column < gridSize - 1
            let canMoveVertically = row > 0 && row < gridSize - 1
            guard canMoveHorizontally || canMoveVertically else { return position }

            let path = Double(index)
            let quarter = normalized * 4 + path * 0.79
            let waypoint = floor(quarter)
            let eased = smoothstep(quarter - waypoint)
            let angle = (waypoint + eased) * .pi / 2
            let morph = tau * normalized
            let x =
                canMoveHorizontally
                ? Float(cos(angle)) * (0.10 + Float(path) * 0.002)
                    + (animates ? Float(sin(morph * 2 + path * 1.13)) * 0.018 : 0)
                : 0
            let y =
                canMoveVertically
                ? Float(sin(angle)) * (0.13 - Float(path) * 0.002)
                    + (animates ? Float(cos(morph * 2 - path * 0.87)) * 0.020 : 0)
                : 0
            return position + SIMD2(x, y)
        }
    }

    public static func colors(
        from palette: [ArtworkPalette.RGB],
        atPhase phase: Double,
        morphs: Bool = true
    ) -> [ArtworkPalette.RGB] {
        let swatches = normalizedPalette(palette)
        let normalized = phase - floor(phase)
        let tau = 2 * Double.pi
        return (0..<(gridSize * gridSize)).map { index in
            let primaryIndex = colorIndices[index]
            let primary = swatches[primaryIndex]
            guard morphs else { return primary }
            var partnerIndex = colorIndices[(index + 5) % colorIndices.count]
            if partnerIndex == primaryIndex {
                partnerIndex = (primaryIndex + 1) % swatches.count
            }
            let partner = swatches[partnerIndex]
            let weight = 0.28 * (0.5 - 0.5 * cos(tau * normalized + Double(index) * 0.91))
            return ArtworkPalette.RGB(
                red: primary.red + (partner.red - primary.red) * weight,
                green: primary.green + (partner.green - primary.green) * weight,
                blue: primary.blue + (partner.blue - primary.blue) * weight
            )
        }
    }

    public static func smoothstep(_ progress: Double) -> Double {
        progress * progress * (3 - 2 * progress)
    }

    private static func normalizedPalette(_ palette: [ArtworkPalette.RGB]) -> [ArtworkPalette.RGB] {
        guard !palette.isEmpty else {
            return Array(repeating: ArtworkPalette.RGB(red: 0.12, green: 0.12, blue: 0.14), count: 5)
        }
        if palette.count >= 5 { return Array(palette.prefix(5)) }
        return (0..<5).map { palette[$0 % palette.count] }
    }
}
