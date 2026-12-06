import XCTest

/// Runtime proof of the listening log on a signed-out simulator. Opt-in: needs a Plex token in
/// `TEST_RUNNER_ENSEMBLE_AUTOMATION_PLEX_TOKEN`, which the app's DEBUG sign-in hook turns into a source
/// (see `scripts/run_listening_log_check.sh`). State is read from the DEBUG `automation.listening.probe`
/// element and driven with `ensemble://debug/` links, never from pixels, except the Profile switch and Clear.
/// Scrobbling is switched off for the launch, so the test plays leave no Plex history behind.
final class ListeningLogUITests: XCTestCase {
    private static let tokenKey = "ENSEMBLE_AUTOMATION_PLEX_TOKEN"

    /// Library tracks to play (Plex rating keys), at least four and long enough to seek inside.
    /// `TEST_RUNNER_ENSEMBLE_LISTEN_TRACKS=a,b,c,d` overrides them.
    private var tracks: [String] {
        ProcessInfo.processInfo.environment["ENSEMBLE_LISTEN_TRACKS"]?.split(separator: ",").map(String.init)
            ?? ["8728", "8729", "8730", "8731", "8732", "8733"]
    }

    private struct Probe {
        let fields: [String: String]
        init(fields: [String: String]) { self.fields = fields }
        init?(_ value: String?) {
            guard let value, value.contains("rows=") else { return nil }
            fields = Dictionary(value.split(separator: "|").compactMap { part in
                let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                return pair.count == 2 ? (String(pair[0]), String(pair[1])) : nil
            }, uniquingKeysWith: { $1 })
        }
        subscript(key: String) -> String { fields[key] ?? "" }
        func number(_ key: String) -> Double { Double(fields[key] ?? "") ?? 0 }
        var rows: Int { Int(number("rows")) }
        var ensemble: Int { Int(number("ensemble")) }
        var plexHistory: Int { Int(number("plexHistory")) }
        var text: String { fields.keys.sorted().map { "\($0)=\(fields[$0] ?? "")" }.joined(separator: " ") }
    }

    private let app = XCUIApplication()
    private var timeline: [String] = []
    private let started = Date()

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment[Self.tokenKey] != nil,
            "Set TEST_RUNNER_\(Self.tokenKey) to a Plex token (see scripts/run_listening_log_check.sh)"
        )
    }

    override func tearDownWithError() throws {
        guard app.state != .notRunning else { return }
        let attachment = XCTAttachment(string: timeline.joined(separator: "\n"))
        attachment.name = "timeline"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.terminate()
    }

    func testListeningLogRecordsPlaysAndImportsHistory() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone layout only")
        let token = try XCTUnwrap(ProcessInfo.processInfo.environment[Self.tokenKey])
        app.launchArguments = [
            "-EnsembleAutomationMode", "YES", "-EnsembleAutomationStartSurface", "home",
            "-EnsembleAutomationDisableAnimations", "YES",
            "-isShuffleEnabled", "NO", "-isSmartMixEnabled", "NO", "-isAutoplayEnabled", "NO",
            // Plays here must not reach the real library's play history.
            "-scrobblingEnabled", "NO", "-focusScrobblingOverride", "0",
        ]
        app.launchEnvironment = ["ENSEMBLE_AUTOMATION_MODE": "1", Self.tokenKey: token]
        app.launch()

        // Sign in through the DEBUG hook and let the first library sync finish.
        let signedIn = try XCTUnwrap(wait(120, "signed in") { $0["signin"] == "signedIn" || $0["signin"].hasPrefix("failed") })
        XCTAssertEqual(signedIn["signin"], "signedIn", "Sign-in hook: \(signedIn["signin"])")
        var sawSyncing = false
        let synced = wait(900, "first sync finished") { p in
            sawSyncing = sawSyncing || p["syncing"] == "1"
            return sawSyncing && p["syncing"] == "0"
        }
        XCTAssertNotNil(synced, "The first sync never finished: \(currentText)")

        // 7. History import with the switch on, and a second sync adding nothing.
        let imported = wait(180, "plexHistory rows imported") { $0.plexHistory > 0 }
        var importedCount = try XCTUnwrap(imported, "No plexHistory rows after the first sync (is there history for this account on a server it owns?): \(currentText)").plexHistory
        // The import pages in the background; wait until the count holds still for 15 s.
        var stableSince = Date()
        let importDeadline = Date().addingTimeInterval(600)
        while Date().timeIntervalSince(stableSince) < 15, Date() < importDeadline {
            Thread.sleep(forTimeInterval: 1)
            let now = try XCTUnwrap(read()).plexHistory
            if now != importedCount { importedCount = now; stableSince = Date() }
        }
        log("ITEM 7a plexHistory=\(importedCount)")
        openLink("sync?mode=full")
        var sawResync = false
        XCTAssertNotNil(wait(900, "second sync finished") { p in
            sawResync = sawResync || p["syncing"] == "1"
            return sawResync && p["syncing"] == "0"
        })
        Thread.sleep(forTimeInterval: 20)
        let afterSecond = try XCTUnwrap(read())
        XCTAssertEqual(afterSecond.plexHistory, importedCount, "A second sync changed the imported rows: \(afterSecond.text)")
        log("ITEM 7b plexHistory after second sync=\(afterSecond.plexHistory)")

        // 1. A track played past 90 % is one completed row. Seek near the end, then let it run out.
        let base = try XCTUnwrap(read()).ensemble
        let playStarted = Date()
        play([tracks[0], tracks[1]])
        let first = try XCTUnwrap(wait(120, "first track playing") { $0["id"] != "" && $0["state"] == "playing" && $0.number("pos") >= 3 })
        let duration = first.number("dur")
        XCTAssertGreaterThan(duration, 30, "Pick longer tracks: \(first.text)")
        let firstID = first["id"]
        transport("seek", to: duration - 10)
        // The row is first written at 90 % and updated as the rest is heard; read it once the next track has begun.
        XCTAssertNotNil(wait(90, "next track after the natural end") { $0["id"] != firstID && $0["state"] == "playing" })
        Thread.sleep(forTimeInterval: 2)
        let completed = try XCTUnwrap(read())
        let heard = Date().timeIntervalSince(playStarted)
        XCTAssertEqual(completed.ensemble, base + 1, "Expected exactly one row for the finished track: \(completed.text)")
        log("ITEM 1 \(completed.text) wall since play=\(heard)")
        XCTAssertEqual(completed["latest.completed"], "1")
        XCTAssertEqual(completed["latest.skipped"], "0")
        XCTAssertEqual(completed["latest.origin"], "ensemble")
        XCTAssertFalse(completed["latest.device"].isEmpty, "Device name missing")
        XCTAssertFalse(completed["latest.platform"].isEmpty, "Device platform missing")
        // Heard time is the stretch before the seek (a few seconds) plus the last ten, never the jump itself.
        let secs = completed.number("latest.secs")
        XCTAssertGreaterThanOrEqual(secs, 8, "Heard time too small: \(completed.text)")
        XCTAssertLessThanOrEqual(secs, heard, "Heard time exceeds the wall clock: \(completed.text)")
        XCTAssertLessThan(secs, duration - 30, "Heard time includes the seek jump: \(completed.text)")
        XCTAssertEqual(completed["latest.ctxKind"], "", "A plain debug play has no context")

        // 2 and 3. Skip after about five seconds: one skipped row. Then move on at once: no row.
        play([tracks[2], tracks[3], tracks[4], tracks[5]])
        let second = try XCTUnwrap(wait(120, "second track playing") { $0["id"].hasSuffix(tracks[2]) && $0["state"] == "playing" && $0.number("pos") >= 5 })
        let beforeSkip = try XCTUnwrap(read()).ensemble  // the replaced listen of the previous queue is already stored
        transport("next")
        let skipped = try XCTUnwrap(wait(30, "skipped row") { $0.ensemble == beforeSkip + 1 })
        log("ITEM 2 \(skipped.text) position at skip=\(second["pos"])")
        XCTAssertEqual(skipped["latest.skipped"], "1")
        XCTAssertEqual(skipped["latest.completed"], "0")
        XCTAssertGreaterThanOrEqual(skipped.number("latest.secs"), 3.5, skipped.text)
        XCTAssertLessThanOrEqual(skipped.number("latest.secs"), 9, skipped.text)
        let afterSkipCount = skipped.ensemble

        // The next track has just begun loading; moving on again within about two seconds writes nothing.
        transport("next")
        Thread.sleep(forTimeInterval: 6)
        let quick = try XCTUnwrap(read())
        log("ITEM 3 \(quick.text)")
        XCTAssertEqual(quick.ensemble, afterSkipCount, "A listen under two seconds wrote a row (latest secs=\(quick["latest.secs"])): \(quick.text)")

        // 4. Playing from an album and from a playlist records that context.
        for (kind, id) in [("album", "zz-test-album"), ("playlist", "zz-test-playlist")] {
            play([tracks[0], tracks[1]], context: (kind, id))
            _ = try XCTUnwrap(wait(120, "\(kind) track playing") { $0["id"].hasSuffix(tracks[0]) && $0["state"] == "playing" && $0.number("pos") >= 5 })
            // Count only now: replacing the track that was playing writes that track's own row first.
            let count = try XCTUnwrap(read()).ensemble
            transport("next")
            let row = try XCTUnwrap(wait(30, "\(kind) row") { $0.ensemble == count + 1 })
            log("ITEM 4 \(kind) \(row.text)")
            XCTAssertEqual(row["latest.ctxKind"], kind)
            XCTAssertEqual(row["latest.ctxID"], id)
        }
        transport("pause")

        // 5. Switch off: playing writes no row. Switch it back on afterwards.
        openLink("open?surface=profile-storage")
        setListeningHistory(on: false)
        let offCount = try XCTUnwrap(read()).ensemble
        play([tracks[0], tracks[1]])
        _ = try XCTUnwrap(wait(120, "playing with the switch off") { $0["id"].hasSuffix(tracks[0]) && $0["state"] == "playing" && $0.number("pos") >= 5 })
        transport("next")
        Thread.sleep(forTimeInterval: 8)
        transport("pause")
        let off = try XCTUnwrap(read())
        log("ITEM 5 \(off.text)")
        XCTAssertEqual(off["enabled"], "0")
        XCTAssertEqual(off.ensemble, offCount, "Playing with the switch off wrote a row: \(off.text)")
        setListeningHistory(on: true)
        XCTAssertEqual(try XCTUnwrap(read())["enabled"], "1")

        // 6. Clear Listening History leaves no rows.
        XCTAssertGreaterThan(try XCTUnwrap(read()).rows, 0)
        tapProfile(identifier: "profile.listeningHistory.clear")
        let confirm = app.alerts.buttons["Clear Listening History"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Clear confirmation did not appear")
        confirm.tap()
        let cleared = wait(60, "rows cleared") { $0.rows == 0 }
        log("ITEM 6 \(cleared?.text ?? currentText)")
        XCTAssertNotNil(cleared, "Rows remain after Clear: \(currentText)")
    }

    // MARK: - Driving the app

    private var probeElement: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "automation.listening.probe").firstMatch
    }

    private var playbackElement: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "automation.playback.probe").firstMatch
    }

    /// The listening probe plus the playback probe's `state`, `id`, `pos` and `dur` fields, in one value.
    private func read() -> Probe? {
        guard var probe = Probe(probeElement.value as? String) else { return nil }
        if let playback = playbackElement.value as? String {
            for part in playback.split(separator: "|") {
                let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if pair.count == 2, ["state", "id", "pos", "dur"].contains(String(pair[0])) {
                    probe = Probe(fields: probe.fields.merging([String(pair[0]): String(pair[1])]) { $1 })
                }
            }
        }
        return probe
    }

    private var currentText: String { read()?.text ?? "no probe" }

    @discardableResult
    private func wait(_ timeout: TimeInterval, _ what: String, until condition: (Probe) -> Bool) -> Probe? {
        log("wait \(what) (\(Int(timeout)) s)")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let probe = read(), condition(probe) {
                log("ok \(what)")
                return probe
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        log("TIMEOUT \(what): \(currentText)")
        return nil
    }

    private func openLink(_ route: String) {
        XCUIDevice.shared.system.open(URL(string: "ensemble://debug/\(route)")!)
        log("link \(route)")
    }

    private func play(_ keys: [String], context: (kind: String, id: String)? = nil) {
        let suffix = context.map { "&context=\($0.kind)&contextId=\($0.id)" } ?? ""
        openLink("play?tracks=\(keys.joined(separator: ","))&index=0\(suffix)")
    }

    private func transport(_ action: String, to seconds: Double? = nil) {
        openLink("transport?action=\(action)" + (seconds.map { "&to=\($0)" } ?? ""))
    }

    private func tapProfile(identifier: String) {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        if !element.waitForExistence(timeout: 10) || !element.isHittable {
            // The setting sits below the fold.
            for _ in 0..<6 where !(element.exists && element.isHittable) { app.swipeUp() }
        }
        XCTAssertTrue(element.exists, "\(identifier) not found")
        element.tap()
    }

    /// Flips the Profile switch when it is not already in the wanted position, and checks the probe agrees.
    private func setListeningHistory(on wanted: Bool) {
        let toggle = app.switches["profile.listeningHistory.toggle"]
        if !toggle.waitForExistence(timeout: 10) {
            for _ in 0..<6 where !toggle.exists { app.swipeUp() }
        }
        XCTAssertTrue(toggle.exists, "Listening History switch not found")
        // A tap on the centre of a SwiftUI Toggle row can land on its label; tap the switch end.
        if (toggle.value as? String == "1") != wanted {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        XCTAssertEqual(toggle.value as? String, wanted ? "1" : "0", "The switch did not move")
        XCTAssertNotNil(
            wait(10, "switch \(wanted ? "on" : "off")") { $0["enabled"] == (wanted ? "1" : "0") },
            "The setting did not follow the switch: switch=\(String(describing: toggle.value)) \(currentText)"
        )
    }

    private func log(_ message: String) {
        timeline.append(String(format: "[%7.1f] %@", Date().timeIntervalSince(started), message))
    }
}
