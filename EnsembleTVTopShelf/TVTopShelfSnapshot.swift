import Foundation

/// What the Top Shelf shows. The TV app writes it, and the extension only reads it, so the extension never
/// opens the Core Data store or touches the network. Compiled into both targets.
///
/// It lives in the app group's Caches, the one writable place there on tvOS. The system may purge it;
/// the app writes it again at launch and whenever recents or pins change, and the extension treats a
/// missing file as no content.
struct TVTopShelfSnapshot: Codable, Equatable {
    static let appGroup = "group.com.videogorl.ensemble"
    static let scheme = "ensemble"
    /// How many items each section holds.
    static let sectionLimit = 10

    struct Item: Codable, Equatable {
        enum Kind: String, Codable { case album, playlist }

        let kind: Kind
        let id: String
        let sourceKey: String
        let title: String
        let subtitle: String?
        /// A JPEG in `artworkDirectory`, copied there by the app; never a Plex URL, which would carry a token.
        let artworkFile: String?

        /// Opens the item's detail, the same `ensemble://album/<id>?sourceKey=` route the iOS app understands.
        var displayURL: URL { url(host: kind.rawValue, path: "/\(id)") }
        /// Starts playing the item.
        var playURL: URL { url(host: "play", path: "/\(kind.rawValue)/\(id)") }

        private func url(host: String, path: String) -> URL {
            var components = URLComponents()
            components.scheme = TVTopShelfSnapshot.scheme
            components.host = host
            components.path = path
            components.queryItems = [URLQueryItem(name: "sourceKey", value: sourceKey)]
            return components.url!
        }
    }

    var recentlyPlayed: [Item] = []
    var pinned: [Item] = []

    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Library/Caches/TopShelf", isDirectory: true)
    }

    static var artworkDirectory: URL? { directory?.appendingPathComponent("Artwork", isDirectory: true) }
    private static var fileURL: URL? { directory?.appendingPathComponent("snapshot.json") }

    static func load() -> TVTopShelfSnapshot? {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(TVTopShelfSnapshot.self, from: data)
    }

    func write() throws {
        guard let directory = Self.directory, let fileURL = Self.fileURL else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: fileURL, options: .atomic)
    }
}
