import XCTest

@testable import EnsembleCore

@MainActor
final class SharedWithYouMergeTests: XCTestCase {
    func testOnlyAnAnsweredLookupReplacesOrRemovesAnEntry() {
        let failed = URL(string: "https://ensemble.example/album/failed")!
        let gone = URL(string: "https://ensemble.example/album/gone")!
        let fresh = URL(string: "https://ensemble.example/album/fresh")!
        let prior = [entry(failed, id: "failed"), entry(gone, id: "gone")]
        let answers: [URL: SharedWithYouStore.Entry?] = [gone: nil, fresh: entry(fresh, id: "fresh")]

        let merged = SharedWithYouStore.merged(
            links: [failed, gone, fresh].map { ($0, nil) },
            answers: answers,
            prior: prior
        )

        XCTAssertEqual(merged.map { $0.url }, [failed, fresh])
    }

    private func entry(_ url: URL, id: String) -> SharedWithYouStore.Entry {
        let item = HubItem(
            id: id, type: "album", title: id, subtitle: nil, thumbPath: nil, year: nil,
            sourceCompositeKey: "plex:account:server:library"
        )
        return SharedWithYouStore.Entry(url: url, content: .library(DisplayHubItem(items: [item])), highlight: nil)
    }
}
