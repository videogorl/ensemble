import CoreGraphics
import EnsembleCore
import Foundation

/// Geometry, response and sprites of Aurora's stereo glow, after the Zune desktop
/// software's spectrum strip (`docs/investigations/2026-12-04-zune-aurora-reverse-engineering.md`):
/// two rows of 40 overlapping sprites whose height and opacity follow one band each,
/// bass in the middle, the left channel on the left half and the right on the right.
enum StereoGlowModel {
    static let tileCount = 40
    /// Each tile spans 9/48 of the bar and steps by 1/48, so up to 9 overlap.
    static let tileWidthInSteps = 9
    static let tileSteps = 48
    /// Tallest tile relative to its base height.
    static let maxScale: CGFloat = 1.5
    /// Pause and stop lower every tile over this long. Zune hides the glow at once.
    static let settleDuration: TimeInterval = 0.3
    /// The top row's colour sits this far round the hue circle from the accent, so Zune's pink
    /// accent gives Zune's orange above it.
    static let topRowHueRotation = 35.0

    struct RGB: Equatable {
        var red: Double
        var green: Double
        var blue: Double
    }

    enum Channel: Equatable {
        case left
        case right
    }

    enum Row: CaseIterable {
        /// Sharper peaks, drawn above.
        case top
        /// The taller, softer base.
        case bottom

        /// The bottom row is the accent, the standout; the top row is its hue-turned partner.
        func color(accent: RGB) -> RGB {
            switch self {
            case .top: hueRotated(accent, degrees: topRowHueRotation)
            case .bottom: accent
            }
        }

        /// How often the row re-samples the bands; each glide lasts exactly one period.
        var period: TimeInterval {
            switch self {
            case .top: 0.067
            case .bottom: 0.050
            }
        }

        var exponent: Float {
            switch self {
            case .top: 3
            case .bottom: 2
            }
        }

        /// Weight of the row's log ease.
        var easeWeight: Double {
            switch self {
            case .top: 2
            case .bottom: 1
            }
        }

        /// Vertical scale (of the base height) and opacity for a band level in 0...1.
        func response(to level: Float) -> (scale: CGFloat, opacity: Float) {
            let shaped = pow(min(1, max(0, level)), exponent)
            return (maxScale * CGFloat(shaped), 0.5 * shaped)
        }

        /// The sprite's sideways alpha profile: Gaussian lumps (centre, amplitude, sigma), capped.
        fileprivate var lumps: [(center: Double, amplitude: Double, sigma: Double)] {
            switch self {
            case .top: [(0.27, 0.80, 0.09), (0.44, 0.62, 0.06), (0.68, 0.92, 0.13)]
            case .bottom: [(0.08, 0.50, 0.035), (0.33, 0.80, 0.06), (0.48, 0.68, 0.05), (0.72, 0.83, 0.12)]
            }
        }

        fileprivate var profileCap: Double {
            switch self {
            case .top: 0.92
            case .bottom: 0.83
            }
        }

        /// Exponent of the sprite's top-to-bottom alpha ramp.
        fileprivate var verticalGamma: Double {
            switch self {
            case .top: 1.0
            case .bottom: 1.3
            }
        }
    }

    // MARK: - Layout

    /// The channel and `StereoSpectrumBands.displayedBands` index tile `index` shows: the left
    /// half runs treble to bass, the right half bass to treble.
    static func source(ofTile index: Int) -> (channel: Channel, bandIndex: Int) {
        let half = tileCount / 2
        return index < half ? (.left, half - 1 - index) : (.right, index - half)
    }

    static func level(ofTile index: Int, in bands: StereoSpectrumBands) -> Float {
        let source = source(ofTile: index)
        let levels = source.channel == .left ? bands.left : bands.right
        return levels.indices.contains(source.bandIndex) ? levels[source.bandIndex] : 0
    }

    /// Tile `index` spans `index/48 ... (index+9)/48` of the bar width.
    static func tileSpan(ofTile index: Int, barWidth: CGFloat) -> (minX: CGFloat, width: CGFloat) {
        let step = barWidth / CGFloat(tileSteps)
        return (CGFloat(index) * step, CGFloat(tileWidthInSteps) * step)
    }

    // MARK: - Motion

    /// Zune's "Log" ease for progress `t` in 0...1: `ln(1 + t·(eʷ − 1)) / w`, an ease-out that
    /// starts faster the larger the weight. The exact formula lives in Zune's native renderer;
    /// this is its documented shape with the same endpoints.
    static func logEase(_ t: Double, weight: Double) -> Double {
        let t = min(1, max(0, t))
        guard weight > 0 else { return t }
        return log(1 + t * (exp(weight) - 1)) / weight
    }

    // MARK: - Colour

    /// `color` with its hue turned by `degrees`, keeping saturation and brightness.
    static func hueRotated(_ color: RGB, degrees: Double) -> RGB {
        let maximum = max(color.red, color.green, color.blue)
        let minimum = min(color.red, color.green, color.blue)
        let chroma = maximum - minimum
        guard chroma > 0 else { return color }
        var hue: Double
        switch maximum {
        case color.red: hue = (color.green - color.blue) / chroma
        case color.green: hue = (color.blue - color.red) / chroma + 2
        default: hue = (color.red - color.green) / chroma + 4
        }
        hue = (hue * 60 + degrees).truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        // Back from hue, chroma and value.
        let sector = hue / 60
        let secondary = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
        let (red, green, blue): (Double, Double, Double)
        switch Int(sector) {
        case 0: (red, green, blue) = (chroma, secondary, 0)
        case 1: (red, green, blue) = (secondary, chroma, 0)
        case 2: (red, green, blue) = (0, chroma, secondary)
        case 3: (red, green, blue) = (0, secondary, chroma)
        case 4: (red, green, blue) = (secondary, 0, chroma)
        default: (red, green, blue) = (chroma, 0, secondary)
        }
        return RGB(red: red + minimum, green: green + minimum, blue: blue + minimum)
    }

    // MARK: - Sprites

    static let spriteWidth = 200
    static let spriteHeight = 25

    /// Sprite alpha at `x` across and `y` down, both 0...1: a lumpy sideways profile that is
    /// transparent at the top and densest along the bottom.
    static func spriteAlpha(x: Double, y: Double, row: Row) -> Double {
        let lumps = row.lumps.reduce(0) { sum, lump in
            sum + lump.amplitude * exp(-pow(x - lump.center, 2) / (2 * lump.sigma * lump.sigma))
        }
        let profile = min(row.profileCap, lumps) * edgeFade(x)
        return pow(profile, 1 + 1.5 * (1 - y)) * pow(y, row.verticalGamma)
    }

    /// A solid-colour, premultiplied sprite for `row`.
    static func makeSprite(row: Row, color: RGB) -> CGImage? {
        let width = spriteWidth, height = spriteHeight
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for py in 0..<height {
            let y = Double(py) / Double(height - 1)
            for px in 0..<width {
                let alpha = spriteAlpha(x: Double(px) / Double(width - 1), y: y, row: row)
                let offset = (py * width + px) * 4
                pixels[offset] = byte(color.red * alpha)
                pixels[offset + 1] = byte(color.green * alpha)
                pixels[offset + 2] = byte(color.blue * alpha)
                pixels[offset + 3] = byte(alpha)
            }
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    /// Smoothly 0 at both side edges, 1 from a tenth of the way in.
    private static func edgeFade(_ x: Double) -> Double {
        func smoothStep(_ value: Double) -> Double {
            let t = min(1, max(0, value / 0.1))
            return t * t * (3 - 2 * t)
        }
        return smoothStep(x) * smoothStep(1 - x)
    }

    private static func byte(_ value: Double) -> UInt8 {
        UInt8((min(1, max(0, value)) * 255).rounded())
    }
}
