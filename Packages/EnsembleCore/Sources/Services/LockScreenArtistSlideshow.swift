#if os(iOS)
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import UIKit

struct LockScreenArtistSlideshow: Sendable {
    struct Photo: Sendable {
        let image: CIImage
        let faces: [ArtistDetectedFace]
    }

    struct Transition: Equatable {
        let incomingIndex: Int
        let incomingTime: TimeInterval
        let outgoingTime: TimeInterval?
        let opacity: CGFloat

        init(time: TimeInterval, hasSecondPhoto: Bool) {
            let elapsed = time.truncatingRemainder(dividingBy: Double(LockScreenArtistSlideshow.duration))
            let sweep = ArtistBackdropFrame.sweepDuration
            let fade = ArtistBackdropFrame.crossfadeDuration
            let wrapFade = Double(LockScreenArtistSlideshow.duration) - fade
            if hasSecondPhoto, elapsed >= wrapFade {
                incomingIndex = 0
                incomingTime = elapsed - Double(LockScreenArtistSlideshow.duration)
                outgoingTime = elapsed - sweep
                opacity = Self.ease((elapsed - wrapFade) / fade)
            } else if hasSecondPhoto, elapsed >= sweep {
                incomingIndex = 1
                incomingTime = elapsed - sweep
                outgoingTime = incomingTime < fade ? elapsed : nil
                opacity = Self.ease(min(1, incomingTime / fade))
            } else {
                incomingIndex = 0
                incomingTime = elapsed
                outgoingTime = nil
                opacity = 1
            }
        }

        private static func ease(_ progress: Double) -> CGFloat {
            progress * progress * (3 - 2 * progress)
        }
    }

    static let duration = 2 * Int(ArtistBackdropFrame.sweepDuration)
    private static let referenceWidth: CGFloat = 390

    private let photos: [Photo]
    private let bounds: CGRect
    private let viewport: CGSize
    private let pixelScale: CGFloat
    private let nameLayout: ArtistNameLayout
    private let nameImage: CIImage?
    private let scrim: CIImage
    private let blurMask: CIImage

    init(
        photos: [Photo],
        name: String,
        accent: ArtworkPalette.RGB,
        size: CGSize,
        colorSpace: CGColorSpace
    ) throws {
        self.photos = photos
        bounds = CGRect(origin: .zero, size: size)
        pixelScale = size.width / Self.referenceWidth
        viewport = CGSize(width: size.width / pixelScale, height: size.height / pixelScale)
        nameLayout = ArtistNameLayout.compute(name: name, viewport: viewport, reduceMotion: false)
        nameImage = Self.makeNameImage(layout: nameLayout, accent: accent, scale: pixelScale, colorSpace: colorSpace)
        scrim = try Self.makeScrim(bounds: bounds, colorSpace: colorSpace)

        let lowerMask = CIFilter.linearGradient()
        lowerMask.point0 = CGPoint(x: 0, y: bounds.height * (1 - ArtistBackdropScrim.blurEnd))
        lowerMask.point1 = CGPoint(x: 0, y: bounds.height * (1 - ArtistBackdropScrim.blurStart))
        lowerMask.color0 = .white
        lowerMask.color1 = .black
        guard let mask = lowerMask.outputImage else { throw RenderError.scrim }
        blurMask = mask.cropped(to: bounds)
    }

    func frame(_ index: Int, frameCount: Int) -> CIImage {
        let time = Double(index) / Double(frameCount - 1) * Double(Self.duration)
        let transition = Transition(time: time, hasSecondPhoto: photos.count == 2)
        let incoming = slide(at: transition.incomingTime, index: transition.incomingIndex)
        var background = incoming.image
        var nameY = incoming.nameY

        if let outgoingTime = transition.outgoingTime {
            let outgoing = slide(at: outgoingTime, index: 1 - transition.incomingIndex)
            let dissolve = CIFilter.dissolveTransition()
            dissolve.inputImage = outgoing.image
            dissolve.targetImage = incoming.image
            dissolve.time = Float(transition.opacity)
            background = dissolve.outputImage ?? incoming.image
            nameY = outgoing.nameY + (incoming.nameY - outgoing.nameY) * transition.opacity
        }

        if let nameImage {
            let nameOffset = nameLayout.horizontalOffset(at: time, reduceMotion: false) * pixelScale
            let text = nameImage.transformed(
                by: CGAffineTransform(
                    translationX: bounds.midX + nameOffset - nameImage.extent.midX,
                    y: bounds.height - nameY - nameImage.extent.midY
                ))
            let overlay = CIFilter.overlayBlendMode()
            overlay.inputImage = text
            overlay.backgroundImage = background
            background = (overlay.outputImage ?? background).cropped(to: bounds)
        }

        let blur = background.clampedToExtent().applyingGaussianBlur(sigma: 8 * pixelScale).cropped(to: bounds)
        let material = CIFilter.blendWithMask()
        material.inputImage = blur
        material.backgroundImage = background
        material.maskImage = blurMask
        return scrim.composited(over: material.outputImage ?? background).cropped(to: bounds)
    }

    private func slide(at time: TimeInterval, index: Int) -> (image: CIImage, nameY: CGFloat) {
        let photo = photos[index]
        let extent = photo.image.extent
        let frame = ArtistBackdropFrame.compute(
            imageSize: extent.size,
            viewport: viewport,
            faces: photo.faces,
            time: time,
            reduceMotion: false,
            reversePan: index == 1,
            allowsMirroredBottomExtension: true
        )

        let width = frame.baseSize.width * frame.scale * pixelScale
        let height = frame.baseSize.height * frame.scale * pixelScale
        let left =
            ((viewport.width - frame.baseSize.width) / 2
                + frame.scaleAnchor.x * frame.baseSize.width * (1 - frame.scale) + frame.offset.width) * pixelScale
        let top =
            ((viewport.height - frame.baseSize.height) / 2
                + frame.scaleAnchor.y * frame.baseSize.height * (1 - frame.scale) + frame.offset.height) * pixelScale
        let bottom = bounds.height - top - height
        let transform = CGAffineTransform(translationX: left, y: bottom)
            .scaledBy(x: width / extent.width, y: height / extent.height)
            .translatedBy(x: -extent.minX, y: -extent.minY)
        let positioned = photo.image.transformed(by: transform)
        if bottom > 0 {
            let reflection = CGAffineTransform(translationX: 0, y: bottom * 2)
                .scaledBy(x: 1, y: -1)
            let mirrored = positioned.transformed(by: reflection)
            return (positioned.composited(over: mirrored).cropped(to: bounds), frame.nameY * pixelScale)
        }
        return (positioned.cropped(to: bounds), frame.nameY * pixelScale)
    }

    private enum RenderError: Error {
        case scrim
    }

    private static func makeNameImage(
        layout: ArtistNameLayout,
        accent: ArtworkPalette.RGB,
        scale: CGFloat,
        colorSpace: CGColorSpace
    ) -> CIImage? {
        guard !layout.lines.isEmpty else { return nil }
        let font = UIFont.systemFont(ofSize: layout.fontSize, weight: .black)
        let advance = font.lineHeight + layout.lineSpacing
        let height = font.lineHeight + CGFloat(layout.lines.count - 1) * advance
        guard let linearSpace = CGColorSpace(name: CGColorSpace.linearSRGB),
            let tint = CGColor(colorSpace: linearSpace, components: [accent.red, accent.green, accent.blue, 0.60]),
            let context = CGContext(
                data: nil,
                width: Int(ceil((layout.maxLineWidth + layout.fontSize * 0.2) * scale)),
                height: Int(ceil(height * scale)),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }

        context.scaleBy(x: scale, y: scale)
        let centerX = CGFloat(context.width) / (2 * scale)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): tint,
        ]
        for (index, word) in layout.lines.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: attributes))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.textPosition = CGPoint(x: centerX - width / 2, y: height - font.ascender - CGFloat(index) * advance)
            CTLineDraw(line, context)
        }
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    private static func makeScrim(bounds: CGRect, colorSpace: CGColorSpace) throws -> CIImage {
        let stops = ArtistBackdropScrim.stops(usesFade: false)
        guard
            let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: stops.map { UIColor(white: 0, alpha: $0.opacity).cgColor } as CFArray,
                locations: stops.map(\.location)
            ),
            let context = CGContext(
                data: nil,
                width: 1,
                height: Int(bounds.height),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { throw RenderError.scrim }
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: bounds.height),
            end: .zero,
            options: []
        )
        guard let image = context.makeImage() else { throw RenderError.scrim }
        return CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: bounds.width, y: 1))
    }
}
#endif
