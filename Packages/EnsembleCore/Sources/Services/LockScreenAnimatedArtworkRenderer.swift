#if os(iOS)
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import EnsembleDomain
import MediaPlayer
import UIKit
import os

struct LockScreenAnimatedArtworkSpec: Sendable {
    let artworkID: String
    let artistName: String
    let cover: CGImage
    let tileImages: [CGImage]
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
    static let styleVersion = "v1-tilewall"
    static let fps: Int32 = 24
    static let durationSeconds = 10
    static let frameCount = durationSeconds * Int(fps)

    private enum RenderError: Error {
        case tileSheet, overlay, preview, writer, frame
    }

    private struct RGB {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat

        var uiColor: UIColor { UIColor(red: r, green: g, blue: b, alpha: 1) }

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

    private struct Palette {
        let primary: RGB
        let deepBackground: RGB
        let tileAccentDark: RGB
        let tileAccentBright: RGB
        let washTint: RGB
    }

    private static let tileSide: CGFloat = 210
    private static let tileGap: CGFloat = 18
    private static let tilePitch: CGFloat = tileSide + tileGap
    private static let gridCells = 4
    private static let sheetSide: CGFloat = tilePitch * CGFloat(gridCells)
    private static let tiltRadians: CGFloat = -8 * .pi / 180
    private static let sRGBSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private let ciContext: CIContext

    init() {
        let options: [CIContextOption: Any] = [
            .workingColorSpace: Self.sRGBSpace,
            .outputColorSpace: Self.sRGBSpace,
            .cacheIntermediates: false,
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            ciContext = CIContext(mtlDevice: device, options: options)
        } else {
            ciContext = CIContext(options: options)
        }
    }

    struct PreparedScene: @unchecked Sendable {
        let sheet: CIImage
        let overlays: [LockScreenAnimatedArtworkVariant: CIImage]
    }

    func prepareScene(for spec: LockScreenAnimatedArtworkSpec, variants: [LockScreenAnimatedArtworkVariant]) throws
        -> PreparedScene
    {
        let palette = resolvePalette(cover: spec.cover, key: spec.artworkID, userAccent: spec.userAccent)
        let sheet = try makeTileSheet(spec: spec, palette: palette)
        var overlays: [LockScreenAnimatedArtworkVariant: CIImage] = [:]
        for variant in variants {
            overlays[variant] = try makeOverlay(cover: spec.cover, variant: variant, palette: palette)
        }
        return PreparedScene(sheet: sheet, overlays: overlays)
    }

    func renderPreview(scene: PreparedScene, variant: LockScreenAnimatedArtworkVariant) throws -> UIImage {
        let frame = compositeFrame(scene: scene, variant: variant, progress: 0)
        let bounds = CGRect(x: 0, y: 0, width: variant.width, height: variant.height)
        guard let cgImage = ciContext.createCGImage(frame, from: bounds, format: .BGRA8, colorSpace: Self.sRGBSpace)
        else {
            throw RenderError.preview
        }
        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }

    func encodeVideo(
        scene: PreparedScene,
        variant: LockScreenAnimatedArtworkVariant,
        outputURL: URL
    ) async throws -> (duration: Duration, bytes: Int) {
        try Task.checkCancellation()
        let clock = ContinuousClock()
        let start = clock.now
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: outputURL.path) {
            try? fileManager.removeItem(at: outputURL)
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: variant.width,
                AVVideoHeightKey: variant.height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: variant == .tall ? 1_800_000 : 1_400_000,
                    AVVideoExpectedSourceFrameRateKey: Self.fps,
                ],
            ]
        )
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

        try await writeFrames(
            scene: scene,
            variant: variant,
            state: EncoderState(writer: writer, input: input, adaptor: adaptor, pool: pool)
        )

        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(Self.frameCount), timescale: Self.fps))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RenderError.writer }
        let bytes = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return (start.duration(to: clock.now), bytes)
    }

    private struct EncoderState: @unchecked Sendable {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let pool: CVPixelBufferPool
    }

    private func writeFrames(
        scene: PreparedScene,
        variant: LockScreenAnimatedArtworkVariant,
        state: EncoderState
    ) async throws {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let bounds = CGRect(x: 0, y: 0, width: variant.width, height: variant.height)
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
                        if cancelled.withLock({ $0 }) {
                            finish(.failure(CancellationError()))
                            return
                        }
                        guard state.writer.status == .writing else {
                            finish(.failure(state.writer.error ?? RenderError.writer))
                            return
                        }
                        guard frame < Self.frameCount else {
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
                                let progress = CGFloat(frame) / CGFloat(Self.frameCount)
                                let image = compositeFrame(scene: scene, variant: variant, progress: progress)
                                ciContext.render(image, to: pixelBuffer, bounds: bounds, colorSpace: Self.sRGBSpace)
                                let time = CMTime(value: CMTimeValue(frame), timescale: Self.fps)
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
        progress: CGFloat
    ) -> CIImage {
        let bounds = CGRect(x: 0, y: 0, width: variant.width, height: variant.height)
        let tile = CIFilter.affineTile()
        tile.inputImage = scene.sheet
        let centerX = bounds.midX
        let centerY = bounds.midY
        tile.transform = CGAffineTransform(translationX: centerX, y: centerY)
            .rotated(by: Self.tiltRadians)
            .translatedBy(x: -progress * Self.sheetSide, y: 0)
        let background = (tile.outputImage ?? scene.sheet).cropped(to: bounds)
        if let overlay = scene.overlays[variant] {
            return overlay.composited(over: background).cropped(to: bounds)
        }
        return background
    }

    private func makeTileSheet(spec: LockScreenAnimatedArtworkSpec, palette: Palette) throws -> CIImage {
        let size = CGSize(width: Self.sheetSide, height: Self.sheetSide)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        let images = spec.tileImages.isEmpty ? [spec.cover] : spec.tileImages
        let trimmedArtist = spec.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let textSlots: Set<Int> = trimmedArtist.isEmpty ? [] : [0 * 4 + 1, 1 * 4 + 3, 2 * 4 + 0, 3 * 4 + 2]

        let rendered = renderer.image { rendererContext in
            let cg = rendererContext.cgContext
            palette.deepBackground.uiColor.setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            let imageGrid = Self.assignPhotoGrid(imageCount: images.count, textSlots: textSlots)
            for row in 0..<Self.gridCells {
                for col in 0..<Self.gridCells {
                    let origin = CGPoint(
                        x: CGFloat(col) * Self.tilePitch + Self.tileGap / 2,
                        y: CGFloat(row) * Self.tilePitch + Self.tileGap / 2
                    )
                    let rect = CGRect(origin: origin, size: CGSize(width: Self.tileSide, height: Self.tileSide))
                    let slot = row * Self.gridCells + col
                    if let imageIndex = imageGrid[slot] {
                        drawPhotoTile(images[imageIndex], in: rect, context: cg)
                    } else {
                        drawBandNameTile(trimmedArtist, in: rect, palette: palette, context: cg)
                    }
                }
            }

            palette.washTint.uiColor.withAlphaComponent(0.28).setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            UIColor.black.withAlphaComponent(0.24).setFill()
            cg.fill(CGRect(origin: .zero, size: size))
        }

        guard let cgImage = rendered.cgImage else { throw RenderError.tileSheet }
        let base = CIImage(cgImage: cgImage)
        let extent = base.extent
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = base.clampedToExtent()
        blur.radius = 1.0
        guard let blurred = blur.outputImage?.cropped(to: extent) else { return base }
        return blurred
    }

    private static func assignPhotoGrid(imageCount: Int, textSlots: Set<Int>) -> [Int?] {
        let count = max(1, imageCount)
        let n = Self.gridCells
        var grid = [Int?](repeating: nil, count: n * n)
        var usage = [Int](repeating: 0, count: count)

        for row in 0..<n {
            for col in 0..<n {
                let slot = row * n + col
                guard !textSlots.contains(slot) else { continue }
                let neighbors = [
                    grid[row * n + ((col + n - 1) % n)],
                    grid[row * n + ((col + 1) % n)],
                    grid[((row + n - 1) % n) * n + col],
                    grid[((row + 1) % n) * n + col],
                ].compactMap { $0 }
                let forbidden = Set(neighbors)
                let candidates = (0..<count).sorted { lhs, rhs in
                    if usage[lhs] != usage[rhs] { return usage[lhs] < usage[rhs] }
                    return ((lhs + row * 2 + col) % count) < ((rhs + row * 2 + col) % count)
                }
                let chosen = candidates.first(where: { !forbidden.contains($0) }) ?? candidates[0]
                grid[slot] = chosen
                usage[chosen] += 1
            }
        }
        return grid
    }

    private func drawPhotoTile(_ image: CGImage, in rect: CGRect, context: CGContext) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 16)
        context.saveGState()
        context.addPath(path.cgPath)
        context.clip()

        let scale = max(rect.width / CGFloat(image.width), rect.height / CGFloat(image.height))
        let drawSize = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let drawRect = CGRect(
            x: rect.midX - drawSize.width / 2,
            y: rect.midY - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        UIImage(cgImage: image).draw(in: drawRect)
        context.restoreGState()

        UIColor.white.withAlphaComponent(0.12).setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    private func drawBandNameTile(_ name: String, in rect: CGRect, palette: Palette, context: CGContext) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 16)
        context.saveGState()
        context.addPath(path.cgPath)
        context.clip()

        let colors =
            [
                palette.tileAccentBright.uiColor.cgColor,
                palette.tileAccentDark.uiColor.cgColor,
            ] as CFArray
        if let gradient = CGGradient(colorsSpace: Self.sRGBSpace, colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: rect.minX, y: rect.minY),
                end: CGPoint(x: rect.maxX, y: rect.maxY),
                options: []
            )
        } else {
            palette.tileAccentDark.uiColor.setFill()
            context.fill(rect)
        }

        let inset = rect.insetBy(dx: 16, dy: 16)
        let uppercase = name.uppercased()
        let baseFontSize: CGFloat = uppercase.count <= 10 ? 28 : uppercase.count <= 18 ? 23 : 19
        let descriptor =
            UIFont.systemFont(ofSize: baseFontSize, weight: .heavy).fontDescriptor
            .withDesign(.rounded) ?? UIFont.systemFont(ofSize: baseFontSize, weight: .heavy).fontDescriptor
        let font = UIFont(descriptor: descriptor, size: baseFontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 1

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white.withAlphaComponent(0.92),
            .paragraphStyle: paragraph,
            .kern: 0.8,
        ]
        let attributed = NSAttributedString(string: uppercase, attributes: attributes)
        let measured = attributed.boundingRect(
            with: CGSize(width: inset.width, height: inset.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let textRect = CGRect(
            x: inset.minX,
            y: inset.midY - min(measured.height, inset.height) / 2,
            width: inset.width,
            height: min(measured.height + 2, inset.height)
        )
        attributed.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        context.restoreGState()

        UIColor.white.withAlphaComponent(0.20).setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    private func makeOverlay(
        cover: CGImage,
        variant: LockScreenAnimatedArtworkVariant,
        palette: Palette
    ) throws -> CIImage {
        let size = CGSize(width: variant.width, height: variant.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        let rendered = renderer.image { rendererContext in
            let cg = rendererContext.cgContext
            let vignetteColor = palette.deepBackground.uiColor

            if let topGradient = CGGradient(
                colorsSpace: Self.sRGBSpace,
                colors: [vignetteColor.withAlphaComponent(0.55).cgColor, vignetteColor.withAlphaComponent(0).cgColor]
                    as CFArray,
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
                colors: [vignetteColor.withAlphaComponent(0).cgColor, vignetteColor.withAlphaComponent(0.68).cgColor]
                    as CFArray,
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
            let cornerRadius = side * 0.055
            let coverPath = UIBezierPath(roundedRect: coverRect, cornerRadius: cornerRadius)

            cg.saveGState()
            cg.setShadow(
                offset: CGSize(width: 0, height: 14),
                blur: 32,
                color: UIColor.black.withAlphaComponent(0.52).cgColor
            )
            UIColor.black.setFill()
            coverPath.fill()
            cg.restoreGState()

            cg.saveGState()
            cg.addPath(coverPath.cgPath)
            cg.clip()
            UIImage(cgImage: cover).draw(in: coverRect)
            cg.restoreGState()

            UIColor.white.withAlphaComponent(0.18).setStroke()
            coverPath.lineWidth = 1.5
            coverPath.stroke()
        }

        guard let cgImage = rendered.cgImage else { throw RenderError.overlay }
        return CIImage(cgImage: cgImage)
    }

    private func resolvePalette(cover: CGImage, key: String, userAccent: AppAccentColor) -> Palette {
        let userRGB = Self.rgb(for: userAccent)
        let sampled = ArtworkPalette.resolve(from: UIImage(cgImage: cover), key: key).colors

        func vividness(_ swatch: ArtworkPalette.RGB) -> Double {
            let peak = max(swatch.red, swatch.green, swatch.blue)
            return peak >= 0.20 ? peak - min(swatch.red, swatch.green, swatch.blue) : 0
        }

        let primary: RGB
        if let vivid = sampled.max(by: { vividness($0) < vividness($1) }), vividness(vivid) >= 0.12 {
            let albumRGB = RGB(r: vivid.red, g: vivid.green, b: vivid.blue)
            primary = albumRGB.blended(with: userRGB, weight: 0.28)
        } else {
            primary = userRGB
        }

        return Palette(
            primary: primary,
            deepBackground: primary.scaled(by: 0.22),
            tileAccentDark: primary.scaled(by: 0.42),
            tileAccentBright: primary.blended(with: userRGB, weight: 0.45).scaled(by: 0.78),
            washTint: primary.blended(with: userRGB, weight: 0.35).scaled(by: 0.48)
        )
    }

    private static func rgb(for accent: AppAccentColor) -> RGB {
        switch accent {
        case .purple: RGB(r: 0.686, g: 0.322, b: 0.871)
        case .blue: RGB(r: 0.0, g: 0.478, b: 1.0)
        case .pink: RGB(r: 238 / 255, g: 47 / 255, b: 93 / 255)
        case .red: RGB(r: 1.0, g: 0.231, b: 0.188)
        case .orange: RGB(r: 236 / 255, g: 105 / 255, b: 34 / 255)
        case .yellow: RGB(r: 1.0, g: 0.800, b: 0.0)
        case .green: RGB(r: 0.204, g: 0.780, b: 0.349)
        }
    }
}
#endif
