@testable import EnsembleAPI
@testable import EnsembleCore
@testable import EnsemblePersistence
import XCTest

@MainActor
final class MetadataMutationServiceTests: XCTestCase {
    func testDeleteTrackFailsOfflineWithoutLocalCleanup() async throws {
        let harness = try await makeHarness(isOffline: true)

        await XCTAssertThrowsErrorAsync(
            try await harness.service.deleteTrack(harness.track)
        ) { error in
            XCTAssertEqual(error as? MetadataMutationError, .unavailableOffline("Delete Track"))
        }

        let existing = try await harness.libraryRepository.fetchTrack(
            ratingKey: harness.track.id,
            sourceCompositeKey: harness.track.sourceCompositeKey
        )
        XCTAssertNotNil(existing)
        XCTAssertTrue(harness.removedTrackIDs.ids.isEmpty)
        XCTAssertTrue(harness.client.deletedIDs.isEmpty)
    }

    func testDeleteTrackRemovesLocalArtifactsAfterRemoteSuccess() async throws {
        let harness = try await makeHarness()

        _ = try await harness.downloadManager.createDownload(
            forTrackRatingKey: harness.track.id,
            sourceCompositeKey: harness.sourceKey,
            quality: "original"
        )

        _ = try await harness.targetRepository.upsertTarget(
            key: "track-target",
            kind: .album,
            ratingKey: "album-1",
            sourceCompositeKey: harness.sourceKey,
            displayName: "Album Target"
        )
        try await harness.targetRepository.replaceMemberships(
            targetKey: "track-target",
            trackReferences: [
                OfflineTrackReference(
                    trackRatingKey: harness.track.id,
                    trackSourceCompositeKey: harness.sourceKey
                ),
            ]
        )

        let toast = try await harness.service.deleteTrack(harness.track)

        let deletedTrack = try await harness.libraryRepository.fetchTrack(
            ratingKey: harness.track.id,
            sourceCompositeKey: harness.track.sourceCompositeKey
        )
        let deletedDownload = try await harness.downloadManager.fetchDownload(
            forTrackRatingKey: harness.track.id,
            sourceCompositeKey: harness.sourceKey
        )
        let remainingTargetKeys = try await harness.targetRepository.fetchTargetKeys(
            containing: OfflineTrackReference(
                trackRatingKey: harness.track.id,
                trackSourceCompositeKey: harness.sourceKey
            )
        )
        XCTAssertNil(deletedTrack)
        XCTAssertNil(deletedDownload)
        XCTAssertTrue(remainingTargetKeys.isEmpty)
        XCTAssertEqual(harness.client.deletedIDs, [[harness.track.id]])
        XCTAssertEqual(harness.removedTrackIDs.ids, [harness.track.sourceScopedID])
        XCTAssertEqual(toast.title, "Track deleted")
        XCTAssertEqual(toast.message, "\"Track\" was removed from Plex.")
        XCTAssertEqual(toast.dedupeKey, "track-delete-\(harness.track.sourceScopedID)")
    }

    func testDeletingTheOnlyDownloadedTrackKeepsASharedPlaylistTarget() async throws {
        let harness = try await makeHarness()
        let reference = OfflineTrackReference(
            trackRatingKey: harness.track.id, trackSourceCompositeKey: harness.sourceKey
        )
        _ = try await harness.targetRepository.upsertTarget(
            key: "album", kind: .album, ratingKey: "album-1", sourceCompositeKey: harness.sourceKey,
            displayName: "Album"
        )
        try await harness.targetRepository.replaceMemberships(targetKey: "album", trackReferences: [reference])
        _ = try await harness.targetRepository.upsertTarget(
            key: "shared", kind: .playlist, ratingKey: UUID().uuidString,
            sourceCompositeKey: Playlist.cloudPlaylistKey, displayName: "Shared", cloudAccount: "account"
        )
        try await harness.targetRepository.replaceMemberships(
            targetKey: "shared", keyedReferences: ["item-1": reference, "item-2": reference]
        )
        try await harness.targetRepository.updateTarget(
            key: "shared", status: .completed, totalTrackCount: 1, completedTrackCount: 1, progress: 1, lastError: nil
        )

        _ = try await harness.service.deleteTrack(harness.track)

        let targets = try await harness.targetRepository.fetchTargets()
        let sharedReferences = try await harness.targetRepository.fetchKeyedTrackReferences(targetKey: "shared")
        XCTAssertEqual(targets.map(\.key), ["shared"])
        XCTAssertEqual(targets.first?.totalTrackCount, 0)
        XCTAssertTrue(sharedReferences.isEmpty)
    }

    func testEditTrackSendsFieldUpdatesAndRefreshesLocalTitle() async throws {
        let harness = try await makeHarness()

        _ = try await harness.service.editTrack(harness.track, title: "  New Track Title  ")

        XCTAssertEqual(harness.client.updatedSectionID, "lib")
        XCTAssertEqual(harness.client.updatedMetadataType, 10)
        XCTAssertEqual(harness.client.updatedIDs, [harness.track.id])
        XCTAssertEqual(
            harness.client.updatedFields,
            [
                PlexMetadataFieldUpdate(fieldName: "title", value: "New Track Title")
            ]
        )

        let updated = try await harness.libraryRepository.fetchTrack(
            ratingKey: harness.track.id,
            sourceCompositeKey: harness.track.sourceCompositeKey
        )
        XCTAssertEqual(updated?.title, "New Track Title")
    }

    func testDeleteTrackDoesNotCleanupLocalStateWhenRemoteDeleteFails() async throws {
        let harness = try await makeHarness(clientError: PlexAPIError.httpError(statusCode: 403))

        await XCTAssertThrowsErrorAsync(
            try await harness.service.deleteTrack(harness.track)
        )

        let existing = try await harness.libraryRepository.fetchTrack(
            ratingKey: harness.track.id,
            sourceCompositeKey: harness.track.sourceCompositeKey
        )
        XCTAssertNotNil(existing)
        XCTAssertTrue(harness.removedTrackIDs.ids.isEmpty)
        let toast = harness.service.deleteFailureToast(
            noun: "Track", itemID: harness.track.sourceScopedID,
            error: MetadataMutationError.insufficientPermissions, scope: .track
        )
        XCTAssertEqual(toast.style, .error)
        XCTAssertEqual(toast.title, "Couldn't delete track")
        XCTAssertEqual(toast.message, MetadataMutationError.insufficientPermissions.localizedDescription)
        XCTAssertEqual(toast.dedupeKey, "track-delete-failed-\(harness.track.sourceScopedID)")
    }

    func testDeleteTrackAttemptsServerDeleteWhenOwnershipHintIsMissing() async throws {
        let harness = try await makeHarness(canManageServer: false)

        try await harness.service.deleteTrack(harness.track)

        let existing = try await harness.libraryRepository.fetchTrack(
            ratingKey: harness.track.id,
            sourceCompositeKey: harness.track.sourceCompositeKey
        )
        XCTAssertNil(existing)
        XCTAssertEqual(harness.client.deletedIDs, [[harness.track.id]])
    }

    func testTitleCommandsKeepSourceScopedFeedbackAndPersistedNames() async throws {
        for noun in ["Track", "Album", "Artist"] {
            let harness = try await makeHarness()
            let title = "New \(noun)"
            let toast: ToastPayload
            let id: String
            let storedTitle: String?
            switch noun {
            case "Track":
                id = harness.track.id
                toast = try await harness.service.editTrack(harness.track, title: title)
                storedTitle = try await harness.libraryRepository.fetchTrack(ratingKey: id, sourceCompositeKey: harness.sourceKey)?.title
            case "Album":
                id = "album-1"
                let album = Album(id: id, key: "/library/metadata/\(id)", title: "Album", sourceCompositeKey: harness.sourceKey)
                toast = try await harness.service.editAlbum(album, title: title, scope: .albumDetail)
                storedTitle = try await harness.libraryRepository.fetchAlbum(ratingKey: id, sourceCompositeKey: harness.sourceKey)?.title
            default:
                id = "artist-1"
                let artist = Artist(id: id, key: "/library/metadata/\(id)", name: "Artist", sourceCompositeKey: harness.sourceKey)
                toast = try await harness.service.editArtist(artist, title: title)
                storedTitle = try await harness.libraryRepository.fetchArtist(ratingKey: id, sourceCompositeKey: harness.sourceKey)?.name
            }
            XCTAssertEqual(storedTitle, title)
            XCTAssertEqual(harness.client.updatedSectionID, "lib")
            XCTAssertEqual(harness.client.updatedIDs, [id])
            XCTAssertEqual(harness.client.updatedFields, [PlexMetadataFieldUpdate(fieldName: "title", value: title)])
            XCTAssertEqual(toast.style, .success)
            XCTAssertEqual(toast.iconSystemName, "checkmark.circle.fill")
            XCTAssertEqual(toast.title, "\(noun) updated")
            XCTAssertEqual(toast.message, "\"\(title)\" was saved to Plex.")
            let scope = noun == "Album" ? "album-detail" : noun.lowercased()
            XCTAssertEqual(toast.dedupeKey, "\(scope)-edit-\(harness.sourceKey)||\(id)")
        }
    }

    func testAlbumDeletionRetainsDetailFeedbackScope() async throws {
        let harness = try await makeHarness()
        let album = Album(id: "album-1", key: "/library/metadata/album-1", title: "Album", sourceCompositeKey: harness.sourceKey)
        let toast = try await harness.service.deleteAlbum(album, scope: .albumDetail)
        let storedAlbum = try await harness.libraryRepository.fetchAlbum(ratingKey: album.id, sourceCompositeKey: harness.sourceKey)
        XCTAssertNil(storedAlbum)
        XCTAssertEqual(toast.title, "Album deleted")
        XCTAssertEqual(toast.message, "\"Album\" was removed from Plex.")
        XCTAssertEqual(toast.dedupeKey, "album-detail-delete-\(album.sourceScopedID)")
        let failure = harness.service.editFailureToast(noun: "Album", itemID: album.sourceScopedID, error: MetadataMutationError.invalidSource, scope: .albumDetail)
        XCTAssertEqual(failure.title, "Couldn't edit album")
        XCTAssertEqual(failure.message, MetadataMutationError.invalidSource.localizedDescription)
        XCTAssertEqual(failure.dedupeKey, "album-detail-edit-failed-\(album.sourceScopedID)")
    }

    // MARK: - Harness

    private func makeHarness(
        isOffline: Bool = false,
        canManageServer: Bool = true,
        clientError: Error? = nil
    ) async throws -> Harness {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)
        let targetRepository = OfflineDownloadTargetRepository(coreDataStack: stack)
        let artworkDownloadManager = ArtworkDownloadManager()
        let sourceKey = "plex:acc:srv:lib"

        _ = try await libraryRepository.upsertMusicSource(
            compositeKey: sourceKey,
            type: "plex",
            accountId: "acc",
            serverId: "srv",
            libraryId: "lib",
            displayName: "Library",
            accountName: "Account"
        )
        try await libraryRepository.batchUpsertArtists(
            [
                ArtistUpsertInput(
                    ratingKey: "artist-1",
                    key: "/library/metadata/artist-1",
                    name: "Artist",
                    summary: nil,
                    thumbPath: nil,
                    artPath: nil,
                    dateAdded: nil,
                    dateModified: nil
                )
            ],
            sourceCompositeKey: sourceKey
        )
        try await libraryRepository.batchUpsertAlbums(
            [
                AlbumUpsertInput(
                    ratingKey: "album-1",
                    key: "/library/metadata/album-1",
                    title: "Album",
                    artistName: "Artist",
                    albumArtist: "Artist",
                    artistRatingKey: "artist-1",
                    summary: nil,
                    thumbPath: nil,
                    artPath: nil,
                    year: 2024,
                    trackCount: 1,
                    dateAdded: nil,
                    dateModified: nil,
                    rating: nil
                )
            ],
            sourceCompositeKey: sourceKey
        )
        let cdTrack = try await libraryRepository.upsertTrack(
            ratingKey: "track-1",
            key: "/library/metadata/track-1",
            title: "Track",
            artistName: "Artist",
            albumName: "Album",
            albumRatingKey: "album-1",
            trackNumber: 1,
            discNumber: 1,
            duration: 180_000,
            thumbPath: nil,
            streamKey: "/library/parts/track-1/file.mp3",
            dateAdded: nil,
            dateModified: nil,
            lastPlayed: nil,
            lastRatedAt: nil,
            rating: nil,
            playCount: nil,
            genreNames: nil,
            sourceCompositeKey: sourceKey
        )

        let client = MockMetadataMutationClient(error: clientError)
        let removedTrackIDs = TrackIDBox()
        let service = MetadataMutationService(
            libraryRepository: libraryRepository,
            downloadManager: downloadManager,
            targetRepository: targetRepository,
            artworkDownloadManager: artworkDownloadManager,
            isOffline: { isOffline },
            canManageServer: { _, _ in canManageServer },
            makeClient: { _, _ in client },
            clearLyricsCache: { _, _ in },
            removeDeletedTracksFromPlayback: { trackIDs in
                removedTrackIDs.ids.formUnion(trackIDs)
            }
        )

        return Harness(
            service: service,
            libraryRepository: libraryRepository,
            downloadManager: downloadManager,
            targetRepository: targetRepository,
            client: client,
            removedTrackIDs: removedTrackIDs,
            track: Track(from: cdTrack),
            sourceKey: sourceKey
        )
    }

    private struct Harness {
        let service: MetadataMutationService
        let libraryRepository: LibraryRepository
        let downloadManager: DownloadManager
        let targetRepository: OfflineDownloadTargetRepository
        let client: MockMetadataMutationClient
        let removedTrackIDs: TrackIDBox
        let track: Track
        let sourceKey: String
    }

    private final class MockMetadataMutationClient: MetadataMutationClient, @unchecked Sendable {
        private let error: Error?
        private(set) var deletedIDs: [[String]] = []
        private(set) var updatedSectionID: String?
        private(set) var updatedMetadataType: Int?
        private(set) var updatedIDs: [String] = []
        private(set) var updatedFields: [PlexMetadataFieldUpdate] = []

        init(error: Error? = nil) {
            self.error = error
        }

        func deleteMetadata(ids: [String]) async throws {
            if let error { throw error }
            deletedIDs.append(ids)
        }

        func updateMetadata(
            sectionId: String,
            metadataType: Int,
            ids: [String],
            fieldUpdates: [PlexMetadataFieldUpdate]
        ) async throws {
            if let error { throw error }
            updatedSectionID = sectionId
            updatedMetadataType = metadataType
            updatedIDs = ids
            updatedFields = fieldUpdates
        }
    }

    private final class TrackIDBox {
        var ids: Set<String> = []
    }
}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ errorHandler: (Error) -> Void = { _ in },
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("Expected error to be thrown", file: file, line: line)
    } catch {
        errorHandler(error)
    }
}
