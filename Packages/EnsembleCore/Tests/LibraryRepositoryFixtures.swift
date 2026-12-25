import EnsemblePersistence
import XCTest

@MainActor
func seedSourceAndTrack(repository: LibraryRepository, sourceKey: String) async throws {
    let parts = sourceKey.split(separator: ":").map(String.init)
    XCTAssertEqual(parts.count, 4)
    _ = try await repository.upsertMusicSource(
        compositeKey: sourceKey,
        type: parts[0],
        accountId: parts[1],
        serverId: parts[2],
        libraryId: parts[3],
        displayName: "Library \(parts[3])",
        accountName: "Felicity"
    )

    _ = try await repository.upsertTrack(
        ratingKey: "track-\(parts[3])",
        key: "track-\(parts[3])",
        title: "Track \(parts[3])",
        artistName: nil,
        albumName: nil,
        albumRatingKey: nil,
        trackNumber: nil,
        discNumber: nil,
        duration: 120_000,
        thumbPath: nil,
        streamKey: nil,
        dateAdded: nil,
        dateModified: nil,
        lastPlayed: nil,
        rating: nil,
        playCount: nil,
        sourceCompositeKey: sourceKey
    )
}
