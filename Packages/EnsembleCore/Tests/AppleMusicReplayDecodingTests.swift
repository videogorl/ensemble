import XCTest
@testable import EnsembleCore

final class AppleMusicReplayDecodingTests: XCTestCase {
    private func decode(_ json: String) throws -> AppleMusicSummaries {
        try JSONDecoder().decode(AppleMusicSummaries.self, from: Data(json.utf8))
    }

    func testCapturedSampleYieldsTheRankedCatalogSongIDs() throws {
        let sample = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/reference/apple-music-summaries-sample.json")
        let top = try JSONDecoder().decode(AppleMusicSummaries.self, from: Data(contentsOf: sample)).topSongs
        XCTAssertEqual(top.year, 2026)
        XCTAssertEqual(top.ids, ["1073512097", "1744253558", "6793692936"])
    }

    func testUnexpectedShapesReadAsNoSongsAndRepeatsAreDropped() throws {
        for json in [
            "{}", #"{"data":[]}"#, #"{"data":[{}]}"#, #"{"data":[{"views":{"top-songs":{}}}]}"#,
            #"{"data":[{"views":{"top-songs":{"data":[{"relationships":{"song":{"data":[]}}},{"relationships":{"song":{"data":[{"id":""}]}}}]}}}]}"#
        ] {
            let top = try decode(json).topSongs
            XCTAssertTrue(top.ids.isEmpty, json)
        }
        XCTAssertThrowsError(try decode(#"{"data":"nope"}"#))

        let repeated = try decode(#"""
        {"data":[{"attributes":{"year":2025},"views":{"top-songs":{"data":[
          {"relationships":{"song":{"data":[{"id":"1"}]}}},
          {"relationships":{"song":{"data":[{"id":"2"}]}}},
          {"relationships":{"song":{"data":[{"id":"1"}]}}}]}}}]}
        """#).topSongs
        XCTAssertEqual(repeated.year, 2025)
        XCTAssertEqual(repeated.ids, ["1", "2"])
    }
}
