#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public enum EnsembleKVSKey {
    public static let accentColor = "ensemble.sync.accentColor"
    public static let nowPlayingActions = "ensemble.sync.nowPlayingActions"
    public static let nowPlayingBackdrop = "ensemble.sync.nowPlayingBackdrop"
    public static let swipeLayout = "ensemble.sync.swipeLayout"
    public static let pins = "ensemble.sync.pins"
    public static let libraryFlags = "ensemble.sync.libraryFlags"
    public static let mergingPreferences = "ensemble.sync.mergingPreferences"
}

public struct EnsembleSourceInventory: Codable, Equatable, Sendable {
    public static let recordName = "ensemble.sync.sourceInventory"
    public let version: Int
    public private(set) var accounts: [Account]

    public enum Provider: String, Codable, Sendable { case plex, appleMusic }

    public struct Library: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case music }

        public static let fallbackTitle = "Music Library"
        public let libraryID: String
        public var title: String
        public let kind: Kind
        public var updatedAt: TimeInterval

        public init(libraryID: String, title: String, updatedAt: TimeInterval = 0) {
            self.libraryID = libraryID
            self.title = title
            kind = .music
            self.updatedAt = updatedAt
        }

        fileprivate func merging(_ other: Self) -> Self {
            EnsembleSourceInventory.labelRank(title, fallback: Self.fallbackTitle, at: updatedAt)
                > EnsembleSourceInventory.labelRank(other.title, fallback: Self.fallbackTitle, at: other.updatedAt)
                ? self : other
        }
    }

    public struct Server: Codable, Equatable, Sendable {
        public static let fallbackName = "Plex Server"
        public let serverID: String
        public var name: String
        public var libraries: [Library]
        public var updatedAt: TimeInterval
        public var afterRemoval: TimeInterval?

        public init(
            serverID: String, name: String, libraries: [Library], updatedAt: TimeInterval = 0,
            afterRemoval: TimeInterval? = nil
        ) {
            self.serverID = serverID
            self.name = name
            self.libraries = libraries.sorted { $0.libraryID < $1.libraryID }
            self.updatedAt = updatedAt
            self.afterRemoval = afterRemoval
        }

        fileprivate func merging(_ other: Self) -> Self {
            if afterRemoval != other.afterRemoval {
                return (afterRemoval ?? -.infinity) > (other.afterRemoval ?? -.infinity) ? self : other
            }
            let localRank = EnsembleSourceInventory.labelRank(name, fallback: Self.fallbackName, at: updatedAt)
            let remoteRank = EnsembleSourceInventory.labelRank(
                other.name, fallback: Self.fallbackName, at: other.updatedAt)
            var winner = localRank > remoteRank ? self : other
            winner.libraries = EnsembleSourceInventory.merge(libraries, other.libraries, keyedBy: \.libraryID) {
                $0.merging($1)
            }
            return winner
        }
    }

    public struct Account: Codable, Equatable, Sendable {
        public static let plexFallbackName = "Plex Account"

        public let provider: Provider
        public let accountID: String
        public var displayName: String
        public var servers: [Server]
        public var addedAt: TimeInterval
        public var updatedAt: TimeInterval
        public var removedAt: TimeInterval?

        public var isRemoved: Bool { removedAt.map { $0 >= addedAt } ?? false }

        public init(
            provider: Provider, accountID: String, displayName: String, servers: [Server] = [],
            addedAt: TimeInterval = 0, updatedAt: TimeInterval = 0, removedAt: TimeInterval? = nil
        ) {
            self.provider = provider
            self.accountID = accountID
            self.displayName = displayName
            self.servers = servers.sorted { $0.serverID < $1.serverID }
            self.addedAt = addedAt
            self.updatedAt = updatedAt
            self.removedAt = removedAt
        }

        public var inventoryKey: String { "\(provider.rawValue):\(accountID)" }

        fileprivate func merging(_ other: Self) -> Self {
            let localRank = EnsembleSourceInventory.labelRank(
                displayName, fallback: Self.plexFallbackName, at: updatedAt)
            let remoteRank = EnsembleSourceInventory.labelRank(
                other.displayName, fallback: Self.plexFallbackName, at: other.updatedAt)
            var winner = localRank > remoteRank ? self : other
            winner.addedAt = max(addedAt, other.addedAt)
            winner.removedAt = [removedAt, other.removedAt].compactMap { $0 }.max()
            winner.servers =
                winner.isRemoved
                ? []
                : EnsembleSourceInventory.merge(
                    servers, other.servers, keyedBy: \.serverID
                ) { $0.merging($1) }.filter { $0.afterRemoval == winner.removedAt }
            return winner
        }

        fileprivate func observing(_ observation: Self, previous: Self?, at date: TimeInterval) -> Self {
            guard !isRemoved else { return self }
            var updated = self
            if observation.displayName != Self.plexFallbackName, observation.displayName != displayName,
                displayName == Self.plexFallbackName
                    || previous.map({ $0.displayName != observation.displayName }) == true
            {
                updated.displayName = observation.displayName
                updated.updatedAt = max(date, updatedAt)
            }
            let previousServerIDs = Set(previous?.servers.map(\.serverID) ?? [])
            var observedServers = observation.servers
            if removedAt != nil {
                let knownServerIDs = Set(servers.map(\.serverID))
                observedServers = observedServers.filter {
                    knownServerIDs.contains($0.serverID)
                        || (previous != nil && !previousServerIDs.contains($0.serverID))
                }
            }
            for index in observedServers.indices { observedServers[index].afterRemoval = removedAt }
            updated.servers = EnsembleSourceInventory.merge(servers, observedServers, keyedBy: \.serverID) { old, new in
                var observed = old
                let previousServer = previous?.servers.first { $0.serverID == new.serverID }
                if new.name != Server.fallbackName, new.name != old.name,
                    old.name == Server.fallbackName || previousServer.map({ $0.name != new.name }) == true
                {
                    observed.name = new.name
                    observed.updatedAt = max(date, old.updatedAt)
                }
                observed.libraries = EnsembleSourceInventory.merge(old.libraries, new.libraries, keyedBy: \.libraryID) {
                    old, new in
                    let previousLibrary = previousServer?.libraries.first { $0.libraryID == new.libraryID }
                    guard new.title != Library.fallbackTitle, new.title != old.title,
                        old.title == Library.fallbackTitle || previousLibrary.map({ $0.title != new.title }) == true
                    else { return old }
                    return new
                }
                return observed
            }
            return updated
        }
    }

    public func applying(_ edits: [Account]) -> Self {
        edits.reduce(self) { inventory, edit in
            let current = inventory.accounts.first { $0.inventoryKey == edit.inventoryKey }
            let floor = max(current?.addedAt ?? 0, current?.removedAt ?? 0)
            let stamp = max(edit.removedAt ?? edit.addedAt, floor.nextUp)
            var applied = edit
            if edit.isRemoved {
                applied.removedAt = stamp
            } else {
                applied.addedAt = stamp
                applied.removedAt = current?.removedAt
                for index in applied.servers.indices {
                    applied.servers[index].afterRemoval = applied.removedAt
                    applied.servers[index].updatedAt = stamp
                    for library in applied.servers[index].libraries.indices {
                        applied.servers[index].libraries[library].updatedAt = stamp
                    }
                }
            }
            applied.updatedAt = stamp
            return inventory.merged(with: Self(accounts: [applied]))
        }
    }

    private static func labelRank(_ label: String, fallback: String, at date: TimeInterval) -> (
        Int, TimeInterval, String
    ) {
        (label == fallback ? 0 : 1, date, label)
    }

    public init(accounts: [Account] = []) {
        version = 1
        self.accounts = accounts.sorted { $0.inventoryKey < $1.inventoryKey }
    }

    public static func decoded(from payload: String) -> Self? {
        guard let inventory = try? JSONDecoder().decode(Self.self, from: Data(payload.utf8)),
            inventory.version == 1
        else { return nil }
        return inventory
    }

    public func payload() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }

    public func merged(with server: Self) -> Self {
        Self(accounts: Self.merge(accounts, server.accounts, keyedBy: \.inventoryKey) { $0.merging($1) })
    }

    public func observing(_ observations: [Account], previous: [Account] = [], at date: TimeInterval) -> Self {
        let stamped = observations.map { account in
            var account = account
            account.updatedAt = date
            for index in account.servers.indices {
                account.servers[index].updatedAt = date
                for library in account.servers[index].libraries.indices {
                    account.servers[index].libraries[library].updatedAt = date
                }
            }
            return account
        }
        return Self(
            accounts: Self.merge(accounts, stamped, keyedBy: \.inventoryKey) { old, new in
                old.observing(new, previous: previous.first { $0.inventoryKey == new.inventoryKey }, at: date)
            })
    }

    private static func merge<Entry>(
        _ local: [Entry], _ remote: [Entry], keyedBy key: KeyPath<Entry, String>,
        conflict: (Entry, Entry) -> Entry
    ) -> [Entry] {
        let entries = Dictionary((local + remote).map { ($0[keyPath: key], $0) }, uniquingKeysWith: conflict)
        return entries.keys.sorted().compactMap { entries[$0] }
    }
}

public struct EnsembleMergingPreferences: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var mergeArtists: Bool
    public var mergeAlbums: Bool
    public var mergeTracks: Bool
    public var mergePlaylists: Bool
    public var preferredSourceKeys: [String]

    public init(
        isEnabled: Bool = true,
        mergeArtists: Bool = true,
        mergeAlbums: Bool = false,
        mergeTracks: Bool = false,
        mergePlaylists: Bool = true,
        preferredSourceKeys: [String] = []
    ) {
        self.isEnabled = isEnabled
        self.mergeArtists = mergeArtists
        self.mergeAlbums = mergeAlbums
        self.mergeTracks = mergeTracks
        self.mergePlaylists = mergePlaylists
        self.preferredSourceKeys = Self.uniqueSourceKeys(preferredSourceKeys)
    }

    public static let `default` = EnsembleMergingPreferences()

    public func rank(for sourceKey: String?) -> Int {
        guard let sourceKey else { return Int.max }
        if let exact = preferredSourceKeys.firstIndex(of: sourceKey) { return exact }
        guard let scope = EnsembleSourceScope(sourceKey: sourceKey) else { return Int.max }
        return preferredSourceKeys.firstIndex {
            guard let preferred = EnsembleSourceScope(sourceKey: $0),
                preferred.sharesServer(with: scope)
            else { return false }
            return scope.libraryID == nil || preferred.libraryID == nil
        } ?? Int.max
    }

    public func ordered<Value>(
        _ values: [Value],
        sourceKey: (Value) -> String?
    ) -> [Value] {
        let ranked = values.enumerated().map { item -> (offset: Int, value: Value, rank: Int) in
            (item.offset, item.element, rank(for: sourceKey(item.element)))
        }
        return ranked.sorted { lhs, rhs in
            lhs.rank == rhs.rank ? lhs.offset < rhs.offset : lhs.rank < rhs.rank
        }.map(\.value)
    }

    public mutating func replaceVisibleSourceOrder(_ sourceKeys: [String]) {
        let reordered = Self.uniqueSourceKeys(sourceKeys)
        let visible = Set(reordered)
        var iterator = reordered.makeIterator()
        var result = preferredSourceKeys.map { visible.contains($0) ? iterator.next()! : $0 }
        result.append(contentsOf: iterator)
        preferredSourceKeys = Self.uniqueSourceKeys(result)
    }

    private static func uniqueSourceKeys(_ sourceKeys: [String]) -> [String] {
        var seen = Set<String>()
        return sourceKeys.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

public enum EnsembleMergeIdentity {
    public static func albumOrdered<Value>(
        _ values: [Value],
        preferences: EnsembleMergingPreferences,
        discNumber: (Value) -> Int?,
        trackNumber: (Value) -> Int?,
        sourceKey: (Value) -> String?
    ) -> [Value] {
        values.enumerated().sorted { lhs, rhs in
            let lhsDisc = discNumber(lhs.element).flatMap { $0 > 0 ? $0 : nil } ?? 1
            let rhsDisc = discNumber(rhs.element).flatMap { $0 > 0 ? $0 : nil } ?? 1
            if lhsDisc != rhsDisc { return lhsDisc < rhsDisc }

            let lhsTrack = trackNumber(lhs.element).flatMap { $0 > 0 ? $0 : nil } ?? Int.max
            let rhsTrack = trackNumber(rhs.element).flatMap { $0 > 0 ? $0 : nil } ?? Int.max
            if lhsTrack != rhsTrack { return lhsTrack < rhsTrack }

            let lhsRank = preferences.rank(for: sourceKey(lhs.element))
            let rhsRank = preferences.rank(for: sourceKey(rhs.element))
            return lhsRank == rhsRank ? lhs.offset < rhs.offset : lhsRank < rhsRank
        }.map(\.element)
    }

    public static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(value.utf8.count)
        var needsSpace = false
        for byte in value.utf8 {
            guard byte < 128 else { return normalizedUnicode(value) }
            if byte == UInt8(ascii: " ") || (9...13).contains(byte) {
                needsSpace = !bytes.isEmpty
                continue
            }
            if byte == UInt8(ascii: "I"), EnsembleText.usesTurkicCasing {
                return normalizedUnicode(value)
            }
            if needsSpace {
                bytes.append(UInt8(ascii: " "))
                needsSpace = false
            }
            bytes.append((UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte)
        }
        return bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self)
    }

    private static func normalizedUnicode(_ value: String) -> String? {
        let normalized =
            EnsembleText.fold(
                value, turkic: EnsembleText.usesTurkicCasing, straightenQuotes: true
            )
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !normalized.isEmpty else { return nil }
        return normalized.unicodeScalars.contains { $0.properties.changesWhenLowercased }
            ? normalized.lowercased() : normalized
    }

    public static func normalizedArtist(_ value: String?) -> String? {
        guard let name = normalized(value) else { return nil }
        let scalars = name.unicodeScalars
        guard scalars.contains(where: { $0 == "•" || $0 == "·" }) else { return name }
        var result = String.UnicodeScalarView()
        result.reserveCapacity(name.utf8.count)
        for index in scalars.indices {
            let scalar = scalars[index]
            let next = scalars.index(after: index)
            if (scalar == "•" || scalar == "·"), index != scalars.startIndex, next != scalars.endIndex,
                EnsembleText.isArtistLetterOrNumber(scalars[scalars.index(before: index)]),
                EnsembleText.isArtistLetterOrNumber(scalars[next])
            {
                result.append("-")
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }

    public static func albumFamily(
        title: String,
        artist: String?,
        year: Int?
    ) -> String? {
        guard let title = normalized(title),
              let artist = normalized(artist),
              let year else { return nil }
        return [title, artist, String(year)].joined(separator: "|")
    }

    public static func track(
        title: String,
        artist: String?,
        album: String?,
        trackNumber: Int?,
        discNumber: Int?,
        duration: TimeInterval
    ) -> String? {
        guard let title = normalized(title),
            let artist = normalized(artist),
            let album = normalized(album),
            let trackNumber,
            trackNumber > 0,
            let discNumber,
            discNumber > 0,
            let seconds = EnsembleText.roundedSeconds(duration)
        else { return nil }
        return [
            title,
            artist,
            album,
            String(discNumber),
            String(trackNumber),
            String(seconds)
        ].joined(separator: "|")
    }

    public static func collapsed<Value>(
        _ values: [Value],
        preferences: EnsembleMergingPreferences,
        identity: (Value) -> String?,
        sourceKey: (Value) -> String?
    ) -> [Value] {
        var result: [Value] = []
        var indexByIdentity: [String: Int] = [:]

        for value in values {
            guard let key = identity(value) else {
                result.append(value)
                continue
            }
            guard let index = indexByIdentity[key] else {
                indexByIdentity[key] = result.count
                result.append(value)
                continue
            }
            if preferences.rank(for: sourceKey(value)) < preferences.rank(for: sourceKey(result[index])) {
                result[index] = value
            }
        }
        return result
    }

    public static func grouped<Value>(
        _ values: [Value],
        preferences: EnsembleMergingPreferences,
        identity: (Value) -> String?,
        sourceKey: (Value) -> String?
    ) -> [[Value]] {
        var groups: [[Value]] = []
        var indexByIdentity: [String: Int] = [:]

        for value in values {
            guard let key = identity(value) else {
                groups.append([value])
                continue
            }
            if let index = indexByIdentity[key] {
                groups[index].append(value)
            } else {
                indexByIdentity[key] = groups.count
                groups.append([value])
            }
        }
        return groups.map { preferences.ordered($0, sourceKey: sourceKey) }
    }
}

public struct EnsembleLibraryFlagEntry: Codable, Equatable, Sendable {
    public let key: String
    public let isEnabled: Bool
    public let updatedAt: TimeInterval?

    public init(key: String, isEnabled: Bool, updatedAt: TimeInterval? = nil) {
        self.key = key
        self.isEnabled = isEnabled
        self.updatedAt = updatedAt
    }
}

public enum EnsembleLibraryFlagPolicy {
    public static func decodedEntries(from data: Data) -> [String: EnsembleLibraryFlagEntry]? {
        if let entries = try? JSONDecoder().decode([EnsembleLibraryFlagEntry].self, from: data) {
            return entries.reduce(into: [:]) { result, entry in
                guard let existing = result[entry.key] else {
                    result[entry.key] = entry
                    return
                }
                result[entry.key] = preferred(existing, entry)
            }
        }
        guard let flags = try? JSONDecoder().decode([String: Bool].self, from: data) else {
            return nil
        }
        return flags.reduce(into: [:]) { result, element in
            result[element.key] = EnsembleLibraryFlagEntry(
                key: element.key,
                isEnabled: element.value
            )
        }
    }

    public static func merged(
        local: [String: EnsembleLibraryFlagEntry],
        remote: [String: EnsembleLibraryFlagEntry]
    ) -> [String: EnsembleLibraryFlagEntry] {
        remote.reduce(into: local) { result, element in
            if let existing = result[element.key] {
                result[element.key] = preferred(existing, element.value)
            } else {
                result[element.key] = element.value
            }
        }
    }

    public static func preferred(
        _ lhs: EnsembleLibraryFlagEntry,
        _ rhs: EnsembleLibraryFlagEntry
    ) -> EnsembleLibraryFlagEntry {
        switch (lhs.updatedAt, rhs.updatedAt) {
        case let (.some(lhsDate), .some(rhsDate)) where lhsDate != rhsDate:
            return lhsDate > rhsDate ? lhs : rhs
        case (.some, nil):
            return lhs
        case (nil, .some):
            return rhs
        default:
            // Legacy entries have no timestamp. A fixed tie-break keeps every client convergent.
            if lhs.isEnabled != rhs.isEnabled {
                return lhs.isEnabled ? lhs : rhs
            }
            return rhs
        }
    }
}

public struct SharedPlaylistPersonalEntry: Codable, Equatable, Sendable {
    public let rating: Int
    public let ratedAt: Date?
    public let lastPlayed: Date?

    public init(rating: Int = 0, ratedAt: Date? = nil, lastPlayed: Date? = nil) {
        self.rating = rating
        self.ratedAt = ratedAt
        self.lastPlayed = lastPlayed
    }

    public func merged(with other: Self) -> Self {
        let rated = (ratedAt ?? .distantPast, rating) >= (other.ratedAt ?? .distantPast, other.rating) ? self : other
        let plays = [lastPlayed, other.lastPlayed].compactMap { $0 }
        return Self(rating: rated.rating, ratedAt: Self.known(rated.ratedAt), lastPlayed: Self.known(plays.max()))
    }

    private static func known(_ date: Date?) -> Date? {
        date == .distantPast ? nil : date
    }

    public static func merged(_ lhs: [String: Self], _ rhs: [String: Self]) -> [String: Self] {
        lhs.merging(rhs) { $0.merged(with: $1) }
    }

    public static func decoded(from payload: String) -> [String: Self]? {
        try? JSONDecoder().decode([String: Self].self, from: Data(payload.utf8))
    }

    public static func payload(_ entries: [String: Self]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(entries)).map { String(decoding: $0, as: UTF8.self) }
    }
}

public struct EnsembleSourceScope: Equatable, Sendable {
    public let provider: String
    public let accountID: String
    public let serverID: String
    public let libraryID: String?

    public init?(sourceKey: String?) {
        guard let sourceKey else { return nil }
        let components = sourceKey.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (3 ... 4).contains(components.count),
              components.allSatisfy({ !$0.isEmpty }) else { return nil }
        provider = components[0]
        accountID = components[1]
        serverID = components[2]
        libraryID = components.count == 4 ? components[3] : nil
    }

    public func sharesServer(with other: EnsembleSourceScope) -> Bool {
        provider == other.provider && accountID == other.accountID && serverID == other.serverID
    }

    public var serverSourceKey: String {
        "\(provider):\(accountID):\(serverID)"
    }

    public static func isCompatible(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = EnsembleSourceScope(sourceKey: lhs),
              let rhs = EnsembleSourceScope(sourceKey: rhs) else { return false }
        return lhs.sharesServer(with: rhs)
    }
}
