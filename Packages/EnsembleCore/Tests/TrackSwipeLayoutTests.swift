import XCTest
@testable import EnsembleCore

final class TrackSwipeLayoutTests: XCTestCase {
    func testDefaultLayoutMatchesProductDecision() {
        let layout = TrackSwipeLayout.default

        XCTAssertEqual(layout.leading, [.playNext, .playLast])
        XCTAssertEqual(layout.trailing, [.favoriteToggle, .addToPlaylist])
    }

    func testSanitize() {
        let cases: [(name: String, input: TrackSwipeLayout, leading: [TrackSwipeAction?], trailing: [TrackSwipeAction?])] = [
            ("trims to two slots per edge",
             TrackSwipeLayout(leading: [.playNext, .playLast, .favoriteToggle], trailing: [.addToPlaylist, .favoriteToggle, .playNext]),
             [.playNext, .playLast], [.addToPlaylist, .favoriteToggle]),
            ("allows the same action on opposite edges",
             TrackSwipeLayout(leading: [.playNext, .playLast], trailing: [.playNext, .favoriteToggle]),
             [.playNext, .playLast], [.playNext, .favoriteToggle]),
            ("removes duplicates within each edge",
             TrackSwipeLayout(leading: [.playNext, .playNext], trailing: [.favoriteToggle, .favoriteToggle]),
             [.playNext, nil], [.favoriteToggle, nil]),
            ("restores defaults when all slots are empty",
             TrackSwipeLayout(leading: [nil, nil], trailing: [nil, nil]),
             [.playNext, .playLast], [.favoriteToggle, .addToPlaylist]),
        ]
        for testCase in cases {
            var layout = testCase.input
            layout.sanitize()
            XCTAssertEqual(layout.leading, testCase.leading, testCase.name)
            XCTAssertEqual(layout.trailing, testCase.trailing, testCase.name)
        }
    }
}
