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
/// - `fetch`, `account`
/// - `watch&on=1|0` (a list screen is visible; the Mac then fetches every 60 s while active)
/// - `create&title=`, `seed&title=&count=` (create, then add `count` sample songs)
/// - `rename&zone=&title=`, `add&zone=&count=`, `remove&zone=&item=<record name>`
/// - `delete&zone=`
///
/// With `ENSEMBLE_AUTOMATION_MODE=1` and `ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY=1`, an in-memory
/// cloud with two users (`user-a` first, then `user-b`) replaces CloudKit and these actions seed it
/// (the main iCloud Sync switch must still be on, e.g. launch argument `-<defaults key> YES`):
/// - `memoryseed&user=user-a|user-b&title=&songs=&count=` (add a playlist titled `title` with `count`
///   songs named "<songs> Song n" (default `title`), then fetch; any title, as nothing here is real data)
/// - `memoryhold&on=1|0` (hold or release the account probe and feeds; use `probe=0` for feeds only)
/// - `memoryuser&user=user-a|user-b` (switch the signed-in user like an iCloud account change)
/// - `memoryuser&signedout=1` (report sign-out while keeping the last confirmed local copy)
/// - `memoryremove&title=&delay=3` (after `delay` seconds, remove the first song of the playlist titled `title`,
///   as another device would, so an open page's rows shift under it)
///
/// Titles must start with "ZZ Test", and only playlists titled that way can be edited
/// or deleted. Nothing runs while the main iCloud Sync switch is off.
public enum CloudPlaylistDebugRoute {
    @MainActor private static var tail: Task<Void, Never>?
    private static let titlePrefix = "ZZ Test"

    private enum Action: String {
        case state, account, fetch, watch, create, seed, rename, add, remove, delete, memoryseed, memoryuser, memoryhold, memoryremove
    }

    /// Returns true when the URL is this route.
    @MainActor
    public static func handle(_ url: URL, service: CloudPlaylistService) -> Bool {
        guard url.scheme == "ensemble", url.host == "debug", url.path == "/cloud-playlists" else { return false }
        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { $1 }
        )
        guard let action = Action(rawValue: query["action"] ?? "state") else {
            EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG invalidAction")
            return true
        }
        guard !action.rawValue.hasPrefix("memory") || service.memoryCloud != nil else {
            EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG action=\(action.rawValue) requires the memory transport")
            return true
        }
        EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG accepted action=\(action.rawValue)")
        guard service.availability == .available else {
            EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG action=\(action.rawValue) skipped: iCloud Sync is off, CloudKit is disabled or set unreachable")
            return true
        }
        // Releasing a hold must work while a command in the queue is waiting on it.
        if action == .memoryhold {
            let on = query["on"] != "0"
            let includingAccount = query["probe"] != "0"
            Task {
                await service.memoryCloud?.setHeld(on, includingAccount: includingAccount)
                EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory feeds held=\(on) account held=\(on && includingAccount)")
            }
            return true
        }
        let previous = tail
        tail = Task {
            await previous?.value
            do {
                try await run(action, query: query, service: service)
            } catch {
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG action=\(action.rawValue) refused or failed: \(describe(error))")
            }
        }
        return true
    }

    @MainActor
    private static func run(_ action: Action, query: [String: String], service: CloudPlaylistService) async throws {
        var zone = query["zone"] ?? ""
        if [.rename, .add, .remove, .delete].contains(action) { try CloudPlaylistStore.requirePlaylistZone(zone) }
        if [.create, .seed, .rename, .add, .remove, .delete].contains(action), service.generation == nil {
            await service.refresh(.debug)
        }
        switch action {
        case .state:
            break
        case .account:
            await service.refresh(.debug)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG account visible=\(service.generation != nil)")
        case .fetch:
            await service.refresh(.debug)
        case .watch:
            service.setSurface(.list, visible: query["on"] != "0")
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG list surface visible=\(query["on"] != "0")")
        case .memoryseed:
            let title = query["title"] ?? ""
            guard !title.isEmpty else { throw DebugRouteError.titleMustStartWithZZTest }
            await service.seedMemoryCloud(
                user: query["user"] ?? CloudPlaylistService.memoryUsers[0], title: title,
                songPrefix: query["songs"] ?? title, count: Int(query["count"] ?? "") ?? 3
            )
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory seeded")
        case .memoryhold:
            break
        case .memoryremove:
            let title = try testTitle(query["title"])
            if let delay = Double(query["delay"] ?? ""), delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            guard let summary = service.playlists.first(where: { $0.title == title }),
                  let detail = await service.playlist(zone: summary.zoneName),
                  let first = detail.snapshot.items.first else { throw DebugRouteError.notATestPlaylist }
            zone = summary.zoneName
            let result = try await service.remove([first.recordName], from: zone, generation: detail.generation)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory removed count=\(result.removed.count)")
        case .memoryuser:
            let user = query["signedout"] == "1" ? nil : query["user"] ?? CloudPlaylistService.memoryUsers[0]
            await service.switchMemoryCloudUser(user)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory user switched")
        case .create, .seed:
            let title = try testTitle(query["title"])
            guard let generation = service.generation else { throw CloudPlaylistStoreError.accountNotSettled }
            switch try await service.create(title: title, generation: generation) {
            case let .saved(created):
                zone = created
                EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG created a playlist")
                if action == .seed {
                    try await add(count: Int(query["count"] ?? "") ?? 3, zone: zone, generation: generation, service: service)
                }
            case .rejected:
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG create rejected")
            case .unknown:
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG create unknown")
            }
        case .rename:
            let generation = try await requireTestPlaylist(zone, service: service)
            try await service.rename(zone: zone, title: testTitle(query["title"]), generation: generation)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG renamed a playlist")
        case .add:
            let generation = try await requireTestPlaylist(zone, service: service)
            try await add(count: Int(query["count"] ?? "") ?? 1, zone: zone, generation: generation, service: service)
        case .remove:
            let generation = try await requireTestPlaylist(zone, service: service)
            let result = try await service.remove([query["item"] ?? ""], from: zone, generation: generation)
            EnsembleLogger.info(
                "CLOUD_PLAYLIST_DEBUG removed count=\(result.removed.count) failed=\(result.failed) unknown=\(result.unknown)"
            )
        case .delete:
            let generation = try await requireTestPlaylist(zone, service: service)
            try await service.delete(zone: zone, generation: generation)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG deleted a playlist")
        }
        await logState(zone: zone, service: service)
    }

    @MainActor
    private static func add(count: Int, zone: String, generation: Int, service: CloudPlaylistService) async throws {
        let items = (1...max(1, min(count, 500))).map { number in
            CloudPlaylistItem(
                addedAt: Date(), title: "\(titlePrefix) Song \(number)", artist: "\(titlePrefix) Artist",
                album: "\(titlePrefix) Album", trackNumber: number, discNumber: 1, durationMs: Int64(180_000 + number)
            )
        }
        let result = try await service.add(items, to: zone, generation: generation)
        EnsembleLogger.info(
            "CLOUD_PLAYLIST_DEBUG added saved=\(result.saved.count) failed=\(result.failed) "
                + "deletedElsewhere=\(result.deletedElsewhere) unknown=\(result.unknown)"
        )
    }

    @MainActor
    private static func logState(zone: String, service: CloudPlaylistService) async {
        if !zone.isEmpty, let detail = await service.playlist(zone: zone) {
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG detail items=\(detail.snapshot.items.count)")
        }
        EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG playlists count=\(service.playlists.count)")
    }

    private static func testTitle(_ title: String?) throws -> String {
        guard let title, title.hasPrefix(titlePrefix) else { throw DebugRouteError.titleMustStartWithZZTest }
        return title
    }

    /// Edits only touch playlists this route created.
    @MainActor
    private static func requireTestPlaylist(_ zone: String, service: CloudPlaylistService) async throws -> Int {
        guard let detail = await service.playlist(zone: zone),
              detail.snapshot.summary.title?.hasPrefix(titlePrefix) == true else {
            throw DebugRouteError.notATestPlaylist
        }
        return detail.generation
    }

    private enum DebugRouteError: Error {
        case titleMustStartWithZZTest
        case notATestPlaylist
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case CloudPlaylistStoreError.syncUnavailable: return "syncUnavailable"
        case CloudPlaylistStoreError.notAPlaylistZone: return "notAPlaylistZone"
        case CloudPlaylistStoreError.accountChanged: return "accountChanged"
        case CloudPlaylistStoreError.accountNotSettled: return "accountNotSettled"
        case CloudPlaylistStoreError.notEditable: return "notEditable"
        case CloudPlaylistStoreError.playlistMissing: return "playlistMissing"
        case CloudPlaylistStoreError.unexpectedResponse: return "unexpectedResponse"
        case CloudPlaylistServiceError.syncUnavailable: return "syncUnavailable"
        case CloudPlaylistServiceError.couldNotConfirm: return "couldNotConfirm"
        case DebugRouteError.titleMustStartWithZZTest: return "titleMustStartWithZZTest"
        case DebugRouteError.notATestPlaylist: return "notATestPlaylist"
        case let error as CKError: return "CKError \(error.code.rawValue)"
        default: return "error \((error as NSError).code)"
        }
    }
}

extension CloudPlaylistService {
    static let memoryUsers = ["user-a", "user-b"]

    /// Adds a playlist of `count` songs named "<songPrefix> Song n" to a memory-cloud user, then fetches.
    func seedMemoryCloud(user: String, title: String, songPrefix: String, count: Int) async {
        guard let memoryCloud else { return }
        let items = (1...max(1, min(count, 500))).map {
            CloudPlaylistItem(addedAt: Date(), title: "\(songPrefix) Song \($0)", artist: "\(songPrefix) Artist", album: "\(songPrefix) Album",
                              trackNumber: $0, discNumber: 1, durationMs: Int64(180_000 + $0))
        }
        await memoryCloud.seed(user: user, title: title, items: items)
        await refresh(.debug)
    }

    /// Switches or signs out the memory account and sends an account-change event.
    func switchMemoryCloudUser(_ user: String?) async {
        await memoryCloud?.switchUser(user)
    }
}
#endif
