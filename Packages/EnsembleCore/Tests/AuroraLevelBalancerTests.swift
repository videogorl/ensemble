import XCTest
@testable import EnsembleCore

final class AuroraLevelBalancerTests: XCTestCase {
    func testLoudMusicSettlesWithItsMovementAndQuietMusicIsUnchanged() {
        for (level, settledLevel) in [(0.1, 0.1), (0.6, 0.2)] {
            var balancer = AuroraLevelBalancer()
            var output: [Double] = []
            // Start below the limit, then hold the level for 20 seconds.
            _ = balancer.balance(Array(repeating: 0.05, count: LiveFrequencyBands.bandCount))
            let first = balancer.balance(Array(repeating: level, count: LiveFrequencyBands.bandCount))
            XCTAssertEqual(first[12], level, accuracy: 0.001, "A sudden rise should start at full strength")
            for _ in 0..<Int(LiveFrequencyBands.framesPerSecond * 20) {
                output = balancer.balance(Array(repeating: level, count: LiveFrequencyBands.bandCount))
            }
            XCTAssertEqual(output[12], settledLevel, accuracy: 0.01)

            let beat = balancer.balance(Array(repeating: level + 0.1, count: LiveFrequencyBands.bandCount))
            XCTAssertEqual(beat[12] - output[12], 0.1, accuracy: 0.002, "Beats should keep their size")
        }
    }
}
