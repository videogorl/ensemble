#if DEBUG
import CloudKit
import EnsembleCloud
import Foundation

/// `ensemble://debug/cloud-playlists?action=…` drives the app's `CloudPlaylistService` against the
/// Development CloudKit environment before any UI exists. Commands run one at a time
/// in the order received and log counts and outcomes, never titles or record names,
/// with the `CLOUD_PLAYLIST_DEBUG` prefix. Zone and record names are in the local files.
///
/// - `state`: the account, index and every saved playlist
/// - `fetch`, `account`, `resolve`
/// - `watch&on=1|0` (a list screen is visible; the Mac then fetches every 60 s while active)
/// - `create&title=`, `seed&title=&count=` (create, then add `count` sample songs)
/// - `rename&zone=&title=`, `add&zone=&count=`, `remove&zone=&item=<record name>`
/// - `delete&zone=`, `finish&zone=`, `discard&zone=`
///
/// Titles must start with "ZZ Test", and only playlists titled that way can be edited
/// or deleted. Nothing runs while the main iCloud Sync switch is off.
public enum CloudPlaylistDebugRoute {
    @MainActor private static var tail: Task<Void, Never>?
    private static let titlePrefix = "ZZ Test"

    /// Returns true when the URL is this route.
    @MainActor
    public static func handle(_ url: URL, service: CloudPlaylistService) -> Bool {
        guard url.scheme == "ensemble", url.host == "debug", url.path == "/cloud-playlists" else { return false }
        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { $1 }
        )
        let action = query["action"] ?? "state"
        EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG accepted action=\(action)")
        guard service.availability == .available, let store = service.store else {
            EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG action=\(action) skipped: iCloud Sync is off, CloudKit is disabled or set unreachable")
            return true
        }
        let previous = tail
        tail = Task {
            await previous?.value
            do {
                try await run(action, query: query, service: service, store: store)
            } catch {
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG action=\(action) refused or failed: \(describe(error))")
            }
        }
        return true
    }

    @MainActor
    private static func run(
        _ action: String,
        query: [String: String],
        service: CloudPlaylistService,
        store: CloudPlaylistStore
    ) async throws {
        let zone = query["zone"] ?? ""
        // Refuse a non-playlist zone before anything, including the account check, is sent.
        if ["rename", "add", "remove", "delete", "finish", "discard"].contains(action) {
            try CloudPlaylistStore.requirePlaylistZone(zone)
        }
        let visible = try await store.checkAccount()
        switch action {
        case "state":
            break
        case "account":
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG account visible=\(visible)")
        case "fetch":
            await service.refresh(.debug)
        case "watch":
            service.setSurface(.list, visible: query["on"] != "0")
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG list surface visible=\(query["on"] != "0")")
        case "create", "seed":
            let title = try testTitle(query["title"])
            // A lost create must be resolved first; creating again would use new IDs.
            let resolved = try await service.resolveCreates()
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG resolved before create \(resolved.sorted { $0.key < $1.key })")
            let created = try await service.create(title: title)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG created a playlist")
            if action == "seed" {
                try await add(count: Int(query["count"] ?? "") ?? 3, to: created, service: service)
            }
        case "rename":
            try requireTestPlaylist(zone, service: service)
            try await service.rename(zone: zone, title: testTitle(query["title"]))
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG renamed a playlist")
        case "add":
            try requireTestPlaylist(zone, service: service)
            try await add(count: Int(query["count"] ?? "") ?? 1, to: zone, service: service)
        case "remove":
            try requireTestPlaylist(zone, service: service)
            let removed = try await service.remove([query["item"] ?? ""], from: zone)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG removed count=\(removed.count)")
        case "delete":
            try requireTestPlaylist(zone, service: service)
            try await service.delete(zone: zone)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG deleted a playlist")
        case "resolve":
            let outcomes = try await service.resolveCreates()
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG resolved \(outcomes.sorted { $0.key < $1.key })")
        case "finish":
            try await service.finishCreate(zone: zone)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG finished a create")
        case "discard":
            try await service.discardCreate(zone: zone)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG discarded a create")
        default:
            EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG unknown action=\(action)")
            return
        }
        await logState(store)
    }

    @MainActor
    private static func add(count: Int, to zone: String, service: CloudPlaylistService) async throws {
        let items = (1...max(1, min(count, 500))).map { number in
            CloudPlaylistItem(
                addedAt: Date(),
                title: "\(titlePrefix) Song \(number)",
                artist: "\(titlePrefix) Artist",
                album: "\(titlePrefix) Album",
                trackNumber: number,
                discNumber: 1,
                durationMs: Int64(180_000 + number)
            )
        }
        let result = try await service.add(items, to: zone)
        EnsembleLogger.info(
            "CLOUD_PLAYLIST_DEBUG added saved=\(result.saved.count) failed=\(result.failed) "
                + "deletedElsewhere=\(result.deletedElsewhere) unknown=\(result.unknown)"
        )
    }

    private static func logState(_ store: CloudPlaylistStore) async {
        let index = await store.indexDescription()
        EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG index \(index)")
        let playlists = await store.playlists()
        EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG playlists count=\(playlists.count)")
        for (number, playlist) in playlists.enumerated() {
            EnsembleLogger.info(
                "CLOUD_PLAYLIST_DEBUG playlist #\(number) testTitle=\(playlist.title?.hasPrefix(titlePrefix) == true) "
                    + "editable=\(playlist.isEditable) readOnly=\(playlist.readOnlyReason ?? "no") "
                    + "zoneCursor=\(playlist.hasChangeCursor) items=\(playlist.items.count) "
                    + "problems=\(playlist.items.filter { $0.problem != nil }.count)"
            )
        }
    }

    private static func testTitle(_ title: String?) throws -> String {
        guard let title, title.hasPrefix(titlePrefix) else { throw DebugRouteError.titleMustStartWithZZTest }
        return title
    }

    /// Edits only touch playlists this route created.
    @MainActor
    private static func requireTestPlaylist(_ zone: String, service: CloudPlaylistService) throws {
        let playlist = service.playlists.first { $0.zoneName == zone }
        guard playlist?.title?.hasPrefix(titlePrefix) == true else { throw DebugRouteError.notATestPlaylist }
    }

    private enum DebugRouteError: Error {
        case titleMustStartWithZZTest
        case notATestPlaylist
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? CKError { return "CKError \(error.code.rawValue)" }
        return String(describing: error)
    }
}
#endif
