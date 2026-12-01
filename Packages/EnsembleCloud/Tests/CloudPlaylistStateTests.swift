import XCTest
@testable import EnsembleCloud

final class CloudPlaylistStateTests: XCTestCase {
    func testRecordNameTypeAndTimeRules() {
        let root = CloudPlaylistRecord.rootName
        let item = UUID().uuidString
        let rows: [(String, String, CloudPlaylistDecoded)] = [
            (root, CloudPlaylistRecord.rootType, .unreadable(.newer)),
            (item, CloudPlaylistRecord.itemType, .unreadable(.newer)),
            (root, CloudPlaylistRecord.itemType, .unreadable(.malformed)),
            (item, CloudPlaylistRecord.rootType, .unreadable(.malformed)),
            ("cloudkit.zoneshare", "cloudkit.share", .foreign),
        ]
        for (name, type, expected) in rows {
            XCTAssertEqual(CloudPlaylistRecord.decode(name: name, type: type) {
                $0 == CloudPlaylistRecord.Field.schemaVersion ? Int64(9) : nil
            }, expected)
        }

        let start = Date(timeIntervalSince1970: 1_796_153_502.4074)
        let stamped = CloudPlaylistItem.stamped(Array(repeating: CloudPlaylistItem(addedAt: start, title: "Song"), count: 200), from: start)
        XCTAssertEqual(stamped.map { Int64(($0.addedAt.timeIntervalSince1970 * 1000).rounded()) },
                       Array(Int64(1_796_153_502_407)..<1_796_153_502_607))
    }
}
