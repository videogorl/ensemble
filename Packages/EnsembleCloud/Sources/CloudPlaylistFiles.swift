import CryptoKit
import Foundation

/// Shared Playlists' local JSON files: `account.json` at the root, then one folder per
/// iCloud user with `index.json` and one `<zone>.json` per owned playlist. Playlists
/// shared with the user live under `Shared/`: an `index.json` and a folder per owner.
/// The store and account gate write these files atomically.
struct CloudPlaylistFiles: Sendable {
    let root: URL

    static var defaultRoot: URL {
        SettingsCloudStore.defaultDirectory.appendingPathComponent("Playlists", isDirectory: true)
    }

    func loadAccount() -> CloudPlaylistAccount? {
        load(root.appendingPathComponent("account.json"))
    }

    func saveAccount(_ account: CloudPlaylistAccount) throws {
        try save(account, to: root.appendingPathComponent("account.json"))
    }

    /// One index per database: `<user>/index.json` for the private database,
    /// `<user>/Shared/index.json` for the shared one.
    func loadIndex(folder: String, database: CloudPlaylistDatabase) -> CloudPlaylistIndex? {
        guard let index: CloudPlaylistIndex = load(directory(folder, database).appendingPathComponent("index.json")),
              index.zones.allSatisfy({ key, entry in
                  CloudPlaylistID(key: key)?.database == database && entry.summary.id.key == key
              }),
              index.work.keys.allSatisfy({ CloudPlaylistID(key: $0)?.database == database })
        else { return nil }
        return index
    }

    func saveIndex(_ index: CloudPlaylistIndex, folder: String, database: CloudPlaylistDatabase) throws {
        try save(index, to: directory(folder, database).appendingPathComponent("index.json"))
    }

    /// Nil for an absent, unreadable or mismatched file.
    func loadFile(_ id: CloudPlaylistID, folder: String) -> CloudPlaylistFile? {
        let file: CloudPlaylistFile? = load(fileURL(id, folder: folder))
        return file?.id == id ? file : nil
    }

    func saveFile(_ file: CloudPlaylistFile, folder: String, stagedCovers: [String: URL] = [:]) throws {
        guard let id = file.id else { throw CocoaError(.fileWriteInvalidFileName) }
        var promoted: URL?
        if let name = file.cover, let staged = stagedCovers[name] {
            let destination = coverURL(name, id, folder: folder)
            if !FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: staged, to: destination)
                promoted = destination
            }
        }
        do {
            try save(file, to: fileURL(id, folder: folder))
        } catch {
            if let promoted { try? FileManager.default.removeItem(at: promoted) }
            throw error
        }
        removeCovers(id, folder: folder, keeping: file.cover)
    }

    /// Only for an authorized deletion: a zone deleted in iCloud, left, or confirmed here.
    func removeFile(_ id: CloudPlaylistID, folder: String) throws {
        try remove(fileURL(id, folder: folder))
        removeCovers(id, folder: folder, keeping: nil)
    }

    static let coverByteLimit = 10 << 20

    func stageCover(from source: URL, _ id: CloudPlaylistID) throws -> (name: String, url: URL)? {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(
            "CloudPlaylistCover-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: staged.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: staged)
        defer { try? output.close() }
        var hash = SHA256()
        var size = 0
        do {
            while let chunk = try input.read(upToCount: 1 << 16), !chunk.isEmpty {
                size += chunk.count
                guard size <= Self.coverByteLimit else {
                    try? FileManager.default.removeItem(at: staged)
                    return nil
                }
                hash.update(data: chunk)
                try output.write(contentsOf: chunk)
            }
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        let digest = hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        return ("\(id.zoneName)-\(digest).jpg", staged)
    }

    func coverURL(_ name: String, _ id: CloudPlaylistID, folder: String) -> URL {
        fileURL(id, folder: folder).deletingLastPathComponent().appendingPathComponent(name)
    }

    private func removeCovers(_ id: CloudPlaylistID, folder: String, keeping kept: String?) {
        let parent = fileURL(id, folder: folder).deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name != kept && name.hasPrefix(id.zoneName + "-") && name.hasSuffix(".jpg") {
            try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
        }
    }

    private func remove(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Deletion can be replayed after a successful unlink.
        }
    }

    /// Playlists with a file in the database's part of the folder.
    func idsWithFiles(folder: String, database: CloudPlaylistDatabase) -> Set<CloudPlaylistID> {
        let root = directory(folder, database)
        func zones(in url: URL) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).compactMap {
                $0.hasSuffix(".json") ? String($0.dropLast(".json".count)) : nil
            }
        }
        switch database {
        case .private:
            return Set(zones(in: root).compactMap { CloudPlaylistRecord.playlistID(ofZone: $0) }.map { CloudPlaylistID(uuid: $0) })
        case .shared:
            let owners = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            return Set(owners.flatMap { folderName -> [CloudPlaylistID] in
                guard let owner = folderName.removingPercentEncoding, !owner.isEmpty else { return [] }
                return zones(in: root.appendingPathComponent(folderName, isDirectory: true))
                    .compactMap { CloudPlaylistRecord.playlistID(ofZone: $0) }.map { CloudPlaylistID(uuid: $0, owner: owner) }
            })
        }
    }

    private func directory(_ folder: String, _ database: CloudPlaylistDatabase) -> URL {
        let user = root.appendingPathComponent(Self.safe(folder), isDirectory: true)
        return database == .private ? user : user.appendingPathComponent("Shared", isDirectory: true)
    }

    private func fileURL(_ id: CloudPlaylistID, folder: String) -> URL {
        let base = directory(folder, id.database)
        let parent = id.owner.map { base.appendingPathComponent(Self.safe($0), isDirectory: true) } ?? base
        return parent.appendingPathComponent("\(id.zoneName).json")
    }

    private static func safe(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(["_", "-"])) ?? "_"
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
