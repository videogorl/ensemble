#if DEBUG && os(iOS)
import AVFoundation
import CryptoKit
import EnsembleDomain
import MediaPlayer
import UIKit
import os

final class LockScreenAnimatedArtworkSpike {
    private let artworkLoader: ArtworkLoaderProtocol
    private let syncCoordinator: SyncCoordinator
    private var task: Task<Void, Never>?
    private var artworkID: String?
    private var attachments: [String: Any] = [:]
    private var publishedTrackID: String?
    private var didLogSupportedKeys = false

    init(artworkLoader: ArtworkLoaderProtocol, syncCoordinator: SyncCoordinator) {
        self.artworkLoader = artworkLoader
        self.syncCoordinator = syncCoordinator
    }

    deinit { task?.cancel() }

    func clear() {
        task?.cancel()
        task = nil
        artworkID = nil
        attachments = [:]
        publishedTrackID = nil
    }

    func update(track: Track, cover: MPMediaItemArtwork?, info: inout [String: Any], didPrepare: @escaping () -> Void) {
        guard #available(iOS 26.0, *) else { return }
        if !didLogSupportedKeys {
            didLogSupportedKeys = true
            EnsembleLogger.info(
                "[LockScreenArtwork] Supported keys: \(MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys)")
        }
        guard let source = track.sourceCompositeKey,
            let sourceType = MediaSourceIdentity.parse(source)?.sourceType,
            sourceType == .plex || sourceType == .appleMusic
        else {
            clear()
            return
        }
        let artist = track.artistRatingKey ?? track.albumArtistName ?? track.artistName ?? ""
        let album = track.albumRatingKey ?? track.albumName ?? track.id
        let id = SHA256.hash(data: Data("\(source)|\(artist)|\(album)".utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()

        if id == artworkID {
            guard !attachments.isEmpty else { return }
            info.merge(attachments) { _, artwork in artwork }
            if publishedTrackID != track.id {
                let reused = publishedTrackID != nil
                publishedTrackID = track.id
                EnsembleLogger.info(
                    "[LockScreenArtwork] Published \(sourceType) track=\(track.id) title=\"\(track.title)\" artworkID=\(id) reused=\(reused)"
                )
            }
            return
        }

        clear()
        guard let cover, let coverImage = cover.image(at: cover.bounds.size)?.cgImage else { return }
        artworkID = id
        task = Task { @MainActor [weak self, artworkLoader, syncCoordinator] in
            do {
                let backdrop: CGImage
                let backdropSource: String
                if sourceType == .plex,
                    let artistID = track.artistRatingKey,
                    let photo = try await syncCoordinator.getArtistBackdrop(artistId: artistID, sourceKey: source),
                    case .resolved(let result) = await artworkLoader.resolve(
                        ArtworkRequest(
                            path: photo.path, sourceKey: source, ratingKey: artistID,
                            fallbackPath: nil, fallbackRatingKey: nil, identity: nil, fallbackIdentity: nil,
                            tier: .hero, priority: .normal
                        ),
                        policy: .transient
                    ),
                    let image = result.image.cgImage
                {
                    backdrop = image
                    backdropSource = "artistBackdrop"
                } else {
                    backdrop = coverImage
                    backdropSource = sourceType == .plex ? "plexCoverFallback" : "appleMusicCover"
                }
                EnsembleLogger.info(
                    "[LockScreenArtwork] Encoding \(sourceType) track=\(track.id) artworkID=\(id) backdrop=\(backdropSource) size=\(backdrop.width)x\(backdrop.height)"
                )
                let square = try await Self.encode(backdrop: backdrop, cover: nil, height: 1080)
                let tall = try await Self.encode(backdrop: backdrop, cover: coverImage, height: 1440)
                guard !Task.isCancelled, let self, self.artworkID == id else { return }
                self.attachments = [
                    MPNowPlayingInfoProperty1x1AnimatedArtwork: square.artwork(id: "\(id)-1x1"),
                    MPNowPlayingInfoProperty3x4AnimatedArtwork: tall.artwork(id: "\(id)-3x4"),
                ]
                didPrepare()
            } catch {
                guard !Task.isCancelled else { return }
                EnsembleLogger.error(
                    "[LockScreenArtwork] Preparation failed for \(sourceType) artworkID=\(id): \(error)")
            }
        }
    }

    private enum SpikeError: Error {
        case writer, frame
    }

    private final class EncodedLoop {
        let file: URL
        let preview: CGImage

        init(file: URL, preview: CGImage) {
            self.file = file
            self.preview = preview
        }

        deinit { try? FileManager.default.removeItem(at: file) }

        @available(iOS 26.0, *)
        func artwork(id: String) -> MPMediaItemAnimatedArtwork {
            let image = UIImage(cgImage: preview)
            return MPMediaItemAnimatedArtwork(
                artworkID: id,
                previewImageRequestHandler: { size, completion in
                    EnsembleLogger.info("[LockScreenArtwork] Preview artworkID=\(id) requested=\(size)")
                    completion(image)
                },
                videoAssetFileURLRequestHandler: { size, completion in
                    EnsembleLogger.info("[LockScreenArtwork] Video artworkID=\(id) requested=\(size)")
                    completion(self.file)
                }
            )
        }
    }

    private static func encode(backdrop: CGImage, cover: CGImage?, height: Int) async throws -> EncodedLoop {
        try Task.checkCancellation()
        let width = 1080
        let fps: Int32 = 30
        let frameCount = 12 * Int(fps)
        let clock = ContinuousClock()
        let start = clock.now
        let fileManager = FileManager.default
        let directory = URL.cachesDirectory.appending(path: "LockScreenArtworkSpike", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_500_000],
            ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        guard writer.canAdd(input) else { throw SpikeError.writer }
        writer.add(input)

        defer {
            if writer.status != .completed {
                if writer.status == .writing { writer.cancelWriting() }
                try? fileManager.removeItem(at: file)
            }
        }
        guard writer.startWriting() else { throw writer.error ?? SpikeError.writer }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw SpikeError.frame }
        let preview = try await writeFrames(
            frameCount: frameCount,
            fps: fps,
            backdrop: backdrop,
            cover: cover,
            writer: writer,
            input: input,
            adaptor: adaptor,
            pool: pool
        )
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frameCount), timescale: fps))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? SpikeError.writer }
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        EnsembleLogger.info(
            "[LockScreenArtwork] Encoded \(width)x\(height) in \(start.duration(to: clock.now)) bytes=\(bytes)")
        return EncodedLoop(file: file, preview: preview)
    }

    private static func writeFrames(
        frameCount: Int,
        fps: Int32,
        backdrop: CGImage,
        cover: CGImage?,
        writer: AVAssetWriter,
        input: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        pool: CVPixelBufferPool
    ) async throws -> CGImage {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let queue = DispatchQueue(label: "com.videogorl.ensemble.lockscreen-artwork-spike")
                var frame = 0
                var preview: CGImage?
                var completed = false

                func finish(_ result: Result<CGImage, Error>) {
                    guard !completed else { return }
                    completed = true
                    input.markAsFinished()
                    continuation.resume(with: result)
                }

                input.requestMediaDataWhenReady(on: queue) {
                    while !completed && input.isReadyForMoreMediaData {
                        if cancelled.withLock({ $0 }) {
                            finish(.failure(CancellationError()))
                            return
                        }
                        guard writer.status == .writing else {
                            finish(.failure(writer.error ?? SpikeError.writer))
                            return
                        }
                        guard frame < frameCount else {
                            if let preview {
                                finish(.success(preview))
                            } else {
                                finish(.failure(SpikeError.frame))
                            }
                            return
                        }
                        do {
                            try autoreleasepool {
                                var pixelBuffer: CVPixelBuffer?
                                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
                                    let pixelBuffer
                                else { throw SpikeError.frame }
                                let phase = Double(frame % (frameCount - 1)) / Double(frameCount - 1)
                                let travel = (1 - cos(phase * 2 * .pi)) / 2
                                let firstFrame = try draw(
                                    backdrop: backdrop, cover: cover, in: pixelBuffer, travel: travel,
                                    preview: frame == 0
                                )
                                if let firstFrame { preview = firstFrame }
                                let time = CMTime(value: CMTimeValue(frame), timescale: fps)
                                guard adaptor.append(pixelBuffer, withPresentationTime: time) else {
                                    throw writer.error ?? SpikeError.writer
                                }
                                frame += 1
                            }
                        } catch {
                            finish(.failure(error))
                            return
                        }
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private static func draw(
        backdrop: CGImage, cover: CGImage?, in buffer: CVPixelBuffer, travel: CGFloat, preview: Bool
    ) throws -> CGImage? {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw SpikeError.frame }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            )
        else { throw SpikeError.frame }

        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(UIColor.black.cgColor)
        context.fill(canvas)
        let scale =
            max(canvas.width / CGFloat(backdrop.width), canvas.height / CGFloat(backdrop.height))
            * (1.08 + 0.10 * travel)
        let size = CGSize(width: CGFloat(backdrop.width) * scale, height: CGFloat(backdrop.height) * scale)
        let x = (canvas.width - size.width) * (0.38 + 0.24 * travel)
        let y = (canvas.height - size.height) / 2
        context.draw(backdrop, in: CGRect(origin: CGPoint(x: x, y: y), size: size))

        if let cover {
            let side = canvas.width * 0.64
            let rect = CGRect(
                x: (canvas.width - side) / 2, y: canvas.height * 0.57 - side / 2, width: side, height: side)
            context.addPath(
                CGPath(roundedRect: rect, cornerWidth: side * 0.05, cornerHeight: side * 0.05, transform: nil))
            context.clip()
            context.draw(cover, in: rect)
        }

        return preview ? context.makeImage() : nil
    }
}
#endif
