import EnsembleSupport
import Foundation

/// Shared Playlists' local JSON files: `account.json` at the root, then one folder per
/// iCloud user with `index.json` and one `<zone>.json` per playlist. Only
/// `CloudPlaylistStore` calls this, inside its serial lane. Every write is atomic.
struct CloudPlaylistFiles: Sendable {
    let root: URL

    static var defaultRoot: URL {
        EnsembleDirectories.applicationSupport
            .appendingPathComponent("EnsembleCloud", isDirectory: true)
            .appendingPathComponent("Playlists", isDirectory: true)
    }

    func loadAccount() -> CloudPlaylistAccount? {
        load(root.appendingPathComponent("account.json"))
    }

    func saveAccount(_ account: CloudPlaylistAccount) throws {
        try save(account, to: root.appendingPathComponent("account.json"))
    }

    func loadIndex(folder: String) -> CloudPlaylistIndex? {
        load(directory(folder).appendingPathComponent("index.json"))
    }

    func saveIndex(_ index: CloudPlaylistIndex, folder: String) throws {
        try save(index, to: directory(folder).appendingPathComponent("index.json"))
    }

    func loadFile(zone: String, folder: String) -> CloudPlaylistFile? {
        load(fileURL(zone: zone, folder: folder))
    }

    /// Saves the file, or removes it when nil.
    func saveFile(_ file: CloudPlaylistFile?, zone: String, folder: String) throws {
        let url = fileURL(zone: zone, folder: folder)
        guard let file else {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return
        }
        try save(file, to: url)
    }

    /// Zones with a playlist file in the folder.
    func zonesWithFiles(folder: String) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory(folder).path)) ?? []
        return Set(names.compactMap { name in
            guard name.hasSuffix(".json") else { return nil }
            let zone = String(name.dropLast(".json".count))
            return CloudPlaylistRecord.playlistID(ofZone: zone) != nil ? zone : nil
        })
    }

    private func directory(_ folder: String) -> URL {
        let safe = folder.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(["_", "-"])) ?? "_"
        return root.appendingPathComponent(safe, isDirectory: true)
    }

    private func fileURL(zone: String, folder: String) -> URL {
        directory(folder).appendingPathComponent("\(zone).json")
    }

    private func load<Value: Decodable>(_ url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            EnsembleCloudLogger.error("Shared playlists: unreadable local file \(url.lastPathComponent); treating it as lost")
            return nil
        }
    }

    private func save(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
