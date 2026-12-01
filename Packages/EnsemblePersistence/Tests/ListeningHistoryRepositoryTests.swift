import XCTest
@testable import EnsemblePersistence

final class ListeningHistoryRepositoryTests: XCTestCase {
    private let source = "plex:acct:server:lib"

    private func listen(
        _ id: String,
        track: String = "t1",
        at seconds: TimeInterval,
        duration: TimeInterval = 200,
        origin: ListenOrigin
    ) -> ListenRecord {
        ListenRecord(
            id: id,
            sourceCompositeKey: source,
            trackKey: track,
            title: "Song \(track)",
            genreNames: ["Rock", "Pop"],
            duration: duration,
            startedAt: Date(timeIntervalSince1970: seconds),
            secondsListened: origin == .ensemble ? 180 : 0,
            completed: true,
            origin: origin
        )
    }

    func testRecordRoundTripsAndIgnoresRepeatedIDs() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        let row = listen("a", at: 1_000, origin: .ensemble)

        try await repository.record(row)
        try await repository.record(row)

        let stored = try await repository.fetchListens(limit: 10)
        XCTAssertEqual(stored, [row])
    }

    func testImportSkipsStoredIDsAndPlaysAnEnsembleRowAlreadyCovers() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        try await repository.record(listen("local", track: "t1", at: 10_000, origin: .ensemble))

        let added = try await repository.importListens([
            listen("plex:1", track: "t1", at: 10_190, origin: .plexHistory), // scrobble of the local play
            listen("plex:2", track: "t1", at: 10_400, origin: .plexHistory), // a later play, outside the track length
            listen("plex:3", track: "t2", at: 10_190, origin: .plexHistory), // another track
        ])
        XCTAssertEqual(added, 2)

        let again = try await repository.importListens([
            listen("plex:2", track: "t1", at: 10_400, origin: .plexHistory),
            listen("plex:3", track: "t2", at: 10_190, origin: .plexHistory),
        ])
        XCTAssertEqual(again, 0)
        let total = try await repository.count()
        XCTAssertEqual(total, 3)
    }

    func testDeleteAllRemovesEveryRow() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        _ = try await repository.importListens((0..<5).map { listen("p\($0)", track: "t\($0)", at: Double($0), origin: .plexHistory) })

        try await repository.deleteAll()

        let total = try await repository.count()
        XCTAssertEqual(total, 0)
    }
}
