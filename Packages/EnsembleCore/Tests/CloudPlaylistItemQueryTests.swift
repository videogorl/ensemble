@testable import EnsembleCore
@testable import EnsembleRules
import EnsembleCloud
import XCTest

@MainActor
final class CloudPlaylistItemQueryTests: XCTestCase {
    /// Design 3.1: the stored artist, and unknown numbers reach the stand-in as 0 (not `Track`'s disc default of 1).
    func testItemBecomesQueryWithStoredValuesAndZeroForUnknownNumbers() {
        struct Case {
            let name: String
            let item: CloudPlaylistItem
            let artist: String?
            let track: Int
            let disc: Int
            let durationMs: Int?
        }
        let date = Date(timeIntervalSince1970: 0)
        let cases = [
            Case(
                name: "full",
                item: CloudPlaylistItem(addedAt: date, title: "Song", artist: "Artist", album: "Album", trackNumber: 3, discNumber: 2,
                                        durationMs: 248_999, plexServerID: "s", plexRatingKey: "9"),
                artist: "Artist", track: 3, disc: 2, durationMs: 248_999
            ),
            Case(
                name: "unknown numbers and artist",
                item: CloudPlaylistItem(addedAt: date, title: "Song"),
                artist: nil, track: 0, disc: 0, durationMs: nil
            ),
            Case(
                name: "values no library row can hold are unknown",
                item: CloudPlaylistItem(addedAt: date, title: "Song", artist: "Artist", trackNumber: 0, discNumber: -1, durationMs: Int64.max),
                artist: "Artist", track: 0, disc: 0, durationMs: nil
            )
        ]
        for testCase in cases {
            let query = TrackCopyQuery(testCase.item)
            XCTAssertEqual(query.artist, testCase.artist, testCase.name)
            XCTAssertEqual(query.standIn.trackNumber, testCase.track, testCase.name)
            XCTAssertEqual(query.standIn.discNumber, testCase.disc, testCase.name)
            XCTAssertEqual(query.durationMs, testCase.durationMs, testCase.name)
        }
        let hinted = TrackCopyQuery(cases[0].item)
        XCTAssertEqual(hinted.plexServerID, "s")
        XCTAssertEqual(hinted.plexRatingKey, "9")
    }

    func testPlaceholderHasRecordNameAndNoSourceKey() {
        let query = TrackCopyQuery(CloudPlaylistItem(addedAt: Date(), title: "Nowhere", artist: "Nobody", durationMs: 1_000))
        let track = CloudPlaylistDetailViewModel.placeholder(recordName: "rec-1", query: query)
        XCTAssertEqual(track.id, "rec-1")
        XCTAssertNil(track.sourceCompositeKey)
        XCTAssertEqual(track.unavailableReason, "Not in your libraries")
        XCTAssertFalse(track.isLibraryAvailable)
    }
}
