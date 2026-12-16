import AVFoundation
import XCTest

@testable import EnsembleCore

final class StreamingRenderSlotTests: XCTestCase {
    func testRepeatedRendersKeepTheCallDepthConstant() {
        let slot = StreamingRenderSlot()
        var depths: Set<Int> = []
        slot.install { _, _, _, _ in
            depths.insert(Thread.callStackReturnAddresses.count)
            return noErr
        }

        var silent = ObjCBool(false)
        var timestamp = AudioTimeStamp()
        var bufferList = AudioBufferList()
        for _ in 0..<100 {
            XCTAssertEqual(slot.render(&silent, &timestamp, 0, &bufferList), noErr)
        }

        XCTAssertEqual(depths.count, 1)
    }
}
