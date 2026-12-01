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
/// - `fetch`, `account`
/// - `create&title=`, `seed&title=&count=` (create, then add `count` sample songs)
/// - `rename&zone=&title=`, `add&zone=&count=`, `remove&zone=&item=<record name>`
/// - `delete&zone=`
///
/// Titles must start with "ZZ Test", and only playlists titled that way can be edited
/// or deleted. Nothing runs while the main iCloud Sync switch is off.
public enum CloudPlaylistDebugRoute {
    @MainActor private static var store: CloudPlaylistStore?
    @MainActor private static var accountObserver: NSObjectProtocol?
    @MainActor private static var tail: Task<Void, Never>?
    private static let titlePrefix = "ZZ Test"

    private enum Action: String {
        case state, account, fetch, create, seed, rename, add, remove, delete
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
        let container = CKContainer(identifier: "iCloud.com.videogorl.ensemble")
        let shouldProbe: @Sendable () async -> Bool = { await syncSettings.isMasterSyncEnabled }
        let session = ProcessInfo.processInfo.environment["ENSEMBLE_CLOUD_PLAYLIST_DEBUG_SESSION"].flatMap(UUID.init(uuidString:))
        let store = if let session {
            CloudPlaylistStore(container: container, debugSession: session, shouldProbeAccount: shouldProbe)
        } else {
            CloudPlaylistStore(container: container, shouldProbeAccount: shouldProbe)
        }
        accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { _ in
            store.accountDidChange()
        }
        self.store = store
        return store
    }

    private static func run(_ action: Action, query: [String: String], store: CloudPlaylistStore) async throws {
        var zone = query["zone"] ?? ""
        if [.rename, .add, .remove, .delete].contains(action) { try CloudPlaylistStore.requirePlaylistZone(zone) }
        let visible = try await store.checkAccount()
        let generation = await store.summaries().generation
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
            switch try await store.create(title: title, generation: generation) {
            case let .saved(created):
                zone = created
                EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG created a playlist")
                if action == .seed {
                    try await add(count: Int(query["count"] ?? "") ?? 3, zone: zone, generation: generation, store: store)
                }
            case .rejected:
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG create rejected")
            case .unknown:
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG create unknown")
            }
        case .rename:
            try await requireTestPlaylist(zone, generation: generation, store: store)
            try await store.rename(zone: zone, title: testTitle(query["title"]), generation: generation)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG renamed a playlist")
        case .add:
            try await requireTestPlaylist(zone, generation: generation, store: store)
            try await add(count: Int(query["count"] ?? "") ?? 1, zone: zone, generation: generation, store: store)
        case .remove:
            try await requireTestPlaylist(zone, generation: generation, store: store)
            let result = try await store.remove([query["item"] ?? ""], from: zone, generation: generation)
            EnsembleLogger.info(
                "CLOUD_PLAYLIST_DEBUG removed count=\(result.removed.count) failed=\(result.failed) unknown=\(result.unknown)"
            )
        case .delete:
            try await requireTestPlaylist(zone, generation: generation, store: store)
            try await store.delete(zone: zone, generation: generation)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG deleted a playlist")
        }
        await logState(zone: zone, store: store)
    }

    private static func add(count: Int, zone: String, generation: Int, store: CloudPlaylistStore) async throws {
        let items = (1...max(1, min(count, 500))).map { number in
            CloudPlaylistItem(
                addedAt: Date(), title: "\(titlePrefix) Song \(number)", artist: "\(titlePrefix) Artist",
                album: "\(titlePrefix) Album", trackNumber: number, discNumber: 1, durationMs: Int64(180_000 + number)
            )
        }
        let result = try await store.add(items, to: zone, generation: generation)
        EnsembleLogger.info(
            "CLOUD_PLAYLIST_DEBUG added saved=\(result.saved.count) failed=\(result.failed) "
                + "deletedElsewhere=\(result.deletedElsewhere) unknown=\(result.unknown)"
        )
    }

    private static func logState(zone: String, store: CloudPlaylistStore) async {
        let read = await store.summaries()
        if !zone.isEmpty, let detail = await store.playlist(zone: zone).value {
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG detail zoneCursor=\(detail.hasChangeCursor) items=\(detail.items.count)")
        }
        EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG playlists count=\(read.value.count)")
    }

    private static func testTitle(_ title: String?) throws -> String {
        guard let title, title.hasPrefix(titlePrefix) else { throw DebugRouteError.titleMustStartWithZZTest }
        return title
    }

    /// Edits only touch playlists this route created.
    private static func requireTestPlaylist(_ zone: String, generation: Int, store: CloudPlaylistStore) async throws {
        let read = await store.playlist(zone: zone)
        guard read.generation == generation else { throw CloudPlaylistStoreError.accountChanged }
        guard read.value?.summary.title?.hasPrefix(titlePrefix) == true else { throw DebugRouteError.notATestPlaylist }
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
        case CloudPlaylistStoreError.unexpectedResponse: return "unexpectedResponse"
        case DebugRouteError.titleMustStartWithZZTest: return "titleMustStartWithZZTest"
        case DebugRouteError.notATestPlaylist: return "notATestPlaylist"
        case let error as CKError: return "CKError \(error.code.rawValue)"
        default: return "error \((error as NSError).code)"
        }
    }
}
#endif
