@testable import EnsembleCore
@testable import EnsembleCloud
import XCTest

@MainActor
final class CloudPlaylistEditTests: XCTestCase {
    func testAddWithNoConfirmedSavesAndAnUnknownResultIsUnconfirmed() {
        XCTAssertTrue(MutationCoordinator.isUnconfirmedAdd(CloudPlaylistAddResult(unknown: 1)))
        XCTAssertFalse(MutationCoordinator.isUnconfirmedAdd(CloudPlaylistAddResult(saved: ["saved"], unknown: 1)))
        XCTAssertFalse(MutationCoordinator.isUnconfirmedAdd(CloudPlaylistAddResult(failed: 1)))
    }

    private func plex(_ id: String, title: String = "Song", album: String = "Album", server: String = "srv") -> Track {
        Track(id: id, key: "/library/metadata/\(id)", title: title, artistName: "Artist", albumName: album,
              trackNumber: 2, duration: 200.9, sourceCompositeKey: "plex:acct:\(server):lib")
    }

    /// Design 5: adding keeps the song's identity and its own hint, skips only exact hint matches, keeps similar songs.
    func testAddingSkipsExactHintMatchesAndKeepsSimilarSongs() {
        let existing = [CloudPlaylistItem(track: plex("1"))]
        let cases: [(name: String, tracks: [Track], expected: [String])] = [
            ("same copy is skipped", [plex("1")], []),
            ("same song on another server is kept", [plex("1", server: "other")], ["1"]),
            ("same title, another version is kept", [plex("2", album: "Deluxe")], ["2"]),
            ("repeats within one add are skipped", [plex("3"), plex("3")], ["3"]),
        ]
        for testCase in cases {
            let added = CloudPlaylistItem.itemsToAdd(from: testCase.tracks, existing: existing)
            XCTAssertEqual(added.compactMap(\.plexRatingKey), testCase.expected, testCase.name)
        }
        let item = CloudPlaylistItem(track: plex("1"))
        XCTAssertEqual(item.plexServerID, "srv")
        XCTAssertEqual(item.durationMs, 200_900)
        XCTAssertEqual(item.artist, "Artist")
    }

    /// A song held twice: the row that started is the row that plays, through shuffles (item IDs persist) and dropped songs.
    func testPlayingRowFollowsTheStartedCopy() {
        let tracks = [plex("a"), plex("b"), plex("a"), plex("c")]
        let rows = ["r0", "r1", "r2", "r3"]
        let queue = tracks.map { QueueItem(track: $0) }
        let playing = CloudPlaylistPlayingRow()

        playing.willStart(tracks: tracks, rowIDs: rows)
        playing.queueChanged(queue, currentIndex: 2)
        XCTAssertEqual(playing.rowID, "r2")
        playing.queueChanged(queue, currentIndex: 0)
        XCTAssertEqual(playing.rowID, "r0")
        playing.queueChanged([queue[3], queue[2], queue[1], queue[0]], currentIndex: 1)
        XCTAssertEqual(playing.rowID, "r2", "a reordered queue keeps its item-to-row pairing")

        let unrelated = CloudPlaylistPlayingRow()
        unrelated.queueChanged(queue, currentIndex: 2)
        XCTAssertNil(unrelated.rowID, "a queue that didn't start here highlights by song")

        let dropped = CloudPlaylistPlayingRow()
        dropped.willStart(tracks: tracks, rowIDs: rows)
        let withoutB = [queue[0], queue[2], queue[3]]
        dropped.queueChanged(withoutB, currentIndex: 1)
        XCTAssertEqual(dropped.rowID, "r2", "a song the queue dropped doesn't shift later copies")
    }

    /// A tap on the second copy of a repeated song starts there, with or without hidden songs dropped.
    func testRepeatedSongStartsAtTheTappedCopy() {
        let tracks = [plex("a"), plex("b"), plex("a"), plex("c")]
        XCTAssertEqual(NowPlayingViewModel.visibleIndex(of: 2, in: tracks, visible: tracks), 2)
        XCTAssertEqual(NowPlayingViewModel.visibleIndex(of: 2, in: tracks, visible: [tracks[0], tracks[2], tracks[3]]), 1)
        XCTAssertEqual(NowPlayingViewModel.visibleIndex(of: 0, in: tracks, visible: tracks), 0)
        let items = tracks.enumerated().map { PlaylistItem(id: "r\($0.offset)", playlistItemID: nil, track: $0.element) }
        XCTAssertEqual(CloudPlaylistDetailViewModel.rowIDs(of: items, keeping: [tracks[0], tracks[2]]), ["r0", "r2"])
    }
}
