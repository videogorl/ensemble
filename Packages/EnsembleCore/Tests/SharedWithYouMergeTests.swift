import XCTest

@testable import EnsembleCore

@MainActor
final class SharedWithYouMergeTests: XCTestCase {
    func testLookupsAddOrReplaceEntriesButNeverRemoveThem() {
        let unanswered = URL(string: "https://ensemble.example/album/unanswered")!
        let replaced = URL(string: "https://ensemble.example/album/replaced")!
        let fresh = URL(string: "https://ensemble.example/album/fresh")!
        let prior = [entry(unanswered, id: "unanswered"), entry(replaced, id: "old")]
        let answers = [replaced: entry(replaced, id: "new"), fresh: entry(fresh, id: "fresh")]

        let merged = SharedWithYouStore.merged(
            links: [unanswered, replaced, fresh].map { ($0, nil) },
            answers: answers,
            prior: prior
        )

        XCTAssertEqual(merged, [prior[0], answers[replaced], answers[fresh]])
    }

    private func entry(_ url: URL, id: String) -> SharedWithYouStore.Entry {
        let item = HubItem(
            id: id, type: "album", title: id, subtitle: nil, thumbPath: nil, year: nil,
            sourceCompositeKey: "plex:account:server:library"
        )
        return SharedWithYouStore.Entry(url: url, content: .library(DisplayHubItem(items: [item])), highlight: nil)
    }
}
