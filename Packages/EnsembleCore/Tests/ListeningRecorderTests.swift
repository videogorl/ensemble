import EnsemblePersistence
import XCTest
@testable import EnsembleCore

final class ListeningRecorderTests: XCTestCase {
    private struct Scenario {
        let name: String
        let duration: TimeInterval
        /// Positions of consecutive one-second ticks, split into runs; a gap between runs is a seek.
        let runs: [ClosedRange<Int>]
        let expected: (completed: Bool, skipped: Bool, seconds: TimeInterval)?
    }

    func testRecorderRules() async throws {
        let scenarios = [
            Scenario(name: "plays to the end", duration: 100, runs: [0...97], expected: (true, false, 97)),
            Scenario(name: "reaches ninety percent", duration: 100, runs: [0...90], expected: (true, false, 90)),
            Scenario(name: "moves on before ninety percent", duration: 100, runs: [0...30], expected: (false, true, 30)),
            Scenario(name: "moves on after two seconds", duration: 100, runs: [0...2], expected: (false, true, 2)),
            Scenario(name: "under two seconds writes nothing", duration: 100, runs: [0...1], expected: nil),
            Scenario(name: "a seek is not listening", duration: 100, runs: [0...10, 80...85], expected: (false, true, 15)),
        ]

        for scenario in scenarios {
            let store = StubListeningStore()
            let recorder = makeRecorder(store: store, context: .init(kind: "playlist", id: "p1"))
            let track = makeTrack(id: "t1")

            for run in scenario.runs {
                for second in run { recorder.observe(track: track, time: Double(second), duration: scenario.duration) }
            }
            recorder.finish()

            guard let expected = scenario.expected else {
                try await Task.sleep(nanoseconds: 50_000_000)
                XCTAssertEqual(store.records.count, 0, scenario.name)
                continue
            }
            let record = try await store.waitForRecord(scenario.name)
            XCTAssertEqual(record.completed, expected.completed, scenario.name)
            XCTAssertEqual(record.skipped, expected.skipped, scenario.name)
            XCTAssertEqual(record.secondsListened, expected.seconds, accuracy: 0.001, scenario.name)
            XCTAssertEqual(record.trackKey, "t1")
            XCTAssertEqual(record.sourceCompositeKey, "plex:a:s:l")
            XCTAssertEqual(record.contextKind, "playlist")
            XCTAssertEqual(record.contextID, "p1")
            XCTAssertEqual(record.deviceName, "Test Device")
            XCTAssertEqual(record.devicePlatform, "iOS")
            XCTAssertEqual(record.origin, .ensemble)
        }
    }

    func testReplacingTheTrackEndsItsListen() async throws {
        let store = StubListeningStore()
        let recorder = makeRecorder(store: store)
        for second in 0...20 { recorder.observe(track: makeTrack(id: "a"), time: Double(second), duration: 200) }
        recorder.observe(track: makeTrack(id: "b"), time: 0, duration: 200)

        let record = try await store.waitForRecord("replaced")
        XCTAssertEqual(record.trackKey, "a")
        XCTAssertTrue(record.skipped)
    }

    func testTurnedOffRecordsNothing() async throws {
        let defaults = makeDefaults()
        defaults.set(false, forKey: SettingsManager.listeningHistoryEnabledKey)
        let store = StubListeningStore()
        let recorder = makeRecorder(store: store, defaults: defaults)
        for second in 0...30 { recorder.observe(track: makeTrack(id: "a"), time: Double(second), duration: 100) }
        recorder.finish()

        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.records.count, 0)
    }

    func testListeningHistoryDefaultsOn() {
        XCTAssertTrue(SettingsManager.isListeningHistoryEnabled(in: makeDefaults()))
    }

    // MARK: - Helpers

    private func makeRecorder(
        store: StubListeningStore,
        defaults: UserDefaults? = nil,
        context: ListeningRecorder.Context? = nil
    ) -> ListeningRecorder {
        let recorder = ListeningRecorder(
            repository: store,
            device: .init(name: "Test Device", platform: "iOS"),
            defaults: defaults ?? makeDefaults()
        )
        recorder.context = context
        return recorder
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "ListeningRecorderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeTrack(id: String) -> Track {
        Track(id: id, key: "/library/metadata/\(id)", title: "Song \(id)", sourceCompositeKey: "plex:a:s:l")
    }
}

private final class StubListeningStore: ListeningHistoryRepositoryProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ListenRecord] = []

    var records: [ListenRecord] { lock.withLock { stored } }

    func waitForRecord(_ message: String) async throws -> ListenRecord {
        for _ in 0..<200 {
            if let first = records.first { return first }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw XCTSkip("No record written: \(message)")
    }

    func record(_ listen: ListenRecord) async throws { lock.withLock { stored.append(listen) } }
    func importListens(_ listens: [ListenRecord]) async throws -> Int { 0 }
    func count() async throws -> Int { records.count }
    func fetchListens(limit: Int) async throws -> [ListenRecord] { records }
    func deleteAll() async throws {}
}
