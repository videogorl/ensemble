import OSLog
import TVServices

/// The Top Shelf: Recently Played, then Pinned, from the snapshot the TV app keeps in the app group.
final class ContentProvider: TVTopShelfContentProvider {
    private static let logger = Logger(subsystem: "com.videogorl.ensemble.topshelf", category: "topshelf")

    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        guard let snapshot = TVTopShelfSnapshot.load() else {
            Self.logger.info("No snapshot; showing no content")
            return nil
        }
        let sections = [("Recently Played", snapshot.recentlyPlayed), ("Pinned", snapshot.pinned)]
            .filter { !$0.1.isEmpty }
            .map { title, items in
                let collection = TVTopShelfItemCollection(items: items.map(Self.makeItem))
                collection.title = title
                return collection
            }
        Self.logger.info("Serving \(sections.count, privacy: .public) sections")
        return sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections)
    }

    private static func makeItem(_ item: TVTopShelfSnapshot.Item) -> TVTopShelfSectionedItem {
        let result = TVTopShelfSectionedItem(identifier: "\(item.kind.rawValue)|\(item.sourceKey)|\(item.id)")
        result.title = item.title
        result.imageShape = .square
        if let file = item.artworkFile, let url = TVTopShelfSnapshot.artworkDirectory?.appendingPathComponent(file) {
            result.setImageURL(url, for: .screenScale1x)
            result.setImageURL(url, for: .screenScale2x)
        }
        result.playAction = TVTopShelfAction(url: item.playURL)
        result.displayAction = TVTopShelfAction(url: item.displayURL)
        return result
    }
}
