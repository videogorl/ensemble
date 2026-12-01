import XCTest
@testable import EnsembleCloud

final class CloudPlaylistStateTests: XCTestCase {
    private static let zone = CloudPlaylistRecord.zoneName(for: UUID())
    private static let otherZone = CloudPlaylistRecord.zoneName(for: UUID())
    private static let fields = Data("fields".utf8)
    private static let root = CloudPlaylistRoot(title: "Mix", createdAt: Date(timeIntervalSince1970: 100))
    private static let song = CloudPlaylistItem(addedAt: Date(timeIntervalSince1970: 200), title: "Song")
    private static let rootRecord = CloudPlaylistFetched.decoded(.root(root), systemFields: fields)
    private static let songRecord = CloudPlaylistFetched.decoded(.item(song), systemFields: fields)
    private static let newerRecord = CloudPlaylistFetched.decoded(.unreadable(.newer), systemFields: fields)

    /// A synced file with root, items "a" and "b", and a zone token.
    private static func savedFile() -> CloudPlaylistFile {
        var file = CloudPlaylistFile(zoneName: zone, ownerName: "_defaultOwner")
        var read = CloudPlaylistZoneRead()
        read.append(records: ["playlist": rootRecord, "a": songRecord, "b": songRecord], deletions: [], token: Data("t1".utf8), moreComing: false)
        XCTAssertTrue(file.apply(read))
        return file
    }

    private static func read(
        _ records: [String: CloudPlaylistFetched],
        deletions: Set<String> = [],
        complete: Bool = true,
        fromScratch: Bool = false
    ) -> CloudPlaylistZoneRead {
        var read = CloudPlaylistZoneRead(fromScratch: fromScratch)
        read.append(records: records, deletions: deletions, token: Data("t2".utf8), moreComing: !complete)
        return read
    }

    func testFetchesNeverRemoveSavedDataWithoutAnExplicitDeletion() {
        typealias File = CloudPlaylistFile
        let cases: [(label: String, check: () -> Void)] = [
            ("zone read paging: later pages win, deletions and modifications cancel", {
                var read = CloudPlaylistZoneRead()
                read.append(records: ["a": Self.songRecord, "b": Self.songRecord], deletions: [], token: Data("p1".utf8), moreComing: true)
                XCTAssertFalse(read.isComplete)
                read.append(records: ["c": Self.songRecord], deletions: ["a"], token: Data("p2".utf8), moreComing: false)
                XCTAssertEqual(Set(read.records.keys), ["b", "c"])
                XCTAssertEqual(read.deletions, ["a"])
                XCTAssertEqual(read.token, Data("p2".utf8))
                XCTAssertTrue(read.isComplete)
            }),
            ("a missing page saves nothing and keeps the work entry", {
                var file = Self.savedFile()
                let before = file
                XCTAssertFalse(file.apply(Self.read(["a": .failed], deletions: ["b"], complete: false)))
                XCTAssertEqual(file, before)
            }),
            ("unreadable and failed records keep a saved copy or a placeholder", {
                var file = Self.savedFile()
                XCTAssertTrue(file.apply(Self.read(["a": Self.newerRecord, "b": .failed, "c": Self.newerRecord, "d": .failed])))
                XCTAssertTrue(file.hasFailedRecords, "a failed record keeps the zone's work entry")
                XCTAssertEqual(file.items["a"]?.value, Self.song)
                XCTAssertEqual(file.items["a"]?.problem, .unreadable(.newer))
                XCTAssertEqual(file.items["b"]?.value, Self.song)
                XCTAssertEqual(file.items["b"]?.problem, .failed)
                XCTAssertNil(file.items["c"]?.value)
                XCTAssertEqual(file.items["c"]?.problem, .unreadable(.newer))
                XCTAssertNil(file.items["d"]?.value)
                XCTAssertEqual(file.rereadIDs { _ in true }, ["b", "d"], "failed records are reread on every fetch")
                XCTAssertEqual(file.rereadIDs { $0 == "a" }, ["b", "c", "d"], "unreadable ones once per launch, by record")
                // unknownItem or a failure on reread changes nothing; a readable reread clears the marker.
                file.applyReread(nil, for: "b")
                file.applyReread(.failed, for: "b")
                XCTAssertEqual(file.items["b"]?.problem, .failed)
                file.applyReread(Self.songRecord, for: "b")
                file.applyReread(.decoded(.foreign, systemFields: Self.fields), for: "d")
                XCTAssertNil(file.items["d"], "a failed record that turns out not to be ours is dropped")
                XCTAssertFalse(file.hasFailedRecords)
                // Records of other types, such as a zone share, are skipped.
                _ = file.apply(Self.read(["cloudkit.zoneshare": .decoded(.foreign, systemFields: Self.fields)]))
                XCTAssertNil(file.items["cloudkit.zoneshare"])
            }),
            ("item deletions in the feed remove the item and its catalog match", {
                var file = Self.savedFile()
                file.saveCatalogMatch("cat-1", for: "a")
                file.saveCatalogMatch("cat-9", for: "gone")
                XCTAssertEqual(file.catalogMatches, ["a": "cat-1"], "a match for a missing item is dropped")
                XCTAssertTrue(file.apply(Self.read([:], deletions: ["a"])))
                XCTAssertNil(file.items["a"])
                XCTAssertTrue(file.catalogMatches.isEmpty)
                XCTAssertEqual(file.zoneToken, Data("t2".utf8))
            }),
            ("from-scratch read without a valid root changes nothing, not even the saved cursor", {
                // A newer item named `playlist` decodes as malformed, never as a root.
                let newerItemAsRoot = CloudPlaylistRecord.decode(name: "playlist", type: CloudPlaylistRecord.itemType) { name in
                    name == "schemaVersion" ? Int64(9) : nil
                }
                XCTAssertEqual(newerItemAsRoot, .unreadable(.malformed))
                let misplaced: [CloudPlaylistFetched?] = [nil, .failed, .decoded(newerItemAsRoot, systemFields: Self.fields)]
                for root in misplaced {
                    var file = Self.savedFile()
                    let before = file
                    var records: [String: CloudPlaylistFetched] = ["c": Self.songRecord]
                    records["playlist"] = root
                    XCTAssertFalse(file.apply(Self.read(records, fromScratch: true)))
                    XCTAssertEqual(file, before, "items and the cursor stay after an expired zone cursor")
                }
            }),
            ("complete from-scratch read with a valid root removes only missing IDs", {
                var file = Self.savedFile()
                XCTAssertTrue(file.apply(Self.read(["playlist": Self.newerRecord, "a": .failed, "c": Self.songRecord], fromScratch: true)))
                XCTAssertEqual(Set(file.items.keys), ["a", "c"], "b is gone; failed a keeps its copy")
                XCTAssertEqual(file.items["a"]?.value, Self.song)
                XCTAssertEqual(file.root?.value, Self.root, "a newer root keeps the last readable copy")
                XCTAssertFalse(file.isEditable, "a newer root is read-only")
                XCTAssertEqual(file.zoneToken, Data("t2".utf8))
            }),
            ("root deletion keeps the playlist read-only", {
                var file = Self.savedFile()
                XCTAssertTrue(file.apply(Self.read([:], deletions: ["playlist"])))
                XCTAssertEqual(file.readOnlyReason, .rootDeleted)
                XCTAssertEqual(file.items.count, 2)
            }),
            ("database page saves deletions with the token and ignores other zones", {
                var index = CloudPlaylistIndex()
                index.applyDatabasePage(
                    changed: [Self.zone, "EnsembleSettings"],
                    deleted: [(Self.otherZone, .purged), ("EnsembleListening", .deleted)],
                    token: Data("d1".utf8)
                )
                XCTAssertEqual(index.databaseToken, Data("d1".utf8))
                XCTAssertEqual(index.work, [Self.zone: .fetch, Self.otherZone: .deleted(.purged)])
                XCTAssertEqual(index.knownZones, [Self.zone])
                // A failed edit queues a refetch but never replaces the saved deletion.
                index.queueFetch(Self.otherZone)
                XCTAssertEqual(index.work[Self.otherZone], .deleted(.purged))
                XCTAssertTrue(index.isDeleted(Self.otherZone), "create recovery sees a saved deletion")
                var file: File? = Self.savedFile()
                XCTAssertTrue(index.applyDeletion(.purged, of: Self.otherZone, file: &file), "removes the file")
                XCTAssertNil(file)
                XCTAssertEqual(index.deletedZones, [Self.otherZone])
                XCTAssertTrue(index.isDeleted(Self.otherZone))
                // An expired database token requeues known zones; nothing is deleted.
                index.work = [:]
                index.databaseTokenExpired()
                XCTAssertNil(index.databaseToken)
                XCTAssertEqual(index.work, [Self.zone: .fetch])
            }),
            ("one stuck zone keeps its entry without holding up others", {
                var index = CloudPlaylistIndex()
                index.applyDatabasePage(changed: [Self.zone, Self.otherZone], deleted: [], token: Data("d1".utf8))
                var stuck = Self.savedFile()
                var good = Self.savedFile()
                if stuck.apply(Self.read(["a": .failed])), !stuck.hasFailedRecords { index.work[Self.zone] = nil }
                if good.apply(Self.read(["a": Self.songRecord])), !good.hasFailedRecords { index.work[Self.otherZone] = nil }
                XCTAssertEqual(index.work, [Self.zone: .fetch])
                index.applyDatabasePage(changed: [], deleted: [], token: Data("d2".utf8))
                XCTAssertEqual(index.work, [Self.zone: .fetch], "later pages keep the stuck entry")
                XCTAssertEqual(index.databaseToken, Data("d2".utf8))
            }),
            ("reset flag and missing zones keep a read-only copy", {
                for (reset, reason) in [(true, File.ReadOnlyReason.encryptedDataReset), (false, .noLongerInICloud)] {
                    var index = CloudPlaylistIndex()
                    index.work[Self.zone] = .fetch
                    var file: File? = Self.savedFile()
                    index.zoneUnavailable(Self.zone, encryptedDataReset: reset, file: &file)
                    XCTAssertEqual(file?.readOnlyReason, reason)
                    XCTAssertEqual(file?.items.count, 2)
                    XCTAssertTrue(index.work.isEmpty)
                    // An unreadable file loads as nil and stays nil: nothing to save, nothing removed.
                    var unreadable: File?
                    index.zoneUnavailable(Self.zone, encryptedDataReset: reset, file: &unreadable)
                    XCTAssertNil(unreadable)
                }
                var index = CloudPlaylistIndex()
                var file: File? = Self.savedFile()
                XCTAssertFalse(index.applyDeletion(.encryptedDataReset, of: Self.zone, file: &file), "keeps the file")
                XCTAssertEqual(file?.readOnlyReason, .encryptedDataReset)
                XCTAssertTrue(index.deletedZones.isEmpty)
            }),
            ("unclear creates resolve only from evidence", {
                let other = CloudPlaylistRoot(title: "Mix", createdAt: Date(timeIntervalSince1970: 5))
                typealias Create = CloudPlaylistPendingCreate
                // (step, deleted, feed complete, root lookup, outcome)
                let rows: [(Create.Step, Bool, Bool, Create.RootLookup, Create.Outcome)] = [
                    (.rootSent, false, false, .found(Self.root), .succeeded),
                    (.rootSent, true, true, .unknown, .deleted),
                    (.zoneSent, false, true, .absent, .canFinish),
                    (.zoneSent, false, false, .absent, .uncertain),
                    (.zoneSent, false, true, .unknown, .uncertain),
                    (.rootSent, false, true, .absent, .uncertain),
                    (.rootSent, false, true, .found(other), .uncertain),
                ]
                for (step, deleted, feedComplete, lookup, expected) in rows {
                    let create = Create(root: Self.root, startToken: nil, step: step)
                    XCTAssertEqual(create.resolve(wasDeleted: deleted, feedComplete: feedComplete, root: lookup), expected)
                }
            }),
            ("account changes hide playlists and old generations are dropped", {
                let gate = CloudPlaylistAccountGate(hidden: false)
                let ticket = gate.ticket(folder: "_userA")
                XCTAssertTrue(gate.isCurrent(ticket))
                let checkStarted = gate.generation
                gate.hide()
                XCTAssertFalse(gate.isCurrent(ticket))
                XCTAssertNil(gate.ticket(folder: "_userA").folder, "hidden in the same step as the generation")
                gate.hide()
                XCTAssertFalse(gate.reveal(ifStill: checkStarted + 1), "an older check can't settle over a newer change")
                XCTAssertNil(gate.ticket(folder: "_userA").folder)
                XCTAssertTrue(gate.reveal(ifStill: gate.generation))
                XCTAssertEqual(gate.ticket(folder: "_userA").folder, "_userA")
                XCTAssertNil(CloudPlaylistAccountGate(hidden: true).ticket(folder: "_userA").folder, "a saved pending check hides at launch")

                var account = CloudPlaylistAccount(userRecordName: "_userA")
                account.accountChanged()
                XCTAssertNil(account.visibleFolder)
                account.settle(.undetermined)
                XCTAssertNil(account.visibleFolder, "offline keeps them hidden")
                account.settle(.available(userRecordName: "_userB"))
                XCTAssertEqual(account.visibleFolder, "_userB")
                account.accountChanged()
                account.settle(.noAccount)
                XCTAssertEqual(account.visibleFolder, "_userB")
                XCTAssertNil(account.editableFolder, "signed out is read-only")
            }),
            ("only playlist zones and this playlist's UUID items can be targeted", {
                let id = UUID()
                for (zone, valid) in [
                    (CloudPlaylistRecord.zoneName(for: id), true), ("EnsembleSettings", false),
                    ("CloudPlaylist-not-a-uuid", false), ("CloudPlaylist-" + id.uuidString.lowercased(), false),
                ] {
                    XCTAssertEqual((try? CloudPlaylistStore.requirePlaylistZone(zone)) != nil, valid, zone)
                }
                let item = UUID().uuidString
                var file = Self.savedFile()
                file.items[item] = .init(value: nil, systemFields: nil, problem: .failed)
                XCTAssertEqual(
                    file.removableItems([item, "playlist", "cloudkit.zoneshare", UUID().uuidString, "a"]), [item],
                    "a placeholder can be removed; the root, a share, unknown and non-UUID names can't"
                )
            }),
            ("an unclear add is settled only by the zone's feed", {
                // (found, deleted, feed complete, from a saved cursor, result)
                let rows: [(Bool, Bool, Bool, Bool, CloudPlaylistSendCheck)] = [
                    (true, false, false, false, .saved),
                    (false, true, true, true, .deletedElsewhere),
                    (false, false, true, true, .notSaved),
                    (false, false, true, false, .unknown),
                    (false, false, false, true, .unknown),
                ]
                for (found, deleted, complete, fromCursor, expected) in rows {
                    XCTAssertEqual(
                        CloudPlaylistSendCheck.classify(found: found, deleted: deleted, feedComplete: complete, fromCursor: fromCursor),
                        expected
                    )
                }
            }),
        ]
        for testCase in cases {
            XCTContext.runActivity(named: testCase.label) { _ in testCase.check() }
        }
    }
}
