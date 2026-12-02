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
        XCTAssertEqual(state.pendingDeletes, ["d.1", "d.2"], "a day whose first save is queued is deleted too")
        XCTAssertTrue(state.pendingSaves.isEmpty)

        // A mark for a day never cancels the delete on its own; the store drops it only when a
        // save with post-Clear rows is built.
        state.markDirty("d.1")
        XCTAssertEqual(state.pendingDeletes, ["d.1", "d.2"])
        XCTAssertNotNil(state.pendingSaves["d.1"])

        state.deleteAllOwn()
        state.confirmDeleted("d.1")
        state.confirmDeleted("d.2")
        XCTAssertTrue(state.pendingDeletes.isEmpty)
        XCTAssertNil(state.systemFields["d.1"])
    }

    func testAccountOrZoneLossForgetsServerStateButKeepsUnsentDays() {
        var state = ListeningCloudState()
        state.markDirty("d.1")
        state.confirmSaved("d.1", systemFields: fields, sentVersion: state.pendingSaves["d.1"])
        state.markDirty("d.2")
        state.unapplied = ["other.1"]

        state.pendingDeletes = ["d.0"]
        state.changeToken = Data("token".utf8)

        state.forgetServerState(keepingDeletes: true)
        XCTAssertTrue(state.systemFields.isEmpty)
        XCTAssertTrue(state.unapplied.isEmpty)
        XCTAssertNil(state.changeToken)
        XCTAssertNotNil(state.pendingSaves["d.2"])
        XCTAssertEqual(state.pendingDeletes, ["d.0"], "queued deletes survive a sign-out")

        state.forgetServerState(keepingDeletes: false)
        XCTAssertTrue(state.pendingDeletes.isEmpty, "a deleted zone has nothing left to delete")
    }

    func testAStateFileFromTheBuildWithItsOwnEngineStillLoads() throws {
        // That build stored its own engine's state here; the shared engine ignores it, and the
        // unsent days and record bookkeeping survive.
        let old = #"{"engineState":"AAAA","systemFields":{"d.1":"AAAA"},"pendingSaves":{"d.2":3},"pendingDeletes":[],"unapplied":["x.1"]}"#
        let state = try JSONDecoder().decode(ListeningCloudState.self, from: Data(old.utf8))
        XCTAssertEqual(state.pendingSaves, ["d.2": 3])
        XCTAssertEqual(state.systemFields.keys.sorted(), ["d.1"])
        XCTAssertEqual(state.unapplied, ["x.1"])
        XCTAssertFalse(state.zoneSaved, "the zone is requested once on the shared engine")
    }

    func testASaveInFlightAcrossAClearIsNotTakenForAPostClearEdit() {
        var state = ListeningCloudState()
        state.markDirty("d.1")
        let sent = state.pendingSaves["d.1"] // the pre-Clear payload is being built for this edit

        state.deleteAllOwn()
        state.markDirty("d.1") // the user plays again the same day
        XCTAssertNotEqual(state.pendingSaves["d.1"], sent, "edit numbers never restart")

        XCTAssertTrue(state.confirmSaved("d.1", systemFields: fields, sentVersion: sent), "the post-Clear edit is still unsent")
        XCTAssertNotNil(state.pendingSaves["d.1"])
    }
}
