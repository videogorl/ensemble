#if DEBUG
import CloudKit
import EnsembleCloud
import Foundation

/// `ensemble://debug/cloud-playlists?action=…` drives `CloudPlaylistStore` against the
/// Development CloudKit environment before any UI exists. Commands run one at a time
/// in the order received and log counts and outcomes, never titles or record names,
/// with the `CLOUD_PLAYLIST_DEBUG` prefix. Zone and record names are in the local files.
///
/// - `state`: the account, index and every saved playlist
/// - `fetch`, `account`, `resolve`
/// - `create&title=`, `seed&title=&count=` (create, then add `count` sample songs)
/// - `rename&zone=&title=`, `add&zone=&count=`, `remove&zone=&item=<record name>`
/// - `delete&zone=`, `finish&zone=`, `discard&zone=`
///
/// Titles must start with "ZZ Test", and only playlists titled that way can be edited
/// or deleted. Nothing runs while the main iCloud Sync switch is off.
public enum CloudPlaylistDebugRoute {
    @MainActor private static var store: CloudPlaylistStore?
    @MainActor private static var accountObserver: NSObjectProtocol?
    @MainActor private static var tail: Task<Void, Never>?
    private static let titlePrefix = "ZZ Test"

    private enum Action: String {
        case state, account, fetch, create, seed, rename, add, remove, delete, resolve, finish, discard
    }

    /// Returns true when the URL is this route.
    @MainActor
    public static func handle(_ url: URL, cloudSync: CloudSyncService, syncSettings: SyncSettingsManager) -> Bool {
        guard url.scheme == "ensemble", url.host == "debug", url.path == "/cloud-playlists" else { return false }
        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { $1 }
        )
        guard let action = Action(rawValue: query["action"] ?? "state") else {
            EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG invalidAction")
            return true
        }
        EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG accepted action=\(action.rawValue)")
        let environment = ProcessInfo.processInfo.environment
        guard cloudSync.isCloudKitEnabled,
              !(environment["ENSEMBLE_AUTOMATION_MODE"] == "1" && environment["ENSEMBLE_AUTOMATION_CLOUDKIT_UNREACHABLE"] == "1")
        else {
            EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG action=\(action.rawValue) skipped: CloudKit is disabled or set unreachable")
            return true
        }
        let store = store ?? makeStore(syncSettings: syncSettings)
        let previous = tail
        tail = Task {
            await previous?.value
            guard syncSettings.isMasterSyncEnabled else {
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG action=\(action.rawValue) skipped: iCloud Sync is off")
                return
            }
            do {
                try await run(action, query: query, store: store)
            } catch {
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG action=\(action.rawValue) refused or failed: \(describe(error))")
            }
        }
        return true
    }

    @MainActor
    private static func makeStore(syncSettings: SyncSettingsManager) -> CloudPlaylistStore {
        let store = CloudPlaylistStore(container: CKContainer(identifier: "iCloud.com.videogorl.ensemble"))
        accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { _ in
            store.accountDidChange { await syncSettings.isMasterSyncEnabled }
        }
        self.store = store
        return store
    }

    private static func run(_ action: Action, query: [String: String], store: CloudPlaylistStore) async throws {
        let zone = query["zone"] ?? ""
        // Refuse a non-playlist zone before anything, including the account check, is sent.
        if [.rename, .add, .remove, .delete, .finish, .discard].contains(action) {
            try CloudPlaylistStore.requirePlaylistZone(zone)
        }
        let visible = try await store.checkAccount()
        switch action {
        case .state:
            break
        case .account:
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG account visible=\(visible)")
        case .fetch:
            let summary = try await store.fetch()
            EnsembleLogger.info(
                "CLOUD_PLAYLIST_DEBUG fetch pages=\(summary.databasePages) zonesListed=\(summary.zonesListed) "
                    + "zonesRead=\(summary.zonesRead) records=\(summary.recordsRead) "
                    + "deletions=\(summary.deletionsRead) stuck=\(summary.stuckZones)"
            )
        case .create, .seed:
            let title = try testTitle(query["title"])
            // A lost create must be resolved first; creating again would use new IDs.
            let resolved = try await store.resolveCreates()
            logResolutions(resolved)
            let created = try await store.create(title: title)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG created a playlist")
            if action == .seed {
                try await add(count: Int(query["count"] ?? "") ?? 3, to: created, store: store)
            }
        case .rename:
            try await requireTestPlaylist(zone, store: store)
            try await store.rename(zone: zone, title: testTitle(query["title"]))
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG renamed a playlist")
        case .add:
            try await requireTestPlaylist(zone, store: store)
            try await add(count: Int(query["count"] ?? "") ?? 1, to: zone, store: store)
        case .remove:
            try await requireTestPlaylist(zone, store: store)
            let removed = try await store.remove([query["item"] ?? ""], from: zone)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG removed count=\(removed.count)")
        case .delete:
            try await requireTestPlaylist(zone, store: store)
            try await store.delete(zone: zone)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG deleted a playlist")
        case .resolve:
            let outcomes = try await store.resolveCreates()
            logResolutions(outcomes)
        case .finish:
            try await store.finishCreate(zone: zone)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG finished a create")
        case .discard:
            try await store.discardCreate(zone: zone)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG discarded a create")
        }
        await logState(store)
    }

    private static func add(count: Int, to zone: String, store: CloudPlaylistStore) async throws {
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
        let result = try await store.add(items, to: zone)
        EnsembleLogger.info(
            "CLOUD_PLAYLIST_DEBUG added saved=\(result.saved.count) failed=\(result.failed) "
                + "deletedElsewhere=\(result.deletedElsewhere) unknown=\(result.unknown)"
        )
    }

    private static func logResolutions(_ outcomes: [String: CloudPlaylistCreateOutcome]) {
        let values = outcomes.values
        EnsembleLogger.info(
            "CLOUD_PLAYLIST_DEBUG resolved succeeded=\(values.count { $0 == .succeeded }) "
                + "deleted=\(values.count { $0 == .deleted }) finish=\(values.count { $0 == .canFinish }) "
                + "uncertain=\(values.count { $0 == .uncertain })"
        )
    }

    private static func logState(_ store: CloudPlaylistStore) async {
        let index = await store.indexDescription()
        EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG index \(index)")
        let playlists = await store.playlists().playlists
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
    private static func requireTestPlaylist(_ zone: String, store: CloudPlaylistStore) async throws {
        let playlist = await store.playlists().playlists.first { $0.zoneName == zone }
        guard playlist?.title?.hasPrefix(titlePrefix) == true else { throw DebugRouteError.notATestPlaylist }
    }

    private enum DebugRouteError: Error {
        case titleMustStartWithZZTest
        case notATestPlaylist
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case CloudPlaylistStoreError.notAPlaylistZone: return "notAPlaylistZone"
        case CloudPlaylistStoreError.accountChanged: return "accountChanged"
        case CloudPlaylistStoreError.accountNotSettled: return "accountNotSettled"
        case CloudPlaylistStoreError.notEditable: return "notEditable"
        case CloudPlaylistStoreError.playlistMissing: return "playlistMissing"
        case CloudPlaylistStoreError.unresolvedCreate: return "unresolvedCreate"
        case CloudPlaylistStoreError.createNotFinishable: return "createNotFinishable"
        case CloudPlaylistStoreError.unexpectedResponse: return "unexpectedResponse"
        case DebugRouteError.titleMustStartWithZZTest: return "titleMustStartWithZZTest"
        case DebugRouteError.notATestPlaylist: return "notATestPlaylist"
        case let error as CKError: return "CKError \(error.code.rawValue)"
        default: return "error \((error as NSError).code)"
        }
    }
}
#endif
