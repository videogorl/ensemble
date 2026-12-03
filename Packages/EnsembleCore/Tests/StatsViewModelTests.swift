import EnsembleDomain
import EnsemblePersistence
import XCTest
@testable import EnsembleCore

@MainActor
final class StatsViewModelTests: XCTestCase {
    private let plex = "plex:acct:srv:3"
    private let apple = "appleMusic:device:system:library"

    private func makeModel(connected: @escaping @MainActor () -> Set<String>) async throws -> StatsViewModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let repository = ListeningHistoryRepository(
            coreDataStack: .onDisk(at: directory.appendingPathComponent("Stats.sqlite"))
        )
        for (index, source) in [plex, apple].enumerated() {
            try await repository.record(ListenRecord(
                id: "l\(index)", sourceCompositeKey: source, trackKey: "t\(index)", title: "Song \(index)",
                artistName: "Artist", albumName: "Album", duration: 200, startedAt: Date(),
                secondsListened: 120, completed: true, skipped: false, origin: .ensemble
            ))
        }
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        return StatsViewModel(
            service: StatsService(reader: repository),
            libraryRepository: EmptyLibraryRepository(),
            hiddenMediaStore: HiddenMediaStore(defaults: suite),
            connectedSources: connected
        )
    }

    func testASelectedSourceThatDisconnectsResetsToAllSources() async throws {
        var connected: Set<String> = [plex, apple]
        let model = try await makeModel { connected }
        await model.select(sourceCompositeKey: apple)
        XCTAssertEqual(model.snapshot?.totalSeconds, 120)

        connected = [plex]
        await model.reload()

        XCTAssertNil(model.sourceCompositeKey)
        XCTAssertEqual(model.snapshot?.totalSeconds, 120)
    }

    func testAHiddenSourcesListensLeaveTheSnapshotAndReturnWhenItIsShown() async throws {
        var counted: Set<String> = [plex, apple]
        let model = try await makeModel { counted }
        await model.reload()
        XCTAssertEqual(model.snapshot?.totalSeconds, 240)

        counted = [plex]   // the visibility profile or Focus hides Apple Music
        await model.reloadIfNeeded()
        XCTAssertEqual(model.snapshot?.totalSeconds, 120)

        counted = [plex, apple]
        await model.reloadIfNeeded()
        XCTAssertEqual(model.snapshot?.totalSeconds, 240)
    }

    func testRowsResolvedForAnEarlierSnapshotAreNotCurrent() async throws {
        let model = try await makeModel { [self.plex, self.apple] }
        await model.reload()
        let before = model.revision
        await model.select(sourceCompositeKey: plex)
        XCTAssertGreaterThan(model.revision, before)

        let stale = await model.libraryItems(for: model.overviewCandidates, key: "\(before)")
        XCTAssertNotEqual(stale.key, "\(model.revision)")
    }

    func testReloadIfNeededSkipsWorkWhenNothingChanged() async throws {
        let model = try await makeModel { [self.plex, self.apple] }
        await model.reloadIfNeeded()
        let revision = model.revision
        await model.reloadIfNeeded()
        XCTAssertEqual(model.revision, revision)
    }
}
