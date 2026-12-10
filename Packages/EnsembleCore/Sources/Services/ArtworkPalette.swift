import CoreGraphics
import Foundation

#if canImport(AppKit)
import AppKit
#endif

public struct ArtworkPalette: Equatable, Sendable {
    public struct RGB: Equatable, Sendable {
        public let red: Double
        public let green: Double
        public let blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        fileprivate var chroma: Double {
            max(red, green, blue) - min(red, green, blue)
        }

        fileprivate var hue: Double? {
            guard chroma >= 0.15 else { return nil }
            let peak = max(red, green, blue)
            let sector: Double
            if peak == red {
                sector = (green - blue) / chroma
            } else if peak == green {
                sector = (blue - red) / chroma + 2
            } else {
                sector = (red - green) / chroma + 4
            }
            return (sector + 6).truncatingRemainder(dividingBy: 6) / 6
        }

        fileprivate func distanceSquared(to other: Self) -> Double {
            let redDelta = red - other.red
            let greenDelta = green - other.green
            let blueDelta = blue - other.blue
            return redDelta * redDelta + greenDelta * greenDelta + blueDelta * blueDelta
        }
    }

    public let colors: [RGB]
    public var dominant: RGB? { colors.first }

    private struct Bucket {
        var red = 0
        var green = 0
        var blue = 0
        var count = 0

        mutating func add(red: Int, green: Int, blue: Int) {
            self.red += red
            self.green += green
            self.blue += blue
            count += 1
        }

        var average: RGB {
            let divisor = Double(255 * count)
            return RGB(red: Double(red) / divisor, green: Double(green) / divisor, blue: Double(blue) / divisor)
        }
    }

    private final class Entry: NSObject {
        let palette: ArtworkPalette

        init(_ palette: ArtworkPalette) { self.palette = palette }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 32
        return cache
    }()
    private static let cacheLock = NSLock()

    static func cached(for key: String) -> Self? {
        cache.object(forKey: key as NSString)?.palette
    }

    static func resolve(from image: PlatformImage, key: String) -> Self {
        cacheLock.withLock {
            if let palette = cached(for: key) { return palette }
            let palette = Self(colors: sample(image))
            cache.setObject(Entry(palette), forKey: key as NSString)
            return palette
        }
    }

    static func clearCache() {
        cacheLock.withLock { cache.removeAllObjects() }
    }

    private static func sample(_ image: PlatformImage) -> [RGB] {
        #if os(macOS)
        let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let source = image.cgImage
        #endif
        let side = 32
        guard let source, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let didDraw = pixels.withUnsafeMutableBytes { buffer in
            let layout = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                    bytesPerRow: side * 4, space: space, bitmapInfo: layout
                )
            else { return false }
            context.interpolationQuality = .medium
            context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard didDraw else { return [] }

        var buckets: [Int: Bucket] = [:]
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Int(pixels[index + 3])
            guard alpha >= 128 else { continue }
            let red = Int(pixels[index]) * 255 / alpha
            let green = Int(pixels[index + 1]) * 255 / alpha
            let blue = Int(pixels[index + 2]) * 255 / alpha
            let key = (red / 32) * 64 + (green / 32) * 8 + blue / 32
            buckets[key, default: Bucket()].add(red: red, green: green, blue: blue)
        }

        let scored: [(key: Int, color: RGB, score: Double)] = buckets.map { key, bucket in
            let color = bucket.average
            let score = Double(bucket.count) * (0.15 + color.chroma)
            return (key: key, color: color, score: score)
        }
        let ranked = scored.sorted { lhs, rhs in
            lhs.score == rhs.score ? lhs.key < rhs.key : lhs.score > rhs.score
        }.map { $0.color }
        guard let dominant = ranked.first else { return [] }
        var colors = [dominant]
        if let firstChromatic = ranked.first(where: { $0.hue != nil }), let hue = firstChromatic.hue {
            if firstChromatic != dominant { colors.append(firstChromatic) }
            if let secondHue = ranked.first(where: { color in
                guard let candidateHue = color.hue else { return false }
                let distance = abs(candidateHue - hue)
                return min(distance, 1 - distance) >= 1.0 / 12
            }) {
                colors.append(secondHue)
            }
        }
        for color in ranked.dropFirst() where colors.allSatisfy({ $0.distanceSquared(to: color) >= 0.035 }) {
            colors.append(color)
            if colors.count == 5 { return colors }
        }
        for color in ranked.dropFirst() where !colors.contains(color) {
            colors.append(color)
            if colors.count == 5 { return colors }
        }
        return colors + Array(repeating: dominant, count: 5 - colors.count)
    }
}
