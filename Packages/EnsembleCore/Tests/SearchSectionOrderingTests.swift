import XCTest
@testable import EnsembleCore

final class SearchSectionOrderingTests: XCTestCase {
    func testSearchSectionSortPriorityMatchesExpectedOrder() {
        XCTAssertLessThan(SearchSection.artists.sortPriority, SearchSection.albums.sortPriority)
        XCTAssertLessThan(SearchSection.albums.sortPriority, SearchSection.playlists.sortPriority)
        XCTAssertLessThan(SearchSection.playlists.sortPriority, SearchSection.songs.sortPriority)
    }
}
