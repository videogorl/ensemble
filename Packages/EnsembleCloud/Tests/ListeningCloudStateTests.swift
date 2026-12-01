import XCTest
@testable import EnsembleCloud

final class ListeningCloudStateTests: XCTestCase {
    private let fields = Data("system".utf8)

    func testRecordNamesRoundTripOnlyForTheOwningDevice() {
        let name = ListeningCloudRecord.recordName(deviceID: "dev-1", day: "2026-12-01")
        XCTAssertEqual(ListeningCloudRecord.day(ofRecordNamed: name, deviceID: "dev-1"), "2026-12-01")
        XCTAssertNil(ListeningCloudRecord.day(ofRecordNamed: name, deviceID: "dev-2"))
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

    func testClearDeletesEveryRecordOfThisDeviceAndCancelsUnsentDays() {
        var state = ListeningCloudState()
        state.markDirty("d.1")
        state.confirmSaved("d.1", systemFields: fields, sentVersion: state.pendingSaves["d.1"])
        state.markDirty("d.2") // never reached the server

        state.deleteAllOwn()
        XCTAssertEqual(state.pendingDeletes, ["d.1"])
        XCTAssertTrue(state.pendingSaves.isEmpty)

        // A day played again after the Clear is saved over its record, not deleted.
        state.markDirty("d.1")
        XCTAssertTrue(state.pendingDeletes.isEmpty)

        state.deleteAllOwn()
        state.confirmDeleted("d.1")
        XCTAssertTrue(state.pendingDeletes.isEmpty)
        XCTAssertNil(state.systemFields["d.1"])
    }

    func testAccountOrZoneLossForgetsServerStateButKeepsUnsentDays() {
        var state = ListeningCloudState()
        state.markDirty("d.1")
        state.confirmSaved("d.1", systemFields: fields, sentVersion: state.pendingSaves["d.1"])
        state.markDirty("d.2")
        state.unapplied = ["other.1"]

        state.forgetServerState()
        XCTAssertTrue(state.systemFields.isEmpty)
        XCTAssertTrue(state.unapplied.isEmpty)
        XCTAssertNotNil(state.pendingSaves["d.2"])
    }
}
