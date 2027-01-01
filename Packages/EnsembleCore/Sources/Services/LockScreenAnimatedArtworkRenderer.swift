#if os(iOS)
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import EnsembleDomain
import MediaPlayer
import Metal
import UIKit
import os
import simd

struct LockScreenAnimatedArtworkSpec: Sendable {
    let artworkID: String
    let mode: NowPlayingBackdropMode
    let visualizerStyle: VisualizerStyle
    let artistName: String
    let cover: CGImage
    let artistPhotos: [LockScreenArtistSlideshow.Photo]
    let userAccent: AppAccentColor
}

enum LockScreenAnimatedArtworkVariant: String, CaseIterable, Sendable {
    case square = "1x1"
    case tall = "3x4"

    var width: Int { 900 }
    var height: Int { self == .tall ? 1200 : 900 }
    var coverFraction: CGFloat { self == .tall ? 0.64 : 0.60 }
    var coverCenterYFromTopFraction: CGFloat { self == .tall ? 0.43 : 0.50 }

    @available(iOS 26.0, *)
    var infoKey: String {
        switch self {
        case .square: MPNowPlayingInfoProperty1x1AnimatedArtwork
        case .tall: MPNowPlayingInfoProperty3x4AnimatedArtwork
        }
    }

    @available(iOS 26.0, *)
    static func supportedVariants() -> [Self] {
        let supported = Set(MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys)
        return allCases.filter { supported.contains($0.infoKey) }
    }
}

final class LockScreenAnimatedArtworkRenderer: @unchecked Sendable {
    static let styleVersion = "v7-artist-slideshow"
    static let visualizerFPS: Int32 = 24
    static let visualizerDurationSeconds = 10
    static let ambientFPS: Int32 = 20
    static let ambientDurationSeconds = 24

    private enum RenderError: Error {
        case blurredArtwork, overlay, preview, writer, frame
    }

    struct RGB: Sendable {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat

        var uiColor: UIColor { UIColor(red: r, green: g, blue: b, alpha: 1) }
        var simd4: SIMD4<Float> { SIMD4(Float(r), Float(g), Float(b), 1) }

        func ciColor(alpha: CGFloat) -> CIColor {
            CIColor(red: r, green: g, blue: b, alpha: alpha)
        }

        func blended(with other: Self, weight: CGFloat) -> Self {
            let inverse = 1 - weight
            return Self(
                r: r * inverse + other.r * weight,
                g: g * inverse + other.g * weight,
                b: b * inverse + other.b * weight
            )
        }

        func scaled(by factor: CGFloat) -> Self {
            Self(r: min(1, r * factor), g: min(1, g * factor), b: min(1, b * factor))
        }
    }

    struct MorphPalette: Sendable {
        let albumPrimary: RGB
        let glowSecondary: RGB
        let userAccent: RGB
        let shadowTint: RGB
        let deepBackground: RGB
        let albumPalette: [ArtworkPalette.RGB]
    }

    enum SceneContent: @unchecked Sendable {
        case artistSlideshow([LockScreenAnimatedArtworkVariant: LockScreenArtistSlideshow])
        case blurredArtwork(blurredCover: CIImage)
        case colorMesh
        case visualizer(style: VisualizerStyle)
    }

    struct PreparedScene: @unchecked Sendable {
        let content: SceneContent
        let palette: MorphPalette
        let overlays: [LockScreenAnimatedArtworkVariant: CIImage]
    }

    private struct EncoderState: @unchecked Sendable {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let pool: CVPixelBufferPool
    }

    private static let visualizerWarmupFrames = 72
    private static let sRGBSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private let gpuContext: CIContext
    private let cpuContext: CIContext
    private let metalBackdrop: LockScreenMetalBackdrop?

    init() {
        let metalBackdrop = LockScreenMetalBackdrop()
        self.metalBackdrop = metalBackdrop
        let options: [CIContextOption: Any] = [
            .workingColorSpace: Self.sRGBSpace,
            .outputColorSpace: Self.sRGBSpace,
            .cacheIntermediates: false,
        ]
        if let metalBackdrop {
            gpuContext = CIContext(mtlCommandQueue: metalBackdrop.commandQueue, options: options)
        } else if let device = MTLCreateSystemDefaultDevice() {
            gpuContext = CIContext(mtlDevice: device, options: options)
        } else {
            gpuContext = CIContext(options: options)
        }
        cpuContext = CIContext(options: options.merging([.useSoftwareRenderer: true]) { _, new in new })
    }

    private func context(for content: SceneContent) -> CIContext {
        switch content {
        case .artistSlideshow, .blurredArtwork: cpuContext
        case .colorMesh, .visualizer: gpuContext
        }
    }

    func prepareScene(
        for spec: LockScreenAnimatedArtworkSpec,
        variants: [LockScreenAnimatedArtworkVariant]
    ) throws -> PreparedScene {
        let palette = resolvePalette(for: spec)
        let content: SceneContent

        switch spec.mode {
        case .artist:
            if !spec.artistPhotos.isEmpty {
                let accent = NowPlayingAccentContrast.resolve(palette.albumPalette, dark: true)
                let slideshows = try Dictionary(
                    uniqueKeysWithValues: variants.map { variant in
                        let size = CGSize(width: variant.width, height: variant.height)
                        let slideshow = try LockScreenArtistSlideshow(
                            photos: spec.artistPhotos,
                            name: spec.artistName,
                            accent: accent,
                            size: size,
                            colorSpace: Self.sRGBSpace
                        )
                        return (variant, slideshow)
                    })
                return PreparedScene(content: .artistSlideshow(slideshows), palette: palette, overlays: [:])
            }
            content = .blurredArtwork(blurredCover: try makeBlurredCover(spec.cover))
        case .color:
            if metalBackdrop != nil {
                content = .colorMesh
            } else {
                content = .blurredArtwork(blurredCover: try makeBlurredCover(spec.cover))
            }
        case .visualizer:
            if metalBackdrop != nil {
                content = .visualizer(style: spec.visualizerStyle)
            } else {
                content = .blurredArtwork(blurredCover: try makeBlurredCover(spec.cover))
            }
        }

        let vignetteTint: RGB =
            switch content {
            case .visualizer: RGB(r: 0.02, g: 0.02, b: 0.03)
            default: palette.deepBackground
            }

        var overlays: [LockScreenAnimatedArtworkVariant: CIImage] = [:]
        for variant in variants {
            overlays[variant] = try makeOverlay(
                cover: spec.cover,
                variant: variant,
                shadowTint: palette.shadowTint,
                vignetteTint: vignetteTint
            )
        }
        return PreparedScene(content: content, palette: palette, overlays: overlays)
    }

    private struct LoopTiming {
        let fps: Int32
        let durationSeconds: Int
        var frameCount: Int { durationSeconds * Int(fps) }

        static func forContent(_ content: SceneContent) -> Self {
            switch content {
            case .visualizer:
                Self(fps: visualizerFPS, durationSeconds: visualizerDurationSeconds)
            case .artistSlideshow:
                Self(fps: ambientFPS, durationSeconds: LockScreenArtistSlideshow.duration)
            case .blurredArtwork, .colorMesh:
                Self(fps: ambientFPS, durationSeconds: ambientDurationSeconds)
            }
        }
    }

    func renderPreview(
        scene: PreparedScene,
        variant: LockScreenAnimatedArtworkVariant,
        shouldContinue: @Sendable () -> Bool = { true }
    ) throws -> UIImage {
        try Task.checkCancellation()
        guard shouldContinue() else { throw CancellationError() }
        let timing = LoopTiming.forContent(scene.content)
        let session = try makeFrameSession(scene: scene, variant: variant, timing: timing)
        guard shouldContinue() else { throw CancellationError() }
        let frame = try compositeFrame(
            scene: scene, variant: variant, frame: 0, frameCount: timing.frameCount, session: session
        )
        let width = variant.width
        let height = variant.height
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let bytesPerRow = width * 4
        var data = Data(count: bytesPerRow * height)
        try data.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { throw RenderError.preview }
            let destination = CIRenderDestination(
                bitmapData: baseAddress,
                width: width,
                height: height,
                bytesPerRow: bytesPerRow,
                format: .BGRA8
            )
            destination.isFlipped = true
            destination.colorSpace = Self.sRGBSpace
            let task = try context(for: scene.content).startTask(
                toRender: frame, from: bounds, to: destination, at: .zero)
            _ = try task.waitUntilCompleted()
        }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        guard let provider = CGDataProvider(data: data as CFData),
            let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: Self.sRGBSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        else {
            throw RenderError.preview
        }
        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }

    func encodeVideo(
        scene: PreparedScene,
        variant: LockScreenAnimatedArtworkVariant,
        outputURL: URL,
        shouldContinue: @escaping @Sendable () -> Bool = { true }
    ) async throws -> (duration: Duration, bytes: Int) {
        try Task.checkCancellation()
        guard shouldContinue() else { throw CancellationError() }
        let timing = LoopTiming.forContent(scene.content)
        let clock = ContinuousClock()
        let start = clock.now
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: outputURL.path) {
            try? fileManager.removeItem(at: outputURL)
        }

        let isVisualizer: Bool =
            if case .visualizer = scene.content { true } else { false }
        let bitRate =
            if isVisualizer {
                variant == .tall ? 1_800_000 : 1_400_000
            } else {
                variant == .tall ? 1_200_000 : 950_000
            }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: variant.width,
            AVVideoHeightKey: variant.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoExpectedSourceFrameRateKey: timing.fps,
            ],
        ]
        if #available(iOS 18, *), case .artistSlideshow = scene.content {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: variant.width,
                kCVPixelBufferHeightKey as String: variant.height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ]
        )
        guard writer.canAdd(input) else { throw RenderError.writer }
        writer.add(input)

        defer {
            if writer.status != .completed {
                if writer.status == .writing { writer.cancelWriting() }
                try? fileManager.removeItem(at: outputURL)
            }
        }

        guard writer.startWriting() else { throw writer.error ?? RenderError.writer }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw RenderError.frame }

        let session = try makeFrameSession(scene: scene, variant: variant, timing: timing)
        try Task.checkCancellation()
        guard shouldContinue() else { throw CancellationError() }
        try await writeFrames(
            scene: scene,
            variant: variant,
            timing: timing,
            session: session,
            state: EncoderState(writer: writer, input: input, adaptor: adaptor, pool: pool),
            shouldContinue: shouldContinue
        )

        try Task.checkCancellation()
        guard shouldContinue() else { throw CancellationError() }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(timing.frameCount), timescale: timing.fps))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RenderError.writer }
        let bytes = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return (start.duration(to: clock.now), bytes)
    }

    private enum FrameSession: @unchecked Sendable {
        case none
        case colorMesh(LockScreenMetalBackdrop.ColorMeshSession)
        case visualizer(LockScreenMetalBackdrop.VisualizerSession)
    }

    private func makeFrameSession(
        scene: PreparedScene,
        variant: LockScreenAnimatedArtworkVariant,
        timing: LoopTiming
    ) throws -> FrameSession {
        switch scene.content {
        case .artistSlideshow, .blurredArtwork:
            return .none
        case .colorMesh:
            guard let metalBackdrop,
                let session = LockScreenMetalBackdrop.ColorMeshSession(
                    backdrop: metalBackdrop,
                    width: variant.width,
                    height: variant.height,
                    palette: scene.palette.albumPalette
                )
            else { throw RenderError.frame }
            return .colorMesh(session)
        case .visualizer(let style):
            guard let metalBackdrop,
                let session = LockScreenMetalBackdrop.VisualizerSession(
                    backdrop: metalBackdrop,
                    style: style,
                    accent: scene.palette.userAccent.simd4,
                    width: variant.width,
                    height: variant.height,
                    frameCount: timing.frameCount,
                    fps: timing.fps
                )
            else { throw RenderError.frame }
            try session.prepare(warmUpFrames: Self.visualizerWarmupFrames)
            return .visualizer(session)
        }
    }

    private func writeFrames(
        scene: PreparedScene,
        variant: LockScreenAnimatedArtworkVariant,
        timing: LoopTiming,
        session: FrameSession,
        state: EncoderState,
        shouldContinue: @escaping @Sendable () -> Bool
    ) async throws {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let ciContext = context(for: scene.content)
        let bounds = CGRect(x: 0, y: 0, width: variant.width, height: variant.height)
        let frameCount = timing.frameCount
        let fps = timing.fps
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let queue = DispatchQueue(
                    label: "com.videogorl.ensemble.lockscreen-artwork-encode",
                    qos: .utility
                )
                var frame = 0
                var completed = false

                func finish(_ result: Result<Void, Error>) {
                    guard !completed else { return }
                    completed = true
                    state.input.markAsFinished()
                    continuation.resume(with: result)
                }

                state.input.requestMediaDataWhenReady(on: queue) { [self] in
                    while !completed && state.input.isReadyForMoreMediaData {
                        if cancelled.withLock({ $0 }) || !shouldContinue() {
                            finish(.failure(CancellationError()))
                            return
                        }
                        guard state.writer.status == .writing else {
                            finish(.failure(state.writer.error ?? RenderError.writer))
                            return
                        }
                        guard frame < frameCount else {
                            finish(.success(()))
                            return
                        }
                        do {
                            try autoreleasepool {
                                var pixelBuffer: CVPixelBuffer?
                                guard
                                    CVPixelBufferPoolCreatePixelBuffer(nil, state.pool, &pixelBuffer)
                                        == kCVReturnSuccess,
                                    let pixelBuffer
                                else { throw RenderError.frame }
                                let image = try compositeFrame(
                                    scene: scene,
                                    variant: variant,
                                    frame: frame,
                                    frameCount: frameCount,
                                    session: session
                                )
                                let destination = CIRenderDestination(pixelBuffer: pixelBuffer)
                                destination.colorSpace = Self.sRGBSpace
                                let renderTask = try ciContext.startTask(
                                    toRender: image,
                                    from: bounds,
                                    to: destination,
                                    at: .zero
                                )
                                _ = try renderTask.waitUntilCompleted()
                                if cancelled.withLock({ $0 }) || !shouldContinue() {
                                    throw CancellationError()
                                }
                                let time = CMTime(value: CMTimeValue(frame), timescale: fps)
                                guard state.adaptor.append(pixelBuffer, withPresentationTime: time) else {
                                    throw state.writer.error ?? RenderError.writer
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

    private func compositeFrame(
        scene: PreparedScene,
        variant: LockScreenAnimatedArtworkVariant,
        frame: Int,
        frameCount: Int,
        session: FrameSession
    ) throws -> CIImage {
        let bounds = CGRect(x: 0, y: 0, width: variant.width, height: variant.height)
        let progress = CGFloat(frame) / CGFloat(max(1, frameCount))
        let background: CIImage
        switch (scene.content, session) {
        case (.artistSlideshow(let slideshows), _):
            guard let slideshow = slideshows[variant] else { throw RenderError.frame }
            return slideshow.frame(frame, frameCount: frameCount)

        case (.blurredArtwork(let blurredCover), _):
            let phase = progress * 2 * .pi
            let morph = (1 - cos(phase)) * 0.5
            let morphedAccent = scene.palette.albumPrimary.blended(with: scene.palette.glowSecondary, weight: morph)
            let sourceExtent = blurredCover.extent
            let baseScale = max(bounds.width / sourceExtent.width, bounds.height / sourceExtent.height)
            let scale = baseScale * (1.18 + 0.045 * sin(phase))
            let driftX = cos(phase) * 18
            let driftY = sin(phase) * 14
            let transform = CGAffineTransform(translationX: bounds.midX + driftX, y: bounds.midY + driftY)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -sourceExtent.midX, y: -sourceExtent.midY)
            let drifted = blurredCover.transformed(by: transform).cropped(to: bounds)
            let glow = CIImage(color: morphedAccent.scaled(by: 0.65).ciColor(alpha: 0.32)).cropped(to: bounds)
            let darken = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.22)).cropped(to: bounds)
            background = darken.composited(over: glow.composited(over: drifted)).cropped(to: bounds)

        case (.colorMesh, .colorMesh(let meshSession)):
            background = try meshSession.renderFrame(progress: Float(progress)).cropped(to: bounds)

        case (.visualizer, .visualizer(let vizSession)):
            background = try vizSession.renderFrame(frame: frame).cropped(to: bounds)

        default:
            throw RenderError.frame
        }

        if let overlay = scene.overlays[variant] {
            return overlay.composited(over: background).cropped(to: bounds)
        }
        return background
    }

    private func makeBlurredCover(_ cover: CGImage) throws -> CIImage {
        let side: CGFloat = 512
        let size = CGSize(width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let scaled = renderer.image { _ in
            UIImage(cgImage: cover).draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cgImage = scaled.cgImage else { throw RenderError.blurredArtwork }
        let base = CIImage(cgImage: cgImage)
        let extent = base.extent

        let controls = CIFilter.colorControls()
        controls.inputImage = base
        controls.saturation = 1.28
        controls.brightness = -0.05

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = (controls.outputImage ?? base).clampedToExtent()
        blur.radius = 36

        guard let output = blur.outputImage?.cropped(to: extent) else { throw RenderError.blurredArtwork }
        return output
    }

    private func makeOverlay(
        cover: CGImage,
        variant: LockScreenAnimatedArtworkVariant,
        shadowTint: RGB,
        vignetteTint: RGB
    ) throws -> CIImage {
        let size = CGSize(width: variant.width, height: variant.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        let rendered = renderer.image { rendererContext in
            let cg = rendererContext.cgContext
            let vignetteColor = vignetteTint.uiColor

            if let topGradient = CGGradient(
                colorsSpace: Self.sRGBSpace,
                colors: [
                    vignetteColor.withAlphaComponent(0.55).cgColor, vignetteColor.withAlphaComponent(0).cgColor,
                ] as CFArray,
                locations: [0, 1]
            ) {
                cg.drawLinearGradient(
                    topGradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 0, y: size.height * 0.28),
                    options: []
                )
            }

            if let bottomGradient = CGGradient(
                colorsSpace: Self.sRGBSpace,
                colors: [
                    vignetteColor.withAlphaComponent(0).cgColor, vignetteColor.withAlphaComponent(0.68).cgColor,
                ] as CFArray,
                locations: [0, 1]
            ) {
                cg.drawLinearGradient(
                    bottomGradient,
                    start: CGPoint(x: 0, y: size.height * 0.66),
                    end: CGPoint(x: 0, y: size.height),
                    options: []
                )
            }

            let side = size.width * variant.coverFraction
            let coverRect = CGRect(
                x: (size.width - side) / 2,
                y: size.height * variant.coverCenterYFromTopFraction - side / 2,
                width: side,
                height: side
            )
            let ptScale = side / 340
            let cornerRadius = 20 * ptScale
            let coverPath = UIBezierPath(roundedRect: coverRect, cornerRadius: cornerRadius)

            cg.saveGState()
            cg.setShadow(
                offset: CGSize(width: 0, height: 18 * ptScale),
                blur: 80 * ptScale,
                color: shadowTint.uiColor.withAlphaComponent(0.35).cgColor
            )
            UIColor.black.setFill()
            coverPath.fill()
            cg.restoreGState()

            cg.saveGState()
            cg.setShadow(
                offset: CGSize(width: 0, height: 3 * ptScale),
                blur: 12 * ptScale,
                color: UIColor.black.withAlphaComponent(0.20).cgColor
            )
            UIColor.black.setFill()
            coverPath.fill()
            cg.restoreGState()

            cg.saveGState()
            cg.addPath(coverPath.cgPath)
            cg.clip()
            UIImage(cgImage: cover).draw(in: coverRect)
            cg.restoreGState()
        }

        guard let cgImage = rendered.cgImage else { throw RenderError.overlay }
        return CIImage(cgImage: cgImage)
    }

    private func resolvePalette(for spec: LockScreenAnimatedArtworkSpec) -> MorphPalette {
        let userRGB = Self.rgb(for: spec.userAccent)
        let albumSwatches = ArtworkPalette.resolve(
            from: UIImage(cgImage: spec.cover),
            key: "ls-album-\(spec.artworkID)"
        ).colors
        let albumPrimary = Self.vividPrimary(from: albumSwatches, fallback: userRGB, userBlend: 0.22)
        let glowSecondary = albumPrimary.blended(with: userRGB, weight: 0.60)
        let midpoint = albumPrimary.blended(with: glowSecondary, weight: 0.5)

        let shadowTint =
            albumSwatches.first.map { RGB(r: $0.red, g: $0.green, b: $0.blue) }
            ?? RGB(r: 0, g: 0, b: 0)

        return MorphPalette(
            albumPrimary: albumPrimary,
            glowSecondary: glowSecondary,
            userAccent: userRGB,
            shadowTint: shadowTint,
            deepBackground: midpoint.scaled(by: 0.22),
            albumPalette: albumSwatches
        )
    }

    private static func vividPrimary(
        from swatches: [ArtworkPalette.RGB],
        fallback: RGB,
        userBlend: CGFloat
    ) -> RGB {
        func vividness(_ swatch: ArtworkPalette.RGB) -> Double {
            let peak = max(swatch.red, swatch.green, swatch.blue)
            return peak >= 0.20 ? peak - min(swatch.red, swatch.green, swatch.blue) : 0
        }
        guard let vivid = swatches.max(by: { vividness($0) < vividness($1) }), vividness(vivid) >= 0.12 else {
            return fallback
        }
        let sampled = RGB(r: vivid.red, g: vivid.green, b: vivid.blue)
        return sampled.blended(with: fallback, weight: userBlend)
    }

    private static func rgb(for accent: AppAccentColor) -> RGB {
        let rgb = accent.rgb
        return RGB(r: rgb.red, g: rgb.green, b: rgb.blue)
    }
}
#endif
