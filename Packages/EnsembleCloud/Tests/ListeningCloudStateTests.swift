import CloudKit
import XCTest
@testable import EnsembleCloud

final class ListeningCloudStateTests: XCTestCase {
    private let fields = Data("system".utf8)

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    func testRecordNamesRoundTripOnlyForTheOwningDevice() {
        let name = ListeningCloudRecord.recordName(deviceID: "dev-1", day: "2026-12-01")
        XCTAssertEqual(ListeningCloudRecord.day(ofRecordNamed: name, deviceID: "dev-1"), "2026-12-01")
        XCTAssertNil(ListeningCloudRecord.day(ofRecordNamed: name, deviceID: "dev-2"))
        XCTAssertNil(ListeningCloudRecord.day(ofRecordNamed: ListeningCloudRecord.markerName, deviceID: "dev-1"))
    }

    func testAnEditDuringASaveKeepsTheDayPending() {
        var state = ListeningCloudState()
        state.markDirty("d.1")
        let sent = state.pendingSaves["d.1"]
        state.markDirty("d.1") // the day changed again while the save was in flight

        XCTAssertTrue(state.confirmSaved("d.1", systemFields: fields, sentVersion: sent))
        XCTAssertNotNil(state.pendingSaves["d.1"])
        XCTAssertFalse(state.confirmSaved("d.1", systemFields: fields, sentVersion: state.pendingSaves["d.1"]))
        XCTAssertNil(state.pendingSaves["d.1"])
        XCTAssertEqual(state.systemFields["d.1"], fields)
    }

    func testAnUploadHeldForAMergeIsReleasedOnceWhenTheDaySettles() {
        var state = ListeningCloudState()
        state.markDirty("d.1")
        state.unapplied = ["d.2"]
        state.holdUploadUntilMerged("d.1")
        XCTAssertNil(state.pendingSaves["d.1"])
        XCTAssertEqual(state.unapplied, ["d.1", "d.2"])

        XCTAssertEqual(state.settle(["d.1", "d.2"]), ["d.1"])
        XCTAssertTrue(state.unapplied.isEmpty)
        XCTAssertEqual(state.settle(["d.1"]), [])
    }

    func testTheMarkerOnlyMovesForwardWhateverTheSource() {
        // Each step is a marker seen from the server or made by a Clear; the later date wins.
        var state = ListeningCloudState()
        XCTAssertNil(state.marker)
        let steps: [(seen: TimeInterval, fromServer: Bool, expected: TimeInterval, pending: Bool)] = [
            (100, true, 100, false),   // learned from the server: nothing to send
            (50, true, 100, true),     // an older server copy: ours is later, so it is sent again
            (200, false, 200, true),   // a Clear here
            (150, false, 200, true),   // an older Clear never lowers it
            (200, true, 200, false),   // the server took ours
            (300, true, 300, false),   // a later one from another device
        ]
        for step in steps {
            if step.fromServer {
                state.receiveMarker(date(step.seen), systemFields: fields)
            } else {
                state.clear(at: date(step.seen))
            }
            XCTAssertEqual(state.marker, date(step.expected), "after \(step)")
            XCTAssertEqual(state.markerPending, step.pending, "after \(step)")
        }
    }

    func testAMarkerSavedWhileALaterClearWasQueuedStaysPending() {
        var state = ListeningCloudState()
        state.clear(at: date(100))
        state.clear(at: date(200)) // another Clear while the first save was in flight
        state.confirmMarker(date(100), systemFields: fields)
        XCTAssertTrue(state.markerPending)
        state.confirmMarker(date(200), systemFields: fields)
        XCTAssertFalse(state.markerPending)
    }

    func testLosingTheZoneForgetsServerStateButKeepsUnsentDaysAndTheMarker() {
        var state = ListeningCloudState()
        state.markDirty("d.1")
        state.confirmSaved("d.1", systemFields: fields, sentVersion: state.pendingSaves["d.1"])
        state.markDirty("d.2")
        state.unapplied = ["other.1"]
        state.changeToken = Data("token".utf8)
        state.receiveMarker(date(100), systemFields: fields)

        state.forgetServerState()
        XCTAssertTrue(state.systemFields.isEmpty)
        XCTAssertTrue(state.unapplied.isEmpty)
        XCTAssertNil(state.changeToken)
        XCTAssertNotNil(state.pendingSaves["d.2"])
        XCTAssertEqual(state.marker, date(100))
        XCTAssertTrue(state.markerPending, "a deleted zone holds no marker; ours is sent again")
    }

    func testAnotherAccountTrustsNothingFromTheOldOne() {
        var state = ListeningCloudState()
        state.accountID = "old"
        state.markDirty("d.1")
        state.changeToken = Data("token".utf8)
        state.confirmSaved("d.1", systemFields: fields, sentVersion: nil)
        state.clear(at: date(100))

        state.resetForAccount("new")
        XCTAssertEqual(state.accountID, "new")
        XCTAssertNil(state.marker, "the old account's marker is neither believed nor sent")
        XCTAssertFalse(state.markerPending)
        XCTAssertNil(state.changeToken)
        XCTAssertTrue(state.systemFields.isEmpty)
        XCTAssertNotNil(state.pendingSaves["d.1"], "this device's own days still upload")
    }

    func testAMarkerNeverCrossesIntoAnAccountItWasNotMadeFor() {
        var state = ListeningCloudState()
        state.clear(at: date(100)) // a state with no account
        state.resetForAccount("first")
        XCTAssertNil(state.marker)
        XCTAssertFalse(state.markerPending)
    }

    func testOnlyTheCanonicalMarkerRecordIsRead() {
        let zone = ListeningCloudStore.zoneID
        func record(type: String = ListeningCloudRecord.markerType, name: String = ListeningCloudRecord.markerName,
                    zone: CKRecordZone.ID = zone, schema: Int64? = nil, clearedAt: Any? = Date(timeIntervalSince1970: 100)) -> CKRecord {
            let record = CKRecord(recordType: type, recordID: CKRecord.ID(recordName: name, zoneID: zone))
            record["clearedAt"] = clearedAt as? CKRecordValue
            if let schema { record["schemaVersion"] = schema }
            return record
        }
        XCTAssertEqual(ListeningCloudStore.clearedAt(in: record()), date(100))
        XCTAssertNil(ListeningCloudStore.clearedAt(in: record(type: "Other")))
        XCTAssertNil(ListeningCloudStore.clearedAt(in: record(name: "someone.2026-12-01")))
        XCTAssertNil(ListeningCloudStore.clearedAt(in: record(zone: CKRecordZone.ID(zoneName: "Elsewhere", ownerName: CKCurrentUserDefaultName))))
        XCTAssertNil(ListeningCloudStore.clearedAt(in: record(schema: ListeningCloudRecord.schemaVersion + 1)))
        XCTAssertNil(ListeningCloudStore.clearedAt(in: record(clearedAt: "not a date")))
        XCTAssertNil(ListeningCloudStore.clearedAt(in: record(clearedAt: nil)))
    }

    func testAStateFileFromAnOlderBuildStillLoadsWithoutQueuedDeletes() throws {
        // Older builds stored their own engine state and queued deletes here: both are ignored, and
        // the unsent days and record bookkeeping survive.
        let old = #"{"engineState":"AAAA","systemFields":{"d.1":"AAAA"},"pendingSaves":{"d.2":3},"pendingDeletes":["d.0"],"unapplied":["x.1"]}"#
        let state = try JSONDecoder().decode(ListeningCloudState.self, from: Data(old.utf8))
        XCTAssertEqual(state.pendingSaves, ["d.2": 3])
        XCTAssertEqual(state.systemFields.keys.sorted(), ["d.1"])
        XCTAssertEqual(state.unapplied, ["x.1", "d.1"])
        XCTAssertNil(state.fieldsAllowingReplacement("d.1"))
        var merged = ListeningCloudState()
        merged.confirmSaved("d.1", systemFields: fields, sentVersion: nil)
        let reopened = try JSONDecoder().decode(
            ListeningCloudState.self, from: JSONEncoder().encode(merged))
        XCTAssertEqual(reopened.fieldsAllowingReplacement("d.1"), fields)
        XCTAssertNil(state.accountID, "an unknown account is adopted on the first start")
        XCTAssertNil(state.marker)
        XCTAssertFalse(state.zoneSaved, "the zone is requested once on the shared engine")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(state), as: UTF8.self).contains("pendingDeletes"))
    }
}
