import XCTest
@testable import EnsembleCore

// MARK: - SharePayload Assertions

/// ShareService tests focus on payload assembly logic.
/// SongLinkService is tested separately; ShareService uses it as a dependency.
final class ShareServiceTests: XCTestCase {

    // MARK: - Track File Payload

    func testTrackWithLocalFile_returnsFilePayload() {
        // A track with a localFilePath should return a file payload directly
        let tempPath = NSTemporaryDirectory() + "test_share_\(UUID().uuidString).mp3"
        FileManager.default.createFile(atPath: tempPath, contents: Data("fake audio".utf8))
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        let track = Track(
            id: "1",
            key: "/library/metadata/1",
            title: "Downloaded Track",
            artistName: "Artist",
            localFilePath: tempPath,
            downloadedQuality: "original"
        )

        XCTAssertTrue(track.isDownloaded)
        XCTAssertNotNil(ShareService.matchingLocalFileURL(for: track, quality: .original))
        XCTAssertNil(ShareService.matchingLocalFileURL(for: track, quality: .high))
    }

    func testOfflineServerFallsBackToDownloadedFileAtAnotherQuality() {
        let tempPath = NSTemporaryDirectory() + "test_share_fallback_\(UUID().uuidString).mp3"
        FileManager.default.createFile(atPath: tempPath, contents: Data("fake audio".utf8))
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        let track = Track(
            id: "1",
            key: "/library/metadata/1",
            title: "Downloaded Track",
            localFilePath: tempPath,
            downloadedQuality: "medium"
        )

        XCTAssertNil(
            ShareService.localFileURL(
                for: track,
                quality: .high,
                serverState: .connected(url: "https://plex")
            )
        )
        XCTAssertNil(ShareService.localFileURL(for: track, quality: .high, serverState: .unknown))
        XCTAssertEqual(
            ShareService.localFileURL(for: track, quality: .high, serverState: .offline),
            URL(fileURLWithPath: tempPath)
        )
    }

    func testTrackWithoutLocalFile_isNotDownloaded() {
        let track = Track(
            id: "1",
            key: "/library/metadata/1",
            title: "Streaming Track"
        )

        XCTAssertFalse(track.isDownloaded)
        XCTAssertNil(track.localFilePath)
    }

    func testTrackFileExportMetadataDefaultsExtensionlessTrackToMP3() {
        let track = Track(
            id: "1",
            key: "/library/metadata/1",
            title: "Extensionless",
            artistName: "Artist",
            trackNumber: 5,
            localFilePath: "/tmp/cache/audio-file"
        )

        let metadata = TrackFileExportMetadata(track: track)

        XCTAssertEqual(metadata.fileExtension, "mp3")
        XCTAssertEqual(metadata.fileName, "05. Extensionless - Artist.mp3")
    }

    func testTrackFileExportMetadataPrefersLocalExtension() {
        let track = Track(
            id: "1",
            key: "/library/metadata/1",
            title: "Lossless",
            artistName: "Artist",
            streamKey: "/library/parts/1/file.mp3",
            localFilePath: "/tmp/cache/audio-file.FLAC",
            downloadedQuality: "original"
        )

        let metadata = TrackFileExportMetadata(track: track)

        XCTAssertEqual(metadata.fileExtension, "flac")
        XCTAssertEqual(metadata.fileName, "Lossless - Artist.flac")

        let transcodedMetadata = TrackFileExportMetadata(track: track, quality: .medium)
        XCTAssertEqual(transcodedMetadata.fileName, "Lossless - Artist.mp3")

        let mediumDownload = track.withLocalFilePath("/tmp/cache/audio-file_medium.m4a")
        XCTAssertEqual(TrackFileExportMetadata(track: mediumDownload).fileName, "Lossless - Artist.mp3")
    }

    func testSharingQualityDefaultsToOriginalWhenUnset() {
        let suiteName = "ShareServiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        XCTAssertEqual(
            AudioQualityPreference.storedSharingQuality(in: defaults),
            AudioQualityPreference.defaultSharingQuality
        )
    }

    func testTrackFileExportMetadataFallsBackToStreamExtension() {
        let track = Track(
            id: "1",
            key: "/library/metadata/1",
            title: "Remote",
            streamKey: "/library/parts/1/Remote%20Track.m4a?download=1"
        )

        let metadata = TrackFileExportMetadata(track: track)

        XCTAssertEqual(metadata.fileExtension, "m4a")
        XCTAssertEqual(metadata.fileName, "Remote.m4a")
    }

    func testTrackFileExportMetadataSanitizesFilename() {
        let track = Track(
            id: "1",
            key: "/library/metadata/1",
            title: "A/B:C?",
            artistName: "Artist|Name",
            streamKey: "/library/parts/1/file.mp3"
        )

        let metadata = TrackFileExportMetadata(track: track)

        XCTAssertEqual(metadata.fileName, "A_B_C_ - Artist_Name.mp3")
    }

    func testAudioExportRejectsTruncatedFile() {
        XCTAssertFalse(ShareService.isCompleteAudioExport(actualByteCount: 999, expectedByteCount: 1_000))
        XCTAssertTrue(ShareService.isCompleteAudioExport(actualByteCount: 1_000, expectedByteCount: 1_000))
        XCTAssertTrue(ShareService.isCompleteAudioExport(actualByteCount: 1_000, expectedByteCount: nil))
    }

}
