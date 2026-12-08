import Foundation
import os

struct CloudPlaylistFile: Codable, Equatable {
    struct Root: Codable, Equatable {
        var value: CloudPlaylistRoot?
        var isNewerSchema: Bool?

        var isEditable: Bool { value != nil && isNewerSchema != true }
    }

    let zoneName: String
    /// Nil for a private playlist, so stage 1 files decode as they were written.
    let owner: String?
    /// The zone's share as of the last read. Nil for an unshared or not yet read zone.
    var share: CloudPlaylistShareInfo?
    var root: Root?
    var items: [String: CloudPlaylistItem] = [:]
    var cover: String?
    var coverRemovedSinceShare: Bool?
    /// The latest modification date iCloud gave for the playlist record or one of its songs.
    var modifiedAt: Date?
    var unreadable: Set<String>?

    init(_ id: CloudPlaylistID) {
        zoneName = id.zoneName
        owner = id.owner
    }

    var id: CloudPlaylistID? {
        CloudPlaylistRecord.playlistID(ofZone: zoneName).map { CloudPlaylistID(uuid: $0, owner: owner) }
    }

    var summary: CloudPlaylistSummary? {
        guard let id, let root else { return nil }
        let createdAt = root.value?.createdAt
        return CloudPlaylistSummary(
            id: id, title: root.value?.title, itemCount: items.count, isNewerSchema: !root.isEditable, share: share,
            createdAt: createdAt, summary: root.value?.summary, cover: cover,
            // A file saved before `modifiedAt` was kept falls back to the newest song, then to the creation.
            modifiedAt: ([modifiedAt, createdAt] + items.values.map(\.addedAt)).compactMap { $0 }.max(),
            duration: TimeInterval(items.values.reduce(0) { $0 + ($1.durationMs ?? 0) }) / 1000
        )
    }

    var unreadableItems: [String] {
        (unreadable ?? []).filter { CloudPlaylistRecord.isItemName($0) && items[$0] == nil }.sorted()
    }

    mutating func apply(_ decoded: CloudPlaylistDecoded?, name: String) {
        let isRoot = name == CloudPlaylistRecord.rootName
        guard isRoot || CloudPlaylistRecord.isItemName(name) else { return }
        switch decoded {
        case let .root(value)? where isRoot:
            root = Root(value: value)
        case let .item(item)? where !isRoot:
            items[name] = item
        case nil:
            if isRoot {
                root = nil
                cover = nil
            } else {
                items[name] = nil
            }
        case .unreadable(.newer)? where isRoot:
            root = Root(value: root?.value, isNewerSchema: true)
            unreadable = (unreadable ?? []).union([name])
            return
        default:
            unreadable = (unreadable ?? []).union([name])
            return
        }
        unreadable?.remove(name)
        if unreadable?.isEmpty == true { unreadable = nil }
    }

    mutating func keepOnly(_ names: Set<String>) {
        items = items.filter { names.contains($0.key) }
        unreadable = unreadable?.filter(names.contains)
        if unreadable?.isEmpty == true { unreadable = nil }
        if !names.contains(CloudPlaylistRecord.rootName) {
            root = nil
            cover = nil
        }
    }
}

struct CloudPlaylistIndex: Codable, Equatable {
    struct Zone: Codable, Equatable {
        var summary: CloudPlaylistSummary
        var token: Data?
    }

    enum Work: String, Codable {
        case fetch, delete
    }

    static let currentFormat = 1
    var format: Int? = Self.currentFormat
    var databaseToken: Data?
    /// Keyed by `CloudPlaylistID.key`.
    var zones: [String: Zone] = [:]
    var work: [String: Work] = [:]
    /// Only in the shared database's index: its push subscription is saved.
    var subscriptionSaved: Bool?
    var removed: Set<String>?

    mutating func invalidate(_ id: CloudPlaylistID) {
        zones[id.key]?.token = nil
        if work[id.key] == nil { work[id.key] = .fetch }
    }

    mutating func replayIfOlderFormat() {
        guard format != Self.currentFormat else { return }
        for id in zones.keys.compactMap(CloudPlaylistID.init(key:)) { invalidate(id) }
        format = Self.currentFormat
    }

    mutating func setZone(_ zone: Zone?, for id: CloudPlaylistID) {
        zones[id.key] = zone
        if zone == nil {
            removed = (removed ?? []).union([id.key])
        } else {
            removed?.remove(id.key)
            if removed?.isEmpty == true { removed = nil }
        }
    }

    /// Every playlist this index knows of, with a cache or queued work.
    var ids: Set<CloudPlaylistID> {
        Set(zones.keys.compactMap(CloudPlaylistID.init(key:)) + work.keys.compactMap(CloudPlaylistID.init(key:)))
    }
}

struct CloudPlaylistAccount: Codable, Equatable {
    var userRecordName: String?
    var checkPending = false
    var isSignedOut = false

    var visibleFolder: String? { checkPending ? nil : userRecordName }
}

/// Visibility is synchronous. Account-file I/O is ordered separately from publication.
final class CloudPlaylistAccountGate: Sendable {
    struct Ticket: Sendable {
        let generation: Int
        let folder: String?
        let isSignedOut: Bool
    }

    private let state: OSAllocatedUnfairLock<(generation: Int, account: CloudPlaylistAccount)>
    private let disk = NSLock()
    private let files: CloudPlaylistFiles
    private let events: AsyncStream<CloudPlaylistAccountEvent>.Continuation

    init(files: CloudPlaylistFiles, events: AsyncStream<CloudPlaylistAccountEvent>.Continuation) {
        self.files = files
        self.events = events
        state = OSAllocatedUnfairLock(initialState: (0, files.loadAccount() ?? CloudPlaylistAccount()))
    }

    deinit { events.finish() }

    func hide() -> Int {
        state.withLock {
            $0.generation += 1
            $0.account.checkPending = true
            events.yield(.hidden(generation: $0.generation))
            return $0.generation
        }
    }

    func ticket() -> Ticket {
        state.withLock { Ticket(generation: $0.generation, folder: $0.account.visibleFolder,
                                isSignedOut: $0.account.isSignedOut) }
    }

    func isCurrent(_ generation: Int) -> Bool {
        state.withLock { $0.generation == generation }
    }

    func savePending(_ generation: Int) throws {
        try disk.withLock {
            let account = try current(generation)
            if account.checkPending {
                do { try files.saveAccount(account) }
                catch {
                    // An offline relaunch must not restore the previously visible account.
                    try? files.removeAccount()
                    throw error
                }
            }
        }
    }

    /// A nil user with signedOut false means the probe could not determine the account.
    func settle(user: String?, signedOut: Bool, generation: Int) throws -> Bool {
        try disk.withLock {
            let previous = try current(generation)
            guard user != nil || signedOut else { return previous.visibleFolder != nil }
            let next = CloudPlaylistAccount(userRecordName: user ?? previous.userRecordName, isSignedOut: signedOut)
            guard next != previous else { return next.visibleFolder != nil }
            do { try files.saveAccount(next) }
            catch {
                state.withLock {
                    // A pending check already hid the rows. Another hidden event would queue the same probe again.
                    if $0.generation == generation, !$0.account.checkPending {
                        $0.generation += 1
                        $0.account.checkPending = true
                        events.yield(.hidden(generation: $0.generation))
                    }
                }
                try? files.removeAccount()
                throw error
            }
            return try state.withLock {
                guard $0.generation == generation else { throw CloudPlaylistStoreError.accountChanged }
                $0.generation += 1
                $0.account = next
                events.yield(.settled(generation: $0.generation))
                return next.visibleFolder != nil
            }
        }
    }

    private func current(_ generation: Int) throws -> CloudPlaylistAccount {
        try state.withLock {
            guard $0.generation == generation else { throw CloudPlaylistStoreError.accountChanged }
            return $0.account
        }
    }
}
