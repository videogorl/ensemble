import Foundation
import ImageIO
import Nuke
import os

#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

final class ArtworkThumbnailCache: Sendable {
    static let directoryName = "com.ensemble.thumbnails"
    static let shared = try? ArtworkThumbnailCache(directory: .cachesDirectory.appendingPathComponent(directoryName))

    let disk: DataCache
    private let state = OSAllocatedUnfairLock(initialState: (generation: UInt64(0), pending: 0))

    init(directory: URL) throws {
        disk = try DataCache(path: directory)
        disk.sizeLimit = 50 * 1024 * 1024
    }

    func clear() {
        state.withLock {
            $0.generation &+= 1
            disk.removeAll()
        }
        disk.flush()
    }

    @concurrent func image(
        at url: URL, revision: String, priority: ImageRequest.Priority, pipeline: ImagePipeline
    ) async throws -> PlatformImage {
        try Task.checkCancellation()
        let generation = state.withLock { $0.generation }
        let size = ArtworkRequest.Tier.thumbnail.rawValue
        var source = ArtworkImageRequest.resized(url: url, size: size, priority: priority)
        guard url.isFileURL,
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let modified = attributes[.modificationDate] as? Date,
            let inode = attributes[.systemFileNumber] as? NSNumber
        else {
            return try await ArtworkImageRequest.image(for: source, pipeline: pipeline)
        }
        let key =
            "v1|\(url.absoluteString)|\(inode)|\(modified.timeIntervalSinceReferenceDate.bitPattern)|\(revision)|\(size)"
        source.userInfo[.imageIdKey] = key
        if let cached = pipeline.cache[source] { return cached.image }
        if let image = await decode(key, queue: pipeline.configuration.imageDecodingQueue) {
            try Task.checkCancellation()
            pipeline.cache[source] = ImageContainer(image: image)
            return image
        }
        let image = try await ArtworkImageRequest.image(for: source, pipeline: pipeline)
        #if canImport(UIKit)
        guard image.imageOrientation == .up else { return image }
        #endif
        let accepted = state.withLock {
            guard generation == $0.generation, $0.pending < 8 else { return false }
            $0.pending += 1
            return true
        }
        guard accepted else { return image }
        let value = SendableArtworkPlatformImage(image)
        pipeline.configuration.imageEncodingQueue.addOperation { [self] in
            defer { state.withLock { $0.pending -= 1 } }
            guard let data = ImageEncoders.Default(compressionQuality: 0.9).encode(value.value) else { return }
            state.withLock {
                if generation == $0.generation { disk.storeData(data, for: key) }
            }
        }
        return image
    }

    private func decode(_ key: String, queue: OperationQueue) async -> PlatformImage? {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.addOperation { [disk] in
                    guard !cancelled.withLock({ $0 }),
                        let data = disk.cachedData(for: key),
                        let source = CGImageSourceCreateWithData(data as CFData, nil),
                        let image = CGImageSourceCreateImageAtIndex(
                            source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
                        )
                    else { return continuation.resume(returning: nil) }
                    #if canImport(UIKit)
                    continuation.resume(returning: UIImage(cgImage: image))
                    #else
                    continuation.resume(returning: NSImage(cgImage: image, size: .zero))
                    #endif
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
}
