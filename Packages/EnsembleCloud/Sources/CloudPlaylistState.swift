import Foundation
import os

struct CloudPlaylistFile: Codable, Equatable {
    struct Root: Codable, Equatable {
        /// Nil for a correctly typed newer schema.
        var value: CloudPlaylistRoot?
    }

    let zoneName: String
    /// Nil for a private playlist, so stage 1 files decode as they were written.
    let owner: String?
    /// The zone's share as of the last read. Nil for an unshared or not yet read zone.
    var share: CloudPlaylistShareInfo?
    var root: Root?
    var items: [String: CloudPlaylistItem] = [:]
    var cover: String?
    /// The latest modification date iCloud gave for the playlist record or one of its songs.
    var modifiedAt: Date?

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
            id: id, title: root.value?.title, itemCount: items.count, isNewerSchema: root.value == nil, share: share,
            createdAt: createdAt, summary: root.value?.summary, cover: cover,
            // A file saved before `modifiedAt` was kept falls back to the newest song, then to the creation.
            modifiedAt: ([modifiedAt, createdAt] + items.values.map(\.addedAt)).compactMap { $0 }.max(),
            duration: TimeInterval(items.values.reduce(0) { $0 + ($1.durationMs ?? 0) }) / 1000
        )
    }

    mutating func apply(_ decoded: CloudPlaylistDecoded?, name: String) {
        if name == CloudPlaylistRecord.rootName {
            switch decoded {
            case let .root(value): root = Root(value: value)
            case .unreadable(.newer): root = Root()
            default: root = nil
            }
            if root?.value == nil { cover = nil }
        } else if CloudPlaylistRecord.isItemName(name) {
            if case let .item(item) = decoded { items[name] = item }
            else { items[name] = nil }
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

    var databaseToken: Data?
    /// Keyed by `CloudPlaylistID.key`.
    var zones: [String: Zone] = [:]
    var work: [String: Work] = [:]
    /// Only in the shared database's index: its push subscription is saved.
    var subscriptionSaved: Bool?

    mutating func invalidate(_ id: CloudPlaylistID) {
        zones[id.key]?.token = nil
        if work[id.key] == nil { work[id.key] = .fetch }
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
