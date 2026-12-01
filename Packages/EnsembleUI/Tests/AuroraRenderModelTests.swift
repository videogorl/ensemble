import XCTest
import MetalKit
@testable import EnsembleUI

final class AuroraRenderModelTests: XCTestCase {
    @MainActor
    func testDrawingDoesNotReenterThroughPausedResizeCallback() {
        let renderer = AuroraMetalRenderer(renderModel: AuroraRenderModel())
        let view = ResizeDuringDrawView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        view.isPaused = true
        view.delegate = renderer
        renderer.draw(in: view)
        XCTAssertEqual(view.drawableRequests, 1)
        renderer.draw(in: view)
        XCTAssertEqual(view.drawableRequests, 2, "The next independent draw must still run")
    }

    func testDisplaySamplingTrimsSparseLowsAndMirrorsActiveRangeWithWidth() {
        let model = AuroraRenderModel()
        model.advance(targetBands: (0..<24).map { Double($0) / 23 }, at: 0)
        let source = model.renderedBands
        for (width, upperIndex) in [(390.0, 18.0), (665.0, 20.5), (900.0, 23.0), (1200.0, 23.0)] {
            for count in [24, 48, 60] {
                let samples = model.displayBands(width: width, count: count)
                XCTAssertEqual(samples.count, count)
                let edgeValue = (source[Int(floor(upperIndex))] + source[Int(ceil(upperIndex))]) / 2
                XCTAssertEqual(samples.first!, edgeValue)
                XCTAssertEqual(samples.last!, edgeValue)
                XCTAssertEqual(samples[count / 2 - 1], source[8])
                XCTAssertEqual(samples[count / 2], source[8])
                for index in 0..<(count / 2) {
                    XCTAssertEqual(samples[index], samples[count - 1 - index], accuracy: 0.000001)
                    if index > 0 { XCTAssertLessThanOrEqual(samples[index], samples[index - 1]) }
                }
            }
        }
    }

    func testAttackAndReleasePreserveDynamicsAcrossUpdateRates() {
        for rate in [15, 30, 60] {
            let model = AuroraRenderModel()
            let quiet = Array(repeating: 0.1, count: 24)
            model.advance(targetBands: quiet, at: 0)
            let initial = model.renderedBands[12]
            for tick in 1...(rate / 5) {
                model.advance(targetBands: Array(repeating: 0.8, count: 24), at: Double(tick) / Double(rate))
            }
            let peak = model.renderedBands[12]
            XCTAssertEqual(peak, 0.8 + (initial - 0.8) * exp(-0.2 / 0.015), accuracy: 0.000001)
            for tick in 1...rate {
                model.advance(targetBands: quiet, at: 0.2 + Double(tick) / Double(rate))
            }
            XCTAssertEqual(model.renderedBands[12], 0.1 + (peak - 0.1) * exp(-1 / 0.15), accuracy: 0.000001)
        }
    }
}

private final class ResizeDuringDrawView: MTKView {
    var drawableRequests = 0

    override var currentDrawable: CAMetalDrawable? {
        drawableRequests += 1
        // Bound the regression so a missing guard fails instead of overflowing the test stack.
        if drawableRequests < 3 {
            delegate?.mtkView(self, drawableSizeWillChange: drawableSize)
        }
        return nil
    }

    override func draw() {
        delegate?.draw(in: self)
    }
}
