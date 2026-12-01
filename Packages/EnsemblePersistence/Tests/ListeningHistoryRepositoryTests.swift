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

    func testImportTakesDurationGenresAndYearFromTheMatchingLibraryTrack() async throws {
        let stack = CoreDataStack.inMemory()
        try await stack.performBackgroundContext { context in
            let album = CDAlbum(context: context)
            album.ratingKey = "al1"
            album.key = "/library/metadata/al1"
            album.title = "Album"
            album.year = 1999
            let track = CDTrack(context: context)
            track.ratingKey = "t1"
            track.key = "/library/metadata/t1"
            track.title = "Song t1"
            track.duration = 215_000
            track.genreNames = "Rock, Pop"
            track.sourceCompositeKey = self.source
            track.album = album
            try context.save()
        }
        let repository = ListeningHistoryRepository(coreDataStack: stack)
        let bare = ListenRecord(
            id: "plex:1", sourceCompositeKey: source, trackKey: "t1", title: "Song t1",
            startedAt: Date(timeIntervalSince1970: 5), completed: true, origin: .plexHistory
        )
        let unmatched = ListenRecord(
            id: "plex:2", sourceCompositeKey: source, trackKey: "unmatched:plex:2", title: "Gone",
            startedAt: Date(timeIntervalSince1970: 6), completed: true, origin: .plexHistory
        )

        _ = try await repository.importListens([bare, unmatched])

        let stored = try await repository.fetchListens(limit: 10)
        XCTAssertEqual(stored.map(\.duration), [215, 0])
        XCTAssertEqual(stored.first?.genreNames, ["Rock", "Pop"])
        XCTAssertEqual(stored.first?.year, 1999)
        XCTAssertEqual(stored.last?.title, "Gone")
    }

    func testDeleteAllRemovesEveryRow() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        _ = try await repository.importListens((0..<5).map { listen("p\($0)", track: "t\($0)", at: Double($0), origin: .plexHistory) })

        try await repository.deleteAll()

        let total = try await repository.count()
        XCTAssertEqual(total, 0)
    }
}
