import EnsembleCore
import XCTest
@testable import EnsembleUI

final class StereoGlowModelTests: XCTestCase {
    func testTilesMirrorChannelsWithBassInTheMiddle() {
        let displayed = StereoSpectrumBands.displayedBands
        let tileBands = (0..<StereoGlowModel.tileCount).map { index -> (StereoGlowModel.Channel, Int) in
            let source = StereoGlowModel.source(ofTile: index)
            return (source.channel, displayed[source.bandIndex])
        }
        XCTAssertEqual(tileBands.prefix(20).map(\.1), [255, 204, 179, 160, 128, 115, 102, 90, 80, 64, 51, 40, 25, 12, 10, 6, 4, 3, 2, 1])
        XCTAssertEqual(tileBands.suffix(20).map(\.1), [1, 2, 3, 4, 6, 10, 12, 25, 40, 51, 64, 80, 90, 102, 115, 128, 160, 179, 204, 255])
        XCTAssertTrue(tileBands.prefix(20).allSatisfy { $0.0 == .left })
        XCTAssertTrue(tileBands.suffix(20).allSatisfy { $0.0 == .right })

        // Zune lit tiles 14 and 25 for 958 Hz (band 10), on the side of its channel only.
        var bands = StereoSpectrumBands.silent
        bands.left[displayed.firstIndex(of: 10)!] = 0.9
        let lit = (0..<StereoGlowModel.tileCount).filter { StereoGlowModel.level(ofTile: $0, in: bands) > 0 }
        XCTAssertEqual(lit, [14])
    }

    func testTileSpansStepByOneFortyEighthAndOverlapNineDeep() {
        for index in [0, 14, 39] {
            let span = StereoGlowModel.tileSpan(ofTile: index, barWidth: 480)
            XCTAssertEqual(span.minX, CGFloat(index) / 48 * 480, accuracy: 1e-9)
            XCTAssertEqual(span.minX + span.width, CGFloat(index + 9) / 48 * 480, accuracy: 1e-9)
        }
    }

    func testRowResponseAndEase() {
        let cases: [(row: StereoGlowModel.Row, level: Float, scale: CGFloat, opacity: Float)] = [
            (.top, 0.5, 0.1875, 0.0625),
            (.bottom, 0.5, 0.375, 0.125),
            (.top, 1, 1.5, 0.5),
            (.bottom, 1, 1.5, 0.5),
            (.top, 0, 0, 0),
            (.bottom, 1.2, 1.5, 0.5),
        ]
        for test in cases {
            let response = test.row.response(to: test.level)
            XCTAssertEqual(response.scale, test.scale, accuracy: 1e-6, "\(test.row) at \(test.level)")
            XCTAssertEqual(response.opacity, test.opacity, accuracy: 1e-6, "\(test.row) at \(test.level)")
        }

        for row in StereoGlowModel.Row.allCases {
            let samples = stride(from: 0.0, through: 1.0, by: 0.05).map { StereoGlowModel.logEase($0, weight: row.easeWeight) }
            XCTAssertEqual(samples.first!, 0, accuracy: 1e-12)
            XCTAssertEqual(samples.last!, 1, accuracy: 1e-12)
            XCTAssertEqual(samples, samples.sorted(), "\(row) ease must only rise")
            XCTAssertGreaterThan(StereoGlowModel.logEase(0.5, weight: row.easeWeight), 0.5, "\(row) ease must be an ease-out")
        }
        XCTAssertGreaterThan(StereoGlowModel.logEase(0.25, weight: 2), StereoGlowModel.logEase(0.25, weight: 1), "Weight 2 starts faster")
    }

    func testHueRotationKeepsSaturationAndBrightness() {
        let cases: [(color: StereoGlowModel.RGB, degrees: Double, expected: StereoGlowModel.RGB)] = [
            (.init(red: 1, green: 0, blue: 0), -35, .init(red: 1, green: 0, blue: 35.0 / 60)),
            (.init(red: 0, green: 0, blue: 1), 120, .init(red: 1, green: 0, blue: 0)),
            (.init(red: 0.5, green: 0.5, blue: 0.5), -35, .init(red: 0.5, green: 0.5, blue: 0.5)),
        ]
        for test in cases {
            let rotated = StereoGlowModel.hueRotated(test.color, degrees: test.degrees)
            XCTAssertEqual(rotated.red, test.expected.red, accuracy: 1e-9)
            XCTAssertEqual(rotated.green, test.expected.green, accuracy: 1e-9)
            XCTAssertEqual(rotated.blue, test.expected.blue, accuracy: 1e-9)
        }
    }

    func testBottomRowIsTheAccentAndZunePinkGivesZuneOrangeAbove() {
        let zunePink = StereoGlowModel.RGB(red: 238 / 255, green: 47 / 255, blue: 93 / 255)
        let zuneOrange = StereoGlowModel.RGB(red: 236 / 255, green: 105 / 255, blue: 34 / 255)
        XCTAssertEqual(StereoGlowModel.Row.bottom.color(accent: zunePink), zunePink)
        let top = StereoGlowModel.Row.top.color(accent: zunePink)
        XCTAssertEqual(hue(of: top), hue(of: zuneOrange), accuracy: 1.5)
    }

    /// Hue angle in degrees, from the circular approximation of the colour hexagon.
    private func hue(of color: StereoGlowModel.RGB) -> Double {
        let angle = atan2(sqrt(3) * (color.green - color.blue), 2 * color.red - color.green - color.blue) * 180 / .pi
        return angle < 0 ? angle + 360 : angle
    }

    func testSpritesFadeAtTheEdgesAndTop() {
        for row in StereoGlowModel.Row.allCases {
            XCTAssertEqual(StereoGlowModel.spriteAlpha(x: 0, y: 1, row: row), 0)
            XCTAssertEqual(StereoGlowModel.spriteAlpha(x: 1, y: 1, row: row), 0)
            XCTAssertEqual(StereoGlowModel.spriteAlpha(x: 0.5, y: 0, row: row), 0)
            XCTAssertGreaterThan(StereoGlowModel.spriteAlpha(x: 0.7, y: 1, row: row), 0.5)
            let sprite = StereoGlowModel.makeSprite(row: row, color: .init(red: 1, green: 0.4, blue: 0.1))
            XCTAssertEqual(sprite?.width, StereoGlowModel.spriteWidth)
            XCTAssertEqual(sprite?.height, StereoGlowModel.spriteHeight)
        }
    }
}
