#if DEBUG
import CloudKit
import EnsembleCloud
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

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
/// - `delete&zone=` (owner only)
/// - `share&zone=` (owner only: saves the playlist's share and puts its link on the pasteboard, never in a log)
/// - `accept&url=<share link>` (joins the playlist the link names, programmatically, without the system UI)
/// - `leave&zone=&owner=` (participant only)
///
/// Every action that names a playlist takes `owner=<owner's user record name>` beside `zone=` for one
/// another person shared with this account; without it the playlist is this account's own.
///
/// With `ENSEMBLE_AUTOMATION_MODE=1` and `ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY=1`, an in-memory
/// cloud with two users (`user-a` first, then `user-b`) replaces CloudKit and these actions seed it
/// (the main iCloud Sync switch must still be on, e.g. launch argument `-<defaults key> YES`):
/// - `memoryseed&user=user-a|user-b&title=&songs=&count=` (add a playlist titled `title` with `count`
///   songs named "<songs> Song n" (default `title`), then fetch; any title, as nothing here is real data)
/// - `memoryhold&on=1|0` (hold or release the account probe and feeds; use `probe=0` for feeds only)
/// - `memoryuser&user=user-a|user-b` (switch the signed-in user like an iCloud account change)
/// - `memoryuser&signedout=1` (report sign-out while keeping the last confirmed local copy)
/// - `memoryremove&title=&delay=3&user=` (after `delay` seconds, remove the first song of the playlist titled `title`,
///   as another device would, so an open page's rows shift under it; `user=` removes it as that person, who
///   may be the owner or a participant, instead of as this account)
/// - `memoryadd&title=&user=&songs=&count=` (add `count` songs to the playlist titled `title` as `user`)
/// - `memoryshare&title=&with=user-b&permission=edit|view` (share this user's playlist; `with` joins at once)
/// - `memoryunshare&title=&with=&user=` (remove `with`, or every participant when omitted; also a stop-sharing;
///   `user=` is the owner acting while another account stays signed in, the current user by default)
///
/// The memory actions that change what another person did (`memoryshare`, `memoryunshare`, `memoryadd`,
/// `memoryremove&user=`) then fetch, standing in for the push a device would get.
///
/// Titles of the live actions must start with "ZZ Test" (the memory ones take any title), and only playlists titled that way can be edited
/// or deleted. Nothing runs while the main iCloud Sync switch is off.
public enum CloudPlaylistDebugRoute {
    @MainActor private static var tail: Task<Void, Never>?
    private static let titlePrefix = "ZZ Test"

    private enum Action: String {
        case state, account, fetch, watch, create, seed, rename, add, remove, delete, share, accept, leave
        case memoryseed, memoryuser, memoryhold, memoryremove, memoryshare, memoryunshare, memoryadd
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
        var id = try playlistID(query)
        if [.rename, .add, .remove, .delete, .share, .leave].contains(action), id == nil { throw CloudPlaylistStoreError.notAPlaylistZone }
        if [.create, .seed, .rename, .add, .remove, .delete, .share, .accept, .leave].contains(action), service.generation == nil {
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
            let title = try memoryTitle(query["title"])
            if let delay = Double(query["delay"] ?? ""), delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            if let user = query["user"] {
                try await service.memoryCloud?.removeFirstSong(user: user, from: title)
                await service.refresh(.push)
                EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory removed as another user")
                break
            }
            guard let summary = service.playlists.first(where: { $0.title == title }),
                  let detail = await service.playlist(id: summary.id),
                  let first = detail.snapshot.items.first else { throw DebugRouteError.notATestPlaylist }
            id = summary.id
            let result = try await service.remove([first.recordName], from: summary.id, generation: detail.generation)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory removed count=\(result.removed.count)")
        case .memoryadd:
            let title = try memoryTitle(query["title"])
            try await service.memoryCloud?.add(
                user: query["user"] ?? CloudPlaylistService.memoryUsers[0], to: title,
                items: sampleItems(prefix: query["songs"] ?? title, count: Int(query["count"] ?? "") ?? 1)
            )
            await service.refresh(.push)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory added")
        case .memoryshare:
            let title = try memoryTitle(query["title"])
            let access: CloudPlaylistAccess = query["permission"] == "view" ? .view : .edit
            await service.memoryCloud?.share(title: title, with: query["with"] ?? "", access: access)
            await service.refresh(.push)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory shared access=\(access.rawValue)")
        case .memoryunshare:
            await service.memoryCloud?.unshare(title: try memoryTitle(query["title"]), with: query["with"], as: query["user"])
            await service.refresh(.push)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory unshared")
        case .memoryuser:
            let user = query["signedout"] == "1" ? nil : query["user"] ?? CloudPlaylistService.memoryUsers[0]
            await service.switchMemoryCloudUser(user)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory user switched")
        case .create, .seed:
            let title = try testTitle(query["title"])
            guard let generation = service.generation else { throw CloudPlaylistStoreError.accountNotSettled }
            switch try await service.create(title: title, generation: generation) {
            case let .saved(created):
                id = created
                EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG created a playlist")
                if action == .seed {
                    try await add(count: Int(query["count"] ?? "") ?? 3, id: created, generation: generation, service: service)
                }
            case .rejected:
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG create rejected")
            case .unknown:
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG create unknown")
            }
        case .rename:
            let generation = try await requireTestPlaylist(id, service: service)
            let summary = service.playlists.first { $0.id == id }?.summary ?? ""
            try await service.editDetails(
                id: id!, PlaylistDetailsEdit(title: testTitle(query["title"]), summary: summary),
                generation: generation
            )
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG renamed a playlist")
        case .add:
            let generation = try await requireTestPlaylist(id, service: service)
            try await add(count: Int(query["count"] ?? "") ?? 1, id: id!, generation: generation, service: service)
        case .remove:
            let generation = try await requireTestPlaylist(id, service: service)
            let result = try await service.remove([query["item"] ?? ""], from: id!, generation: generation)
            EnsembleLogger.info(
                "CLOUD_PLAYLIST_DEBUG removed count=\(result.removed.count) failed=\(result.failed) unknown=\(result.unknown)"
            )
        case .delete:
            let generation = try await requireTestPlaylist(id, service: service)
            try await service.delete(id: id!, generation: generation)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG deleted a playlist")
        case .share:
            let generation = try await requireTestPlaylist(id, service: service)
            let share = try await service.prepareShare(id!, thumbnail: .keep, generation: generation)
            guard let link = share.url else { throw CloudPlaylistStoreError.unexpectedResponse }
            copyToPasteboard(link.absoluteString)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG share link copied to the pasteboard")
        case .accept:
            guard let url = query["url"].flatMap(URL.init(string:)) else {
                throw CloudPlaylistStoreError.notAPlaylistZone
            }
            switch try await service.acceptForDebug(url: url, titlePrefix: titlePrefix) {
            case let .joined(joined, generation), let .alreadyOwner(joined, generation):
                guard service.isCurrent(generation: generation) else { throw CloudPlaylistStoreError.accountChanged }
                id = joined
                EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG accepted a share")
            case let outcome:
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG accept outcome=\(outcome.logName)")
            }
        case .leave:
            let generation = try await requireTestPlaylist(id, service: service)
            try await service.leave(id!, generation: generation)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG left a playlist")
        }
        await logState(id: id, service: service)
    }

    @MainActor
    private static func add(count: Int, id: CloudPlaylistID, generation: Int, service: CloudPlaylistService) async throws {
        let result = try await service.add(sampleItems(prefix: titlePrefix, count: count), to: id, generation: generation)
        EnsembleLogger.info(
            "CLOUD_PLAYLIST_DEBUG added saved=\(result.saved.count) failed=\(result.failed) "
                + "deletedElsewhere=\(result.deletedElsewhere) unknown=\(result.unknown)"
        )
    }

    /// `count` songs named "<prefix> Song n".
    static func sampleItems(prefix: String, count: Int) -> [CloudPlaylistItem] {
        (1...max(1, min(count, 500))).map {
            CloudPlaylistItem(addedAt: Date(), title: "\(prefix) Song \($0)", artist: "\(prefix) Artist", album: "\(prefix) Album",
                              trackNumber: $0, discNumber: 1, durationMs: Int64(180_000 + $0))
        }
    }

    /// The playlist `zone=` and `owner=` name; nil when neither is given.
    private static func playlistID(_ query: [String: String]) throws -> CloudPlaylistID? {
        guard let zone = query["zone"], !zone.isEmpty else { return nil }
        guard let uuid = CloudPlaylistRecord.playlistID(ofZone: zone) else { throw CloudPlaylistStoreError.notAPlaylistZone }
        return CloudPlaylistID(uuid: uuid, owner: query["owner"].flatMap { $0.isEmpty ? nil : $0 })
    }

    private static func copyToPasteboard(_ text: String) {
        #if os(tvOS)
        EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG share link: there is no pasteboard on this platform")
        #elseif canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    @MainActor
    private static func logState(id: CloudPlaylistID?, service: CloudPlaylistService) async {
        if let id, let detail = await service.playlist(id: id) {
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG detail items=\(detail.snapshot.items.count)")
        }
        EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG playlists count=\(service.playlists.count)")
    }

    /// The memory cloud holds no real data, so any title will do.
    private static func memoryTitle(_ title: String?) throws -> String {
        guard let title, !title.isEmpty else { throw DebugRouteError.titleMustStartWithZZTest }
        return title
    }

    private static func testTitle(_ title: String?) throws -> String {
        guard let title, title.hasPrefix(titlePrefix) else { throw DebugRouteError.titleMustStartWithZZTest }
        return title
    }

    /// Edits only touch playlists this route created.
    @MainActor
    private static func requireTestPlaylist(_ id: CloudPlaylistID?, service: CloudPlaylistService) async throws -> Int {
        guard let id, let detail = await service.playlist(id: id),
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
        case CloudPlaylistStoreError.viewOnly: return "viewOnly"
        case CloudPlaylistStoreError.playlistMissing: return "playlistMissing"
        case CloudPlaylistStoreError.unexpectedResponse: return "unexpectedResponse"
        case CloudPlaylistServiceError.syncOff: return "syncOff"
        case CloudPlaylistServiceError.cloudUnavailable: return "cloudUnavailable"
        case CloudPlaylistServiceError.signedOut: return "signedOut"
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
        await memoryCloud.seed(user: user, title: title, items: CloudPlaylistDebugRoute.sampleItems(prefix: songPrefix, count: count))
        await refresh(.debug)
    }

    /// Joins the playlist a share link names, as the spike did: fetch the metadata, then accept. Only a
    /// share whose title starts with `titlePrefix` is joined, so a real person's playlist never is.
    func acceptForDebug(url: URL, titlePrefix: String) async throws -> CloudPlaylistJoinOutcome {
        let container = CKContainer(identifier: Self.containerIdentifier)
        let metadata = try await container.shareMetadata(for: url)
        guard metadata.share[CKShare.SystemFieldKey.title].flatMap({ $0 as? String })?.hasPrefix(titlePrefix) == true else {
            throw CloudPlaylistStoreError.notEditable
        }
        return await join(metadata)
    }

    /// Switches or signs out the memory account and sends an account-change event.
    func switchMemoryCloudUser(_ user: String?) async {
        await memoryCloud?.switchUser(user)
    }
}
#endif
