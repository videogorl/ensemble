import EnsembleSupport
import Foundation

/// Shared Playlists' local JSON files: `account.json` at the root, then one folder per
/// iCloud user with `index.json` and one `<zone>.json` per playlist.
/// The store and account gate write these files atomically.
struct CloudPlaylistFiles: Sendable {
    let root: URL

    static var defaultRoot: URL {
        #if DEBUG
        let name = "Playlists-Debug"
        #else
        let name = "Playlists"
        #endif
        return EnsembleDirectories.applicationSupport
            .appendingPathComponent("EnsembleCloud", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    func loadAccount() -> CloudPlaylistAccount? {
        load(root.appendingPathComponent("account.json"))
    }

    func saveAccount(_ account: CloudPlaylistAccount) throws {
        try save(account, to: root.appendingPathComponent("account.json"))
    }

    func loadIndex(folder: String) -> CloudPlaylistIndex? {
        guard let index: CloudPlaylistIndex = load(directory(folder).appendingPathComponent("index.json")),
              index.zones.allSatisfy({ zone, entry in
                  CloudPlaylistRecord.playlistID(ofZone: zone) != nil && entry.summary.zoneName == zone
              }),
              index.work.keys.allSatisfy({ CloudPlaylistRecord.playlistID(ofZone: $0) != nil })
        else { return nil }
        return index
    }

    func saveIndex(_ index: CloudPlaylistIndex, folder: String) throws {
        try save(index, to: directory(folder).appendingPathComponent("index.json"))
    }

    /// Nil for an absent, unreadable or mismatched file.
    func loadFile(zone: String, folder: String) -> CloudPlaylistFile? {
        let file: CloudPlaylistFile? = load(fileURL(zone: zone, folder: folder))
        return file?.zoneName == zone ? file : nil
    }

    func saveFile(_ file: CloudPlaylistFile, zone: String, folder: String) throws {
        guard file.zoneName == zone else { throw CocoaError(.fileWriteInvalidFileName) }
        try save(file, to: fileURL(zone: zone, folder: folder))
    }

    /// Only for an authorized deletion: a zone deleted in iCloud or confirmed here.
    func removeFile(zone: String, folder: String) throws {
        try remove(fileURL(zone: zone, folder: folder))
    }

    private func remove(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Deletion can be replayed after a successful unlink.
        }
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

    func removeAccount() throws {
        try remove(root.appendingPathComponent("account.json"))
    }

    private func load<Value: Decodable>(_ url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func save(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
