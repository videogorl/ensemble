#if os(iOS)
import CoreImage
import XCTest

@testable import EnsembleCore

final class LockScreenArtistSlideshowTests: XCTestCase {
    func testArtistLoopClosesWithoutAFrameJump() throws {
        let bounds = CGRect(x: 0, y: 0, width: 120, height: 160)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CIContext(options: [.workingColorSpace: colorSpace])
        let photoBounds = CGRect(x: 0, y: 0, width: 240, height: 160)
        let stripe = CIImage(color: .white).cropped(to: CGRect(x: 80, y: 0, width: 30, height: 160))
        let photos = [CIColor.red, .blue].map { color in
            let image = stripe.composited(over: CIImage(color: color).cropped(to: photoBounds))
            return LockScreenArtistSlideshow.Photo(image: image, faces: [])
        }
        let frameCount = LockScreenArtistSlideshow.duration * Int(LockScreenAnimatedArtworkRenderer.ambientFPS)

        func pixels(_ image: CIImage) -> [UInt8] {
            let stride = Int(bounds.width) * 4
            var bytes = [UInt8](repeating: 0, count: stride * Int(bounds.height))
            bytes.withUnsafeMutableBytes { buffer in
                context.render(
                    image,
                    toBitmap: buffer.baseAddress!,
                    rowBytes: stride,
                    bounds: bounds,
                    format: .RGBA8,
                    colorSpace: colorSpace
                )
            }
            return bytes
        }

        func meanDifference(_ lhs: [UInt8], _ rhs: [UInt8]) -> Double {
            zip(lhs, rhs).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(lhs.count)
        }

        for count in 1...2 {
            let slideshow = try LockScreenArtistSlideshow(
                photos: Array(photos.prefix(count)),
                name: "Artist Name",
                accent: .init(red: 0.5, green: 0.8, blue: 0.7),
                size: bounds.size,
                colorSpace: colorSpace
            )
            let first = pixels(slideshow.frame(0, frameCount: frameCount))
            let second = pixels(slideshow.frame(1, frameCount: frameCount))
            let last = pixels(slideshow.frame(frameCount - 1, frameCount: frameCount))
            let quarter = pixels(slideshow.frame(frameCount / 4, frameCount: frameCount))
            XCTAssertLessThanOrEqual(
                meanDifference(last, first), meanDifference(first, second) * 1.5 + 1, "Artist loop with \(count) photos"
            )
            XCTAssertNotEqual(last, first)
            XCTAssertNotEqual(first, quarter)
        }
    }
}
#endif
