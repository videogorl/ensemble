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

    func testASummaryCarriesWhatSortingNeedsAndAnOlderOneStillDecodes() throws {
        let created = Date(timeIntervalSince1970: 1_000), added = Date(timeIntervalSince1970: 2_000)
        var file = CloudPlaylistFile(CloudPlaylistID(uuid: UUID()))
        file.root = .init(value: CloudPlaylistRoot(title: "Mix", createdAt: created))
        XCTAssertEqual(file.summary?.modifiedAt, created, "an empty playlist was last changed when it was made")

        file.items = [
            UUID().uuidString: CloudPlaylistItem(addedAt: added, title: "A", durationMs: 90_500),
            UUID().uuidString: CloudPlaylistItem(addedAt: created, title: "B"),
        ]
        XCTAssertEqual(file.summary?.createdAt, created)
        XCTAssertEqual(file.summary?.modifiedAt, added, "the newest song stands in until iCloud gives a date")
        XCTAssertEqual(file.summary?.duration, 90.5)

        file.modifiedAt = Date(timeIntervalSince1970: 3_000)
        XCTAssertEqual(file.summary?.modifiedAt, file.modifiedAt, "a rename is later than any song")

        // An index entry written before the dates were kept.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(file.summary)) as? [String: Any])
        for key in ["createdAt", "modifiedAt", "duration"] { json[key] = nil }
        let older = try JSONDecoder().decode(CloudPlaylistSummary.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(older.createdAt)
        XCTAssertEqual(older.duration, 0)
        XCTAssertEqual(older.itemCount, 2)
    }
}
