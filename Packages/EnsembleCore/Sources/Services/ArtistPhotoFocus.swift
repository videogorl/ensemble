#if !os(tvOS)
import Foundation
import Vision

public struct ArtistDetectedFace: Equatable, Sendable {
    let center: CGPoint
    let area: CGFloat
}

@MainActor
public enum ArtistPhotoFocus {
    private final class CachedFocus {
        let faces: [ArtistDetectedFace]
        init(_ faces: [ArtistDetectedFace]) { self.faces = faces }
    }

    static let minimumFaceAreaFraction: CGFloat = 0.20
    static let maxDetectedFaces = 6
    private static let minimumDimension: CGFloat = 200
    private static let cache: NSCache<NSString, CachedFocus> = {
        let cache = NSCache<NSString, CachedFocus>()
        cache.countLimit = 24
        return cache
    }()

    static func cachedFaces(forKey key: String) -> [ArtistDetectedFace]? {
        cache.object(forKey: key as NSString)?.faces
    }

    static func cachedPoint(forKey key: String) -> CGPoint? {
        cache.object(forKey: key as NSString)?.faces.first?.center
    }

    static func hasCachedEntry(forKey key: String) -> Bool {
        cache.object(forKey: key as NSString) != nil
    }

    public static func isUsablePhoto(_ image: PlatformImage) -> Bool {
        let dimensions = pixelDimensions(of: image)
        return min(dimensions.width, dimensions.height) >= minimumDimension
    }

    public static func isDuplicateFingerprint(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return false }
        var totalDifference = 0
        for (a, b) in zip(lhs, rhs) {
            totalDifference += abs(Int(a) - Int(b))
        }
        return Double(totalDifference) / Double(lhs.count) < 8
    }

    static func resolve(_ image: PlatformImage, key: String) async -> CGPoint? {
        await resolveAnalysis(image, key: key, includeFingerprint: false).faces.first?.center
    }

    public static func resolveAnalysis(
        _ image: PlatformImage,
        key: String,
        includeFingerprint: Bool = true
    ) async -> (faces: [ArtistDetectedFace], fingerprint: Data?) {
        let cacheKey = key as NSString
        let cached = cache.object(forKey: cacheKey)
        if let cached, !includeFingerprint {
            return (cached.faces, nil)
        }
        guard !Task.isCancelled else { return ([], nil) }
        guard let (pixels, orientation) = cgImageAndOrientation(for: image) else {
            return (cached?.faces ?? [], nil)
        }
        if let cached {
            let fingerprintTask = Task.detached(priority: .utility) { () -> Data? in
                guard !Task.isCancelled else { return nil }
                return Self.makeFingerprint(pixels)
            }
            let fingerprint = await withTaskCancellationHandler {
                await fingerprintTask.value
            } onCancel: {
                fingerprintTask.cancel()
            }
            return (cached.faces, fingerprint)
        }

        let request = VNDetectFaceRectanglesRequest()
        let task = Task.detached(priority: .userInitiated) { () -> ([CGRect], Data?) in
            guard !Task.isCancelled else { return ([], nil) }
            let fingerprint = includeFingerprint ? Self.makeFingerprint(pixels) : nil
            do {
                try VNImageRequestHandler(cgImage: pixels, orientation: orientation).perform([request])
            } catch {
                return ([], fingerprint)
            }
            let boxes = request.results?.map(\.boundingBox) ?? []
            return (boxes, fingerprint)
        }
        let (boxes, fingerprint) = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            request.cancel()
        }
        guard !Task.isCancelled else { return ([], nil) }
        let faces = Self.filterFaces(from: boxes)
        cache.setObject(CachedFocus(faces), forKey: cacheKey)
        return (faces, fingerprint)
    }

    static func filterFaces(from boundingBoxes: [CGRect]) -> [ArtistDetectedFace] {
        let raw = boundingBoxes.map { box in
            ArtistDetectedFace(
                center: CGPoint(x: box.midX, y: 1 - box.midY),
                area: max(0, box.width * box.height)
            )
        }
        guard let largestArea = raw.map(\.area).max(), largestArea > 0 else { return [] }
        let threshold = largestArea * minimumFaceAreaFraction
        return Array(
            raw.filter { $0.area >= threshold }
                .sorted { importance(of: $0) > importance(of: $1) }
                .prefix(maxDetectedFaces)
        )
    }

    static func importance(of face: ArtistDetectedFace) -> CGFloat {
        let distanceFromCenter = hypot(face.center.x - 0.5, face.center.y - 0.5)
        return max(0.0001, face.area) * max(0.2, 1 - 0.4 * distanceFromCenter)
    }

    private static func pixelDimensions(of image: PlatformImage) -> CGSize {
        if let pixels = cgImageAndOrientation(for: image)?.0 {
            return CGSize(width: pixels.width, height: pixels.height)
        }
        return image.size
    }

    private static func cgImageAndOrientation(for image: PlatformImage) -> (CGImage, CGImagePropertyOrientation)? {
        #if os(macOS)
        guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return (pixels, .up)
        #else
        guard let pixels = image.cgImage else { return nil }
        let orientation: CGImagePropertyOrientation =
            switch image.imageOrientation {
            case .up: .up
            case .down: .down
            case .left: .left
            case .right: .right
            case .upMirrored: .upMirrored
            case .downMirrored: .downMirrored
            case .leftMirrored: .leftMirrored
            case .rightMirrored: .rightMirrored
            @unknown default: .up
            }
        return (pixels, orientation)
        #endif
    }

    nonisolated private static func makeFingerprint(_ pixels: CGImage) -> Data? {
        let side = 8
        var bytes = [UInt8](repeating: 0, count: side * side)
        guard
            let context = CGContext(
                data: &bytes,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else { return nil }
        context.interpolationQuality = .low
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: side, height: side))
        return Data(bytes)
    }
}
#endif
