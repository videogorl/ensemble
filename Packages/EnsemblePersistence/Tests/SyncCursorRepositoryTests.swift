import XCTest
@testable import EnsemblePersistence

final class SyncCursorRepositoryTests: XCTestCase {
    func testRecordFullSyncCreatesDurableCursor() async throws {
        let repository = SyncCursorRepository(coreDataStack: .inMemory())
        let date = Date(timeIntervalSince1970: 1_000)

        try await repository.recordFullSync(
            scopeKey: "plex:account:server",
            scopeType: .serverPlaylists,
            at: date
        )

        let cursor = try await repository.fetchCursor(
            scopeKey: "plex:account:server",
            scopeType: .serverPlaylists
        )
        XCTAssertEqual(cursor?.lastFullSyncAt, date)
        XCTAssertEqual(cursor?.lastInventorySyncAt, date)
        XCTAssertEqual(cursor?.lastSuccessfulSyncAt, date)
    }

    func testRecordInventorySyncUpdatesDurableCursor() async throws {
        let repository = SyncCursorRepository(coreDataStack: .inMemory())
        let scopeKey = "plex:account:server"
        let date = Date(timeIntervalSince1970: 2_000)

        try await repository.recordInventorySync(
            scopeKey: scopeKey,
            scopeType: .serverPlaylists,
            at: date
        )

        let cursor = try await repository.fetchCursor(
            scopeKey: scopeKey,
            scopeType: .serverPlaylists
        )
        XCTAssertEqual(cursor?.lastInventorySyncAt, date)
        XCTAssertEqual(cursor?.lastSuccessfulSyncAt, date)
    }

    func testDeleteCursorRemovesOnlyMatchingScope() async throws {
        let repository = SyncCursorRepository(coreDataStack: .inMemory())
        try await repository.recordIncrementalSync(
            scopeKey: "plex:account:server-a",
            scopeType: .serverPlaylists,
            at: Date(timeIntervalSince1970: 1)
        )
        try await repository.recordIncrementalSync(
            scopeKey: "plex:account:server-b",
            scopeType: .serverPlaylists,
            at: Date(timeIntervalSince1970: 2)
        )

        try await repository.deleteCursor(
            scopeKey: "plex:account:server-a",
            scopeType: .serverPlaylists
        )

        let removed = try await repository.fetchCursor(
            scopeKey: "plex:account:server-a",
            scopeType: .serverPlaylists
        )
        let retained = try await repository.fetchCursor(
            scopeKey: "plex:account:server-b",
            scopeType: .serverPlaylists
        )
        XCTAssertNil(removed)
        XCTAssertEqual(retained?.lastIncrementalSyncAt, Date(timeIntervalSince1970: 2))
    }

    func testInvalidateInventoryPreservesFullSyncCadence() async throws {
        let repository = SyncCursorRepository(coreDataStack: .inMemory())
        let scopeKey = "plex:account:server:library"
        let fullSyncDate = Date(timeIntervalSince1970: 1_000)
        try await repository.recordFullSync(
            scopeKey: scopeKey,
            scopeType: .library,
            at: fullSyncDate
        )

        try await repository.invalidateInventorySync(
            scopeKey: scopeKey,
            scopeType: .library
        )

        let cursor = try await repository.fetchCursor(
            scopeKey: scopeKey,
            scopeType: .library
        )
        XCTAssertNil(cursor?.lastInventorySyncAt)
        XCTAssertEqual(cursor?.lastFullSyncAt, fullSyncDate)
        XCTAssertEqual(cursor?.lastSuccessfulSyncAt, fullSyncDate)
    }

    func testOlderCompletionDoesNotRegressCursor() async throws {
        let repository = SyncCursorRepository(coreDataStack: .inMemory())
        let scopeKey = "plex:account:server"
        let newerDate = Date(timeIntervalSince1970: 2_000)

        try await repository.recordIncrementalSync(
            scopeKey: scopeKey,
            scopeType: .serverPlaylists,
            at: newerDate
        )
        try await repository.recordFullSync(
            scopeKey: scopeKey,
            scopeType: .serverPlaylists,
            at: Date(timeIntervalSince1970: 1_000)
        )

        let cursor = try await repository.fetchCursor(
            scopeKey: scopeKey,
            scopeType: .serverPlaylists
        )
        XCTAssertEqual(cursor?.lastIncrementalSyncAt, newerDate)
        XCTAssertEqual(cursor?.lastInventorySyncAt, Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(cursor?.lastSuccessfulSyncAt, newerDate)
        XCTAssertEqual(cursor?.updatedAt, newerDate)
    }

    func testScopeValueIsKeptBesideTheCursorDates() async throws {
        let repository = SyncCursorRepository(coreDataStack: .inMemory())
        let date = Date(timeIntervalSince1970: 3_000)

        try await repository.recordScopeValue(scopeKey: "src", scopeType: .listeningHistory, value: "7")
        try await repository.recordIncrementalSync(scopeKey: "src", scopeType: .listeningHistory, at: date)

        let cursor = try await repository.fetchCursor(scopeKey: "src", scopeType: .listeningHistory)
        XCTAssertEqual(cursor?.scopeValue, "7")
        XCTAssertEqual(cursor?.lastIncrementalSyncAt, date)
    }
}
