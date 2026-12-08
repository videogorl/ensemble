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
        let ranked = CloudPlaylistItem(addedAt: start, title: "Song", position: 3)
        let stamped = CloudPlaylistItem.stamped(Array(repeating: ranked, count: 200), from: start)
        XCTAssertEqual(stamped.map { Int64(($0.addedAt.timeIntervalSince1970 * 1000).rounded()) },
                       Array(Int64(1_796_153_502_407)..<1_796_153_502_607))
        XCTAssertTrue(stamped.allSatisfy { $0.position == nil }, "An added song follows the songs already there")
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

        // Share info keeps who is still invited and whether the link is open; an older file has neither.
        let share = CloudPlaylistShareInfo(access: .owner, sharedWith: 1, recordName: "share", invited: 2, isLinkOpen: true)
        XCTAssertEqual(try JSONDecoder().decode(CloudPlaylistShareInfo.self, from: JSONEncoder().encode(share)), share)
        let olderShare = try JSONDecoder().decode(
            CloudPlaylistShareInfo.self, from: Data(#"{"access":"owner","sharedWith":3,"recordName":"share"}"#.utf8)
        )
        XCTAssertEqual(olderShare, CloudPlaylistShareInfo(access: .owner, sharedWith: 3, recordName: "share"))
    }

    func testOwnerSharingLine() {
        let owned = CloudPlaylistID(uuid: UUID())
        let cases: [(id: CloudPlaylistID, share: CloudPlaylistShareInfo?, line: String?, active: Bool)] = [
            (owned, nil, nil, false),
            (owned, .init(access: .owner), nil, false),
            (owned, .init(access: .owner, sharedWith: 1), "Shared with 1 person", true),
            (owned, .init(access: .owner, sharedWith: 3, invited: 2), "Shared with 3 people · 2 invited", true),
            (owned, .init(access: .owner, invited: 1), "Invited · no one has joined yet", true),
            (owned, .init(access: .owner, isLinkOpen: true), "Invited · no one has joined yet", true),
            (CloudPlaylistID(uuid: UUID(), owner: "_other"), .init(access: .edit, sharedWith: 2, invited: 1), nil, true),
        ]
        for (index, row) in cases.enumerated() {
            let summary = CloudPlaylistSummary(id: row.id, title: "Mix", itemCount: 0, isNewerSchema: false, share: row.share)
            XCTAssertEqual(summary.ownerSharingText, row.line, "case \(index)")
            XCTAssertEqual(summary.isSharingActive, row.active, "case \(index)")
        }
    }

    func testAReorderWritesOnlyTheSongsThatMoveAndOrdersByPosition() {
        let names = (0..<5).map { _ in UUID().uuidString }
        let start = Date(timeIntervalSince1970: 1_000)
        var items = Dictionary(
            uniqueKeysWithValues: names.enumerated().map {
                ($1, CloudPlaylistItem(addedAt: start.addingTimeInterval(Double($0)), title: "Song \($0)"))
            })
        func order() -> [String] { CloudPlaylistStore.ordered(items).map(\.key) }
        func apply(_ changes: [String: Double]) { for (name, position) in changes { items[name]?.position = position } }
        XCTAssertEqual(order(), names)

        let reversed = Array(names.reversed())
        let first = CloudPlaylistItem.positions(for: reversed, in: items)
        XCTAssertEqual(first.count, 5, "the first reorder numbers every song")
        apply(first)
        XCTAssertEqual(order(), reversed)

        var moved = reversed
        moved.insert(moved.remove(at: 4), at: 1)
        let one = CloudPlaylistItem.positions(for: moved, in: items)
        XCTAssertEqual(Array(one.keys), [moved[1]], "a drag writes only the dragged song")
        apply(one)
        XCTAssertEqual(order(), moved)

        let later = UUID().uuidString
        items[later] = CloudPlaylistItem(addedAt: start.addingTimeInterval(-60), title: "Added by an older build")
        XCTAssertEqual(order().last, later, "a song without a position follows the ordered ones")

        for _ in 0..<80 {
            moved.insert(moved.remove(at: 3), at: 1)
            let changes = CloudPlaylistItem.positions(for: moved, in: items)
            XCTAssertFalse(changes.isEmpty)
            apply(changes)
            XCTAssertEqual(Array(order().prefix(5)), moved, "squeezing between neighbours renumbers when room runs out")
        }
    }
}
