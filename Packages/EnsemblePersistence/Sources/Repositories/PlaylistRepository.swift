import CoreData
import Foundation

/// Playlist actions resolved by the source for one concrete playlist.
public struct PlaylistActionCapabilities: Sendable, Equatable, Codable {
    public let canAddItems: Bool
    public let canRename: Bool
    public let canReorder: Bool
    public let canDelete: Bool
    public let unavailableReason: String?

    public init(
        canAddItems: Bool,
        canRename: Bool,
        canReorder: Bool,
        canDelete: Bool,
        unavailableReason: String? = nil
    ) {
        self.canAddItems = canAddItems
        self.canRename = canRename
        self.canReorder = canReorder
        self.canDelete = canDelete
        self.unavailableReason = unavailableReason
    }
}

/// Complete playlist header input with optional source-resolved action capabilities.
public struct PlaylistUpsertInput: Sendable, Equatable {
    public let ratingKey: String
    public let key: String
    public let title: String
    public let summary: String?
    public let compositePath: String?
    public let isSmart: Bool
    public let duration: Int?
    public let trackCount: Int?
    public let dateAdded: Date?
    public let dateModified: Date?
    public let lastPlayed: Date?
    public let lastRatedAt: Date?
    public let rating: Int?
    public let actionCapabilities: PlaylistActionCapabilities?

    public init(
        ratingKey: String,
        key: String,
        title: String,
        summary: String?,
        compositePath: String?,
        isSmart: Bool,
        duration: Int?,
        trackCount: Int?,
        dateAdded: Date?,
        dateModified: Date?,
        lastPlayed: Date?,
        lastRatedAt: Date? = nil,
        rating: Int? = nil,
        actionCapabilities: PlaylistActionCapabilities? = nil
    ) {
        self.ratingKey = ratingKey
        self.key = key
        self.title = title
        self.summary = summary
        self.compositePath = compositePath
        self.isSmart = isSmart
        self.duration = duration
        self.trackCount = trackCount
        self.dateAdded = dateAdded
        self.dateModified = dateModified
        self.lastPlayed = lastPlayed
        self.lastRatedAt = lastRatedAt
        self.rating = rating
        self.actionCapabilities = actionCapabilities
    }
}

/// A stored playlist header, and whether it holds any membership rows, for sync change detection.
public struct PlaylistSyncState: Sendable, Equatable {
    public let key: String
    public let title: String
    public let summary: String?
    public let compositePath: String?
    public let isSmart: Bool
    public let duration: Int
    public let trackCount: Int
    public let dateAdded: Date?
    public let dateModified: Date?
    public let lastPlayed: Date?
    public let lastRatedAt: Date?
    public let rating: Int
    public let actionCapabilities: PlaylistActionCapabilities?
    public let hasMemberships: Bool

    public init(
        key: String,
        title: String,
        summary: String?,
        compositePath: String?,
        isSmart: Bool,
        duration: Int,
        trackCount: Int,
        dateAdded: Date?,
        dateModified: Date?,
        lastPlayed: Date?,
        lastRatedAt: Date? = nil,
        rating: Int = 0,
        actionCapabilities: PlaylistActionCapabilities?,
        hasMemberships: Bool
    ) {
        self.key = key
        self.title = title
        self.summary = summary
        self.compositePath = compositePath
        self.isSmart = isSmart
        self.duration = duration
        self.trackCount = trackCount
        self.dateAdded = dateAdded
        self.dateModified = dateModified
        self.lastPlayed = lastPlayed
        self.lastRatedAt = lastRatedAt
        self.rating = rating
        self.actionCapabilities = actionCapabilities
        self.hasMemberships = hasMemberships
    }

    /// Compares a header input using the repository's merge semantics. With `ignoringArtworkSignature`, an
    /// artwork URL that differs only by its `X-Amz-*` signature counts as equal.
    public func headerMatches(_ input: PlaylistUpsertInput, ignoringArtworkSignature: Bool = false) -> Bool {
        key == input.key &&
            title == input.title &&
            summary == input.summary &&
            (ignoringArtworkSignature
                ? ArtworkPathIdentity.of(compositePath) == ArtworkPathIdentity.of(input.compositePath)
                : compositePath == input.compositePath) &&
            isSmart == input.isSmart &&
            duration == (input.duration ?? 0) &&
            trackCount == (input.trackCount ?? 0) &&
            !(dateAdded == nil && input.dateAdded != nil) &&
            dateModified == input.dateModified &&
            lastPlayed == input.lastPlayed &&
            lastRatedAt == input.lastRatedAt &&
            rating == (input.rating ?? 0) &&
            (input.actionCapabilities == nil || actionCapabilities == input.actionCapabilities)
    }
}

extension PlaylistSyncState {
    /// Names of the fields `headerMatches` finds different, for diagnostics, each with `old→new` only
    /// when the field is not user content (dates, counts, flags). Mirrors `headerMatches`; keep them in step.
    public func headerDifferences(from input: PlaylistUpsertInput) -> [String] {
        func date(_ value: Date?) -> String { value?.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) ?? "nil" }
        func shown<T>(_ name: String, _ old: T, _ new: T, _ text: (T) -> String) -> String { "\(name):\(text(old))→\(text(new))" }
        var names: [String] = []
        if key != input.key { names.append("key") }
        if title != input.title { names.append("title") }
        if summary != input.summary { names.append("summary") }
        if compositePath != input.compositePath {
            names.append(ArtworkPathIdentity.of(compositePath) == ArtworkPathIdentity.of(input.compositePath) ? "compositePath(signature)" : "compositePath")
        }
        if isSmart != input.isSmart { names.append(shown("isSmart", isSmart, input.isSmart) { "\($0)" }) }
        if duration != (input.duration ?? 0) { names.append(shown("duration", duration, input.duration ?? 0) { "\($0)" }) }
        if trackCount != (input.trackCount ?? 0) { names.append(shown("trackCount", trackCount, input.trackCount ?? 0) { "\($0)" }) }
        if dateAdded == nil && input.dateAdded != nil { names.append(shown("dateAdded", dateAdded, input.dateAdded, date)) }
        if dateModified != input.dateModified { names.append(shown("dateModified", dateModified, input.dateModified, date)) }
        if lastPlayed != input.lastPlayed { names.append(shown("lastPlayed", lastPlayed, input.lastPlayed, date)) }
        if lastRatedAt != input.lastRatedAt { names.append(shown("lastRatedAt", lastRatedAt, input.lastRatedAt, date)) }
        if rating != (input.rating ?? 0) { names.append(shown("rating", rating, input.rating ?? 0) { "\($0)" }) }
        if input.actionCapabilities != nil, actionCapabilities != input.actionCapabilities { names.append("actionCapabilities") }
        return names
    }
}

/// Server playlist membership retained even when its library track is not cached.
public struct PlaylistTrackSnapshot: Sendable, Equatable {
    public let ratingKey: String
    public let playlistItemID: String?
    public let key: String
    public let title: String
    public let artistName: String?
    public let albumName: String?
    public let duration: TimeInterval
    public let thumbPath: String?
    public let librarySectionID: String?
    public let sourceCompositeKey: String?

    public init(
        ratingKey: String,
        playlistItemID: String? = nil,
        key: String = "",
        title: String = "",
        artistName: String? = nil,
        albumName: String? = nil,
        duration: TimeInterval = 0,
        thumbPath: String? = nil,
        librarySectionID: String? = nil,
        sourceCompositeKey: String? = nil
    ) {
        self.ratingKey = ratingKey
        self.playlistItemID = playlistItemID
        self.key = key
        self.title = title
        self.artistName = artistName
        self.albumName = albumName
        self.duration = duration
        self.thumbPath = thumbPath
        self.librarySectionID = librarySectionID
        self.sourceCompositeKey = sourceCompositeKey
    }
}

public protocol PlaylistRepositoryProtocol: Sendable {
    func fetchPlaylists() async throws -> [CDPlaylist]
    func fetchPlaylists(sourceCompositeKey: String?) async throws -> [CDPlaylist]
    func fetchPlaylists(sourceCompositeKeys: Set<String>) async throws -> [CDPlaylist]
    func countPlaylists(sourceCompositeKeys: Set<String>?) async throws -> Int
    @MainActor func fetchPlaylistTitle(ratingKey: String, sourceCompositeKey: String) throws -> String?
    /// Fetches one source-scoped playlist with memberships for detail and body operations.
    func fetchPlaylist(ratingKey: String, sourceCompositeKey: String?) async throws -> CDPlaylist?
    /// Fetches one playlist's metadata without loading track memberships.
    func fetchPlaylistHeader(ratingKey: String, sourceCompositeKey: String?) async throws -> CDPlaylist?
    /// Fetches source-scoped playlist metadata without loading track memberships.
    func fetchPlaylistHeaders(forReferences references: [SourceScopedArtworkReference]) async throws -> [String: CDPlaylist]
    /// Fetches source-scoped playlists with track memberships for detail and body operations.
    func fetchPlaylistBodies(forReferences references: [SourceScopedArtworkReference]) async throws -> [String: CDPlaylist]
    func fetchPlaylistCompositePaths(forReferences references: [SourceScopedArtworkReference]) async throws -> [String: String]
    func searchPlaylists<Value: Sendable>(query: String, map: @escaping @Sendable ([CDPlaylist]) -> [Value]) async throws -> [Value]
    func findPlaylistsByTitle(_ title: String, sourceCompositeKeys: Set<String>?) async throws -> [CDPlaylist]
    func upsertPlaylist(
        ratingKey: String,
        key: String,
        title: String,
        summary: String?,
        compositePath: String?,
        isSmart: Bool,
        duration: Int?,
        trackCount: Int?,
        dateAdded: Date?,
        dateModified: Date?,
        lastPlayed: Date?,
        sourceCompositeKey: String?
    ) async throws -> CDPlaylist
    func upsertPlaylist(_ input: PlaylistUpsertInput, sourceCompositeKey: String?) async throws -> CDPlaylist
    /// Renames the cached playlist. `dateModified` stays the server's value: only a server read changes it.
    func updatePlaylistTitle(
        ratingKey: String,
        sourceCompositeKey: String?,
        title: String
    ) async throws
    func setPlaylistTracks(_ trackRatingKeys: [String], forPlaylist playlistRatingKey: String, sourceCompositeKey: String?) async throws
    func setPlaylistTrackSnapshots(_ snapshots: [PlaylistTrackSnapshot], forPlaylist playlistRatingKey: String, sourceCompositeKey: String?) async throws
    func deletePlaylists(sourceCompositeKey: String) async throws
    /// Deletes one playlist of one source. Returns whether a row was removed.
    @discardableResult
    func deletePlaylist(ratingKey: String, sourceCompositeKey: String) async throws -> Bool
    func removeOrphanedPlaylists(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int

    /// Every stored header of a source, for sync change detection. Reads no membership rows.
    func fetchPlaylistSyncStates(forSource sourceKey: String) async throws -> [String: PlaylistSyncState]

    /// Returns and clears artwork invalidations accumulated during playlist upserts.
    func drainArtworkInvalidationInfo() -> [ArtworkInvalidationInfo]

    /// Discards pending artwork invalidations owned by a removed source.
    func discardArtworkInvalidations(forSourceCompositeKey sourceCompositeKey: String)
}

public extension PlaylistRepositoryProtocol {
    @MainActor func fetchPlaylistTitle(ratingKey: String, sourceCompositeKey: String) throws -> String? { nil }

    func fetchPlaylists(sourceCompositeKeys: Set<String>) async throws -> [CDPlaylist] {
        guard !sourceCompositeKeys.isEmpty else { return [] }
        return try await fetchPlaylists().filter {
            guard let sourceCompositeKey = $0.sourceCompositeKey else { return false }
            return sourceCompositeKeys.contains(sourceCompositeKey)
        }
    }

    func upsertPlaylist(_ input: PlaylistUpsertInput, sourceCompositeKey: String?) async throws -> CDPlaylist {
        try await upsertPlaylist(
            ratingKey: input.ratingKey,
            key: input.key,
            title: input.title,
            summary: input.summary,
            compositePath: input.compositePath,
            isSmart: input.isSmart,
            duration: input.duration,
            trackCount: input.trackCount,
            dateAdded: input.dateAdded,
            dateModified: input.dateModified,
            lastPlayed: input.lastPlayed,
            sourceCompositeKey: sourceCompositeKey
        )
    }

    func setPlaylistTrackSnapshots(
        _ snapshots: [PlaylistTrackSnapshot],
        forPlaylist playlistRatingKey: String,
        sourceCompositeKey: String?
    ) async throws {
        try await setPlaylistTracks(
            snapshots.map(\.ratingKey),
            forPlaylist: playlistRatingKey,
            sourceCompositeKey: sourceCompositeKey
        )
    }

    func updatePlaylistTitle(
        ratingKey: String,
        sourceCompositeKey: String?,
        title: String
    ) async throws {
        guard let playlist = try await fetchPlaylist(
            ratingKey: ratingKey,
            sourceCompositeKey: sourceCompositeKey
        ) else { return }
        _ = try await upsertPlaylist(
            ratingKey: ratingKey,
            key: playlist.key,
            title: title,
            summary: playlist.summary,
            compositePath: playlist.compositePath,
            isSmart: playlist.isSmart,
            duration: Int(playlist.duration),
            trackCount: Int(playlist.trackCount),
            dateAdded: playlist.dateAdded,
            dateModified: playlist.dateModified,
            lastPlayed: playlist.lastPlayed,
            sourceCompositeKey: sourceCompositeKey
        )
    }

    func countPlaylists(sourceCompositeKeys: Set<String>?) async throws -> Int {
        let playlists = try await fetchPlaylists()
        guard let sourceCompositeKeys else { return playlists.count }
        guard !sourceCompositeKeys.isEmpty else { return 0 }
        return playlists.filter {
            guard let sourceCompositeKey = $0.sourceCompositeKey else { return false }
            return sourceCompositeKeys.contains(sourceCompositeKey)
        }.count
    }

    func fetchPlaylistHeader(ratingKey: String, sourceCompositeKey: String?) async throws -> CDPlaylist? {
        guard let sourceCompositeKey else { return nil }
        let reference = SourceScopedArtworkReference(
            ratingKey: ratingKey,
            sourceCompositeKey: sourceCompositeKey
        )
        return try await fetchPlaylistHeaders(forReferences: [reference])[reference.lookupKey]
    }

    func drainArtworkInvalidationInfo() -> [ArtworkInvalidationInfo] { [] }
    func discardArtworkInvalidations(forSourceCompositeKey sourceCompositeKey: String) {}

    func fetchPlaylistSyncStates(forSource sourceKey: String) async throws -> [String: PlaylistSyncState] {
        let playlists = try await fetchPlaylists(sourceCompositeKey: sourceKey)
        return Dictionary(uniqueKeysWithValues: playlists.map { ($0.ratingKey, PlaylistSyncState($0)) })
    }

    func fetchPlaylistHeaders(forReferences references: [SourceScopedArtworkReference]) async throws -> [String: CDPlaylist] {
        guard !references.isEmpty else { return [:] }
        let requestedKeys = Set(references.map(\.lookupKey))
        var result: [String: CDPlaylist] = [:]
        result.reserveCapacity(references.count)
        for playlist in try await fetchPlaylists() {
            guard let sourceCompositeKey = playlist.sourceCompositeKey else { continue }
            let lookupKey = "\(sourceCompositeKey)|\(playlist.ratingKey)"
            guard requestedKeys.contains(lookupKey) else { continue }
            result[lookupKey] = playlist
        }
        return result
    }

    func fetchPlaylistBodies(forReferences references: [SourceScopedArtworkReference]) async throws -> [String: CDPlaylist] {
        guard !references.isEmpty else { return [:] }
        var result: [String: CDPlaylist] = [:]
        result.reserveCapacity(references.count)
        for reference in references {
            if let playlist = try await fetchPlaylist(
                ratingKey: reference.ratingKey,
                sourceCompositeKey: reference.sourceCompositeKey
            ) {
                result[reference.lookupKey] = playlist
            }
        }
        return result
    }

    func fetchPlaylistCompositePaths(forReferences references: [SourceScopedArtworkReference]) async throws -> [String: String] {
        guard !references.isEmpty else { return [:] }
        var result: [String: String] = [:]
        result.reserveCapacity(references.count)
        for reference in references {
            if let compositePath = try await fetchPlaylist(
                ratingKey: reference.ratingKey,
                sourceCompositeKey: reference.sourceCompositeKey
            )?.compositePath {
                result[reference.lookupKey] = compositePath
            }
        }
        return result
    }
}

public final class PlaylistRepository: PlaylistRepositoryProtocol, @unchecked Sendable {
    private let coreDataStack: CoreDataStack
    private let membershipWriteContext: NSManagedObjectContext
    private let artworkInvalidations = ArtworkInvalidationBuffer()

    public init(coreDataStack: CoreDataStack = .shared) {
        self.coreDataStack = coreDataStack
        self.membershipWriteContext = coreDataStack.newBackgroundContext()
    }

    public func drainArtworkInvalidationInfo() -> [ArtworkInvalidationInfo] {
        artworkInvalidations.drain()
    }

    public func discardArtworkInvalidations(forSourceCompositeKey sourceCompositeKey: String) {
        artworkInvalidations.discard(sourceCompositeKey: sourceCompositeKey)
    }

    func recordArtworkInvalidation(_ info: ArtworkInvalidationInfo) {
        artworkInvalidations.record(info)
    }

    func recordPlaylistArtworkInvalidationIfNeeded(
        ratingKey: String,
        sourceCompositeKey: String?,
        oldCompositePath: String?,
        oldDateModified: Date?,
        newCompositePath: String?,
        newDateModified: Date?
    ) {
        if ArtworkPathIdentity.of(oldCompositePath) != ArtworkPathIdentity.of(newCompositePath) {
            recordArtworkInvalidation(ArtworkInvalidationInfo(
                ratingKey: ratingKey,
                type: .playlist,
                reason: .pathChanged,
                sourceCompositeKey: sourceCompositeKey
            ))
            return
        }

        let hasArtworkPath = !(newCompositePath ?? oldCompositePath ?? "").isEmpty
        guard hasArtworkPath,
              Self.dateModifiedSeconds(oldDateModified) != Self.dateModifiedSeconds(newDateModified) else {
            return
        }

        recordArtworkInvalidation(ArtworkInvalidationInfo(
            ratingKey: ratingKey,
            type: .playlist,
            reason: .metadataModified,
            sourceCompositeKey: sourceCompositeKey
        ))
    }

    private static func dateModifiedSeconds(_ date: Date?) -> Int? {
        date.map { Int($0.timeIntervalSince1970) }
    }

    /// Incrementally fills artwork fields added after playlist bodies were first cached.
    private func backfillPlaylistFallbackArtwork(sourceCompositeKeys: Set<String>?) async throws {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDPlaylist.fetchRequest()
            var predicates: [NSPredicate] = [NSPredicate(
                format: "fallbackArtworkPath == nil OR fallbackArtworkSourceCompositeKey == nil"
            )]
            if let sourceCompositeKeys {
                guard !sourceCompositeKeys.isEmpty else { return }
                predicates.append(NSPredicate(format: "sourceCompositeKey IN %@", Array(sourceCompositeKeys)))
            }
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
            request.sortDescriptors = [NSSortDescriptor(key: "ratingKey", ascending: true)]
            // ponytail: Bound legacy repair to 20 one-row lookups per read; move it to a
            // dedicated migration job only if profiling shows this small batch is material.
            request.fetchLimit = 20
            let playlists = try context.fetch(request)
            guard !playlists.isEmpty else { return }

            for playlist in playlists {
                let membershipRequest = CDPlaylistTrack.fetchRequest()
                membershipRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "playlist == %@", playlist),
                    NSCompoundPredicate(orPredicateWithSubpredicates: [
                        NSPredicate(format: "trackThumbPath != nil AND trackThumbPath != ''"),
                        NSPredicate(format: "track.thumbPath != nil AND track.thumbPath != ''"),
                        NSPredicate(format: "track.album.thumbPath != nil AND track.album.thumbPath != ''")
                    ])
                ])
                membershipRequest.sortDescriptors = [NSSortDescriptor(key: "order", ascending: true)]
                membershipRequest.relationshipKeyPathsForPrefetching = ["track.album"]
                membershipRequest.fetchLimit = 1

                guard let membership = try context.fetch(membershipRequest).first else {
                    playlist.fallbackArtworkPath = ""
                    playlist.fallbackArtworkRatingKey = nil
                    playlist.fallbackArtworkSourceCompositeKey = playlist.sourceCompositeKey
                    continue
                }
                let track = membership.track
                let sourceCompositeKey = track?.sourceCompositeKey ?? membership.trackSourceCompositeKey
                if let album = track?.album,
                   let path = album.thumbPath,
                   !path.isEmpty {
                    playlist.fallbackArtworkPath = path
                    playlist.fallbackArtworkRatingKey = album.ratingKey
                    playlist.fallbackArtworkSourceCompositeKey = album.sourceCompositeKey
                        ?? sourceCompositeKey
                        ?? playlist.sourceCompositeKey
                } else {
                    playlist.fallbackArtworkPath = track?.thumbPath ?? membership.trackThumbPath ?? ""
                    playlist.fallbackArtworkRatingKey = nil
                    playlist.fallbackArtworkSourceCompositeKey = sourceCompositeKey
                        ?? playlist.sourceCompositeKey
                }
            }
            try context.save()
        }
    }

    public func fetchPlaylists() async throws -> [CDPlaylist] {
        try await fetchPlaylists(sourceCompositeKey: nil)
    }

    public func mapPlaylists<Value: Sendable>(
        sourceCompositeKeys: Set<String>?,
        _ transform: @escaping @Sendable (CDPlaylist) -> Value
    ) async throws -> [Value] {
        try await backfillPlaylistFallbackArtwork(sourceCompositeKeys: sourceCompositeKeys)
        return try await coreDataStack.performBackgroundContext { context in
            let request = CDPlaylist.fetchRequest()
            if let sourceCompositeKeys {
                request.predicate = NSPredicate(format: "sourceCompositeKey IN %@", Array(sourceCompositeKeys))
            }
            request.sortDescriptors = [
                NSSortDescriptor(
                    key: "title", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:)))
            ]
            request.fetchBatchSize = 100
            return try context.fetch(request).map(transform)
        }
    }

    public func mapPlaylist<Value: Sendable>(
        ratingKey: String, sourceCompositeKey: String?,
        _ transform: @escaping @Sendable (CDPlaylist) -> Value
    ) async throws -> Value? {
        guard let sourceCompositeKey else { return nil }
        return try await coreDataStack.performBackgroundContext { context in
            let request = CDPlaylist.fetchRequest()
            request.predicate = RepositoryPredicates.ratingKey(ratingKey, sourceCompositeKey: sourceCompositeKey)
            request.fetchLimit = 1
            request.relationshipKeyPathsForPrefetching = [
                "playlistTracks", "playlistTracks.track", "playlistTracks.track.album",
                "playlistTracks.track.album.artist", "playlistTracks.track.download",
            ]
            return try context.fetch(request).first.map(transform)
        }
    }

    public func fetchPlaylists(sourceCompositeKey: String?) async throws -> [CDPlaylist] {
        let sourceCompositeKeys = sourceCompositeKey.map { Set([$0]) }
        try await backfillPlaylistFallbackArtwork(sourceCompositeKeys: sourceCompositeKeys)
        return try await withCheckedThrowingContinuation { continuation in
            let context = self.coreDataStack.viewContext
            context.perform {
                let request = CDPlaylist.fetchRequest()
                if let sourceCompositeKey {
                    request.predicate = NSPredicate(format: "sourceCompositeKey == %@", sourceCompositeKey)
                }
                request.sortDescriptors = [NSSortDescriptor(key: "title", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:)))]
                request.fetchBatchSize = 100
                do {
                    let playlists = try context.fetch(request)
                    continuation.resume(returning: playlists)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func fetchPlaylists(sourceCompositeKeys: Set<String>) async throws -> [CDPlaylist] {
        guard !sourceCompositeKeys.isEmpty else { return [] }
        try await backfillPlaylistFallbackArtwork(sourceCompositeKeys: sourceCompositeKeys)
        return try await coreDataStack.performViewContext { context in
            let request = CDPlaylist.fetchRequest()
            request.predicate = NSPredicate(format: "sourceCompositeKey IN %@", Array(sourceCompositeKeys))
            request.sortDescriptors = [
                NSSortDescriptor(
                    key: "title",
                    ascending: true,
                    selector: #selector(NSString.localizedCaseInsensitiveCompare(_:))
                )
            ]
            request.fetchBatchSize = 100
            return try context.fetch(request)
        }
    }

    public func fetchPlaylistSyncStates(forSource sourceKey: String) async throws -> [String: PlaylistSyncState] {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDPlaylist.fetchRequest()
            request.predicate = NSPredicate(format: "sourceCompositeKey == %@", sourceKey)
            request.fetchBatchSize = 100
            let playlists = try context.fetch(request)
            let withoutMemberships = NSFetchRequest<NSManagedObjectID>(entityName: "CDPlaylist")
            withoutMemberships.predicate = NSPredicate(format: "sourceCompositeKey == %@ AND playlistTracks.@count == 0", sourceKey)
            withoutMemberships.resultType = .managedObjectIDResultType
            let emptyIDs = Set(try context.fetch(withoutMemberships))
            return Dictionary(uniqueKeysWithValues: playlists.map {
                ($0.ratingKey, PlaylistSyncState($0, hasMemberships: !emptyIDs.contains($0.objectID)))
            })
        }
    }

    public func countPlaylists(sourceCompositeKeys: Set<String>?) async throws -> Int {
        guard sourceCompositeKeys?.isEmpty != true else { return 0 }
        return try await withCheckedThrowingContinuation { continuation in
            let context = self.coreDataStack.viewContext
            context.perform {
                let request = CDPlaylist.fetchRequest()
                if let sourceCompositeKeys {
                    request.predicate = NSPredicate(format: "sourceCompositeKey IN %@", Array(sourceCompositeKeys))
                }
                do {
                    continuation.resume(returning: try context.count(for: request))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func searchPlaylists<Value: Sendable>(query: String, map: @escaping @Sendable ([CDPlaylist]) -> [Value]) async throws -> [Value] {
        try await withCheckedThrowingContinuation { continuation in
            let context = self.coreDataStack.newBackgroundContext()
            context.perform {
                let request = CDPlaylist.fetchRequest()
                request.predicate = RepositoryPredicates.tokenized(
                    query: query,
                    fieldNames: ["title"]
                )
                request.sortDescriptors = [NSSortDescriptor(key: "title", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:)))]
                request.fetchBatchSize = 100
                do {
                    let playlists = try context.fetch(request)
                    continuation.resume(returning: map(playlists))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func findPlaylistsByTitle(_ title: String, sourceCompositeKeys: Set<String>? = nil) async throws -> [CDPlaylist] {
        try await withCheckedThrowingContinuation { continuation in
            let context = self.coreDataStack.viewContext
            context.perform {
                let request = CDPlaylist.fetchRequest()
                request.predicate = Self.scopedTitleSearchPredicate(query: title, sourceCompositeKeys: sourceCompositeKeys)
                request.sortDescriptors = [
                    NSSortDescriptor(key: "title", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:))),
                    NSSortDescriptor(key: "updatedAt", ascending: false)
                ]
                do {
                    let playlists = try context.fetch(request)
                    continuation.resume(returning: playlists)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func scopedTitleSearchPredicate(query: String, sourceCompositeKeys: Set<String>?) -> NSPredicate {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        let base: NSPredicate
        if trimmed.isEmpty {
            base = NSPredicate(value: false)
        } else {
            base = NSCompoundPredicate(orPredicateWithSubpredicates: [
                NSPredicate(format: "title ==[cd] %@", trimmed),
                NSPredicate(format: "title BEGINSWITH[cd] %@", trimmed),
                NSPredicate(format: "title CONTAINS[cd] %@", trimmed)
            ])
        }

        guard let sourceCompositeKeys else {
            return base
        }
        guard !sourceCompositeKeys.isEmpty else { return NSPredicate(value: false) }

        let scoped = NSPredicate(format: "sourceCompositeKey IN %@", Array(sourceCompositeKeys))
        return NSCompoundPredicate(andPredicateWithSubpredicates: [base, scoped])
    }

    public func fetchPlaylist(ratingKey: String, sourceCompositeKey: String?) async throws -> CDPlaylist? {
        guard let sourceCompositeKey else { return nil }
        return try await withCheckedThrowingContinuation { continuation in
            let context = self.coreDataStack.viewContext
            context.perform {
                do {
                    let request = CDPlaylist.fetchRequest()
                    request.predicate = RepositoryPredicates.ratingKey(
                        ratingKey,
                        sourceCompositeKey: sourceCompositeKey
                    )
                    request.fetchLimit = 1
                    request.relationshipKeyPathsForPrefetching = ["playlistTracks", "playlistTracks.track"]
                    let playlist = try context.fetch(request).first
                    continuation.resume(returning: playlist)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @MainActor
    public func fetchPlaylistTitle(ratingKey: String, sourceCompositeKey: String) throws -> String? {
        let request = NSFetchRequest<NSDictionary>(entityName: "CDPlaylist")
        request.resultType = .dictionaryResultType
        request.predicate = RepositoryPredicates.ratingKey(ratingKey, sourceCompositeKey: sourceCompositeKey)
        request.propertiesToFetch = ["title"]
        request.includesPendingChanges = false
        request.fetchLimit = 1
        return try coreDataStack.viewContext.fetch(request).first?["title"] as? String
    }

    public func fetchPlaylistHeader(ratingKey: String, sourceCompositeKey: String?) async throws -> CDPlaylist? {
        guard let sourceCompositeKey else { return nil }
        let reference = SourceScopedArtworkReference(
            ratingKey: ratingKey,
            sourceCompositeKey: sourceCompositeKey
        )
        return try await fetchPlaylistHeaders(forReferences: [reference])[reference.lookupKey]
    }

    public func fetchPlaylistHeaders(forReferences references: [SourceScopedArtworkReference]) async throws -> [String: CDPlaylist] {
        guard !references.isEmpty else { return [:] }
        let sourceCompositeKeys = Set(references.map(\.sourceCompositeKey))
        try await backfillPlaylistFallbackArtwork(sourceCompositeKeys: sourceCompositeKeys)
        return try await fetchPlaylists(
            forReferences: references,
            relationshipKeyPathsForPrefetching: []
        )
    }

    public func fetchPlaylistBodies(forReferences references: [SourceScopedArtworkReference]) async throws -> [String: CDPlaylist] {
        guard !references.isEmpty else { return [:] }
        return try await fetchPlaylists(
            forReferences: references,
            relationshipKeyPathsForPrefetching: ["playlistTracks", "playlistTracks.track"]
        )
    }

    private func fetchPlaylists(
        forReferences references: [SourceScopedArtworkReference],
        relationshipKeyPathsForPrefetching: [String]
    ) async throws -> [String: CDPlaylist] {
        return try await withCheckedThrowingContinuation { continuation in
            let context = self.coreDataStack.viewContext
            context.perform {
                do {
                    let request = CDPlaylist.fetchRequest()
                    request.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: Set(references).map { reference in
                        NSCompoundPredicate(andPredicateWithSubpredicates: [
                            NSPredicate(format: "ratingKey == %@", reference.ratingKey),
                            NSPredicate(format: "sourceCompositeKey == %@", reference.sourceCompositeKey)
                        ])
                    })
                    request.relationshipKeyPathsForPrefetching = relationshipKeyPathsForPrefetching

                    let requestedKeys = Set(references.map(\.lookupKey))
                    let playlists = try context.fetch(request)
                    var result: [String: CDPlaylist] = [:]
                    result.reserveCapacity(min(playlists.count, requestedKeys.count))
                    for playlist in playlists {
                        guard let sourceCompositeKey = playlist.sourceCompositeKey else { continue }
                        let key = "\(sourceCompositeKey)|\(playlist.ratingKey)"
                        guard requestedKeys.contains(key) else { continue }
                        result[key] = playlist
                    }
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func fetchPlaylistCompositePaths(forReferences references: [SourceScopedArtworkReference]) async throws -> [String: String] {
        guard !references.isEmpty else { return [:] }
        return try await coreDataStack.performBackgroundContext { context in
            let ratingKeys = Array(Set(references.map(\.ratingKey)))
            let request = NSFetchRequest<NSDictionary>(entityName: "CDPlaylist")
            request.resultType = .dictionaryResultType
            request.predicate = NSPredicate(format: "ratingKey IN %@", ratingKeys)
            request.propertiesToFetch = ["ratingKey", "sourceCompositeKey", "compositePath"]

            let requestedKeys = Set(references.map(\.lookupKey))
            let rows = try context.fetch(request)
            var result: [String: String] = [:]
            result.reserveCapacity(min(rows.count, requestedKeys.count))
            for row in rows {
                guard let sourceCompositeKey = row["sourceCompositeKey"] as? String,
                      let ratingKey = row["ratingKey"] as? String,
                      let compositePath = row["compositePath"] as? String else {
                    continue
                }
                let lookupKey = "\(sourceCompositeKey)|\(ratingKey)"
                guard requestedKeys.contains(lookupKey) else { continue }
                result[lookupKey] = compositePath
            }
            return result
        }
    }

    public func upsertPlaylist(
        ratingKey: String,
        key: String,
        title: String,
        summary: String?,
        compositePath: String?,
        isSmart: Bool,
        duration: Int?,
        trackCount: Int?,
        dateAdded: Date?,
        dateModified: Date?,
        lastPlayed: Date?,
        sourceCompositeKey: String? = nil
    ) async throws -> CDPlaylist {
        try await upsertPlaylist(
            PlaylistUpsertInput(
                ratingKey: ratingKey,
                key: key,
                title: title,
                summary: summary,
                compositePath: compositePath,
                isSmart: isSmart,
                duration: duration,
                trackCount: trackCount,
                dateAdded: dateAdded,
                dateModified: dateModified,
                lastPlayed: lastPlayed
            ),
            sourceCompositeKey: sourceCompositeKey
        )
    }

    public func upsertPlaylist(
        _ input: PlaylistUpsertInput,
        sourceCompositeKey: String?
    ) async throws -> CDPlaylist {
        try await withCheckedThrowingContinuation { continuation in
            self.coreDataStack.performBackgroundTask { context in
                let request = CDPlaylist.fetchRequest()
                request.predicate = RepositoryPredicates.ratingKey(input.ratingKey, sourceCompositeKey: sourceCompositeKey)

                do {
                    let existing = try context.fetch(request).first
                    let playlist = existing ?? CDPlaylist(context: context)
                    if let existing {
                        self.recordPlaylistArtworkInvalidationIfNeeded(
                            ratingKey: input.ratingKey,
                            sourceCompositeKey: sourceCompositeKey,
                            oldCompositePath: existing.compositePath,
                            oldDateModified: existing.dateModified,
                            newCompositePath: input.compositePath,
                            newDateModified: input.dateModified
                        )
                    }

                    playlist.ratingKey = input.ratingKey
                    playlist.key = input.key
                    playlist.title = input.title
                    playlist.summary = input.summary
                    playlist.compositePath = input.compositePath
                    playlist.isSmart = input.isSmart
                    playlist.duration = Int64(input.duration ?? 0)
                    playlist.trackCount = Int32(input.trackCount ?? 0)
                    if playlist.dateAdded == nil, let dateAdded = input.dateAdded {
                        playlist.dateAdded = dateAdded
                    }
                    playlist.dateModified = input.dateModified
                    playlist.lastPlayed = input.lastPlayed
                    playlist.lastRatedAt = input.lastRatedAt
                    playlist.rating = Int16(input.rating ?? 0)
                    if let capabilities = input.actionCapabilities {
                        playlist.canAddItems = NSNumber(value: capabilities.canAddItems)
                        playlist.canRename = NSNumber(value: capabilities.canRename)
                        playlist.canReorder = NSNumber(value: capabilities.canReorder)
                        playlist.canDelete = NSNumber(value: capabilities.canDelete)
                        playlist.actionUnavailableReason = capabilities.unavailableReason
                    }
                    playlist.updatedAt = Date()
                    playlist.sourceCompositeKey = sourceCompositeKey

                    if let sourceKey = sourceCompositeKey {
                        let sourceRequest = CDMusicSource.fetchRequest()
                        sourceRequest.predicate = NSPredicate(format: "compositeKey == %@", sourceKey)
                        playlist.source = try context.fetch(sourceRequest).first
                    }

                    try context.save()

                    let mainContext = self.coreDataStack.viewContext
                    mainContext.perform {
                        let mainRequest = CDPlaylist.fetchRequest()
                        mainRequest.predicate = RepositoryPredicates.ratingKey(input.ratingKey, sourceCompositeKey: sourceCompositeKey)
                        if let mainPlaylist = try? mainContext.fetch(mainRequest).first {
                            continuation.resume(returning: mainPlaylist)
                        } else {
                            continuation.resume(throwing: NSError(domain: "PlaylistRepository", code: 1, userInfo: nil))
                        }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func updatePlaylistTitle(
        ratingKey: String,
        sourceCompositeKey: String?,
        title: String
    ) async throws {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDPlaylist.fetchRequest()
            request.predicate = RepositoryPredicates.ratingKey(
                ratingKey,
                sourceCompositeKey: sourceCompositeKey
            )
            guard let playlist = try context.fetch(request).first else {
                throw NSError(
                    domain: "PlaylistRepository",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Playlist not found in local cache."]
                )
            }

            playlist.title = title
            playlist.updatedAt = Date()
            try context.save()
        }
    }

    public func setPlaylistTracks(_ trackRatingKeys: [String], forPlaylist playlistRatingKey: String, sourceCompositeKey: String? = nil) async throws {
        try await setPlaylistTrackSnapshots(
            trackRatingKeys.map { PlaylistTrackSnapshot(ratingKey: $0) },
            forPlaylist: playlistRatingKey,
            sourceCompositeKey: sourceCompositeKey
        )
    }

    public func setPlaylistTrackSnapshots(
        _ snapshots: [PlaylistTrackSnapshot],
        forPlaylist playlistRatingKey: String,
        sourceCompositeKey: String? = nil
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.membershipWriteContext.perform {
                let context = self.membershipWriteContext
                do {
                    let playlistRequest = CDPlaylist.fetchRequest()
                    playlistRequest.predicate = RepositoryPredicates.ratingKey(playlistRatingKey, sourceCompositeKey: sourceCompositeKey)
                    guard let playlist = try context.fetch(playlistRequest).first else {
                        continuation.resume(throwing: NSError(domain: "PlaylistRepository", code: 2, userInfo: [NSLocalizedDescriptionKey: "Playlist not found"]))
                        return
                    }

                    // Reuse the row at each position: the uniqueness constraint on
                    // (playlist, order) would reject deleting and reinserting it in one save.
                    var rowsByOrder: [Int32: CDPlaylistTrack] = [:]
                    for row in (playlist.playlistTracks as? Set<CDPlaylistTrack> ?? []).sorted(by: { $0.order < $1.order }) {
                        if rowsByOrder[row.order] == nil {
                            rowsByOrder[row.order] = row
                        } else {
                            context.delete(row)
                        }
                    }

                    let ratingKeys = Array(Set(snapshots.map(\.ratingKey)))
                    let tracksByRatingKey: [String: [CDTrack]]
                    if ratingKeys.isEmpty {
                        tracksByRatingKey = [:]
                    } else {
                        let trackRequest = CDTrack.fetchRequest()
                        trackRequest.predicate = NSPredicate(format: "ratingKey IN %@", ratingKeys)
                        trackRequest.relationshipKeyPathsForPrefetching = ["album"]
                        tracksByRatingKey = Dictionary(
                            grouping: try context.fetch(trackRequest),
                            by: \.ratingKey
                        )
                    }

                    // Keep a membership record for every server track. A record can
                    // intentionally have no cached track when its library is disabled.
                    var foundCount = 0
                    var fallbackArtworkPath: String?
                    var fallbackArtworkRatingKey: String?
                    var fallbackArtworkSourceCompositeKey: String?
                    for (index, snapshot) in snapshots.enumerated() {
                        let track = Self.bestTrackMatch(
                            from: tracksByRatingKey[snapshot.ratingKey] ?? [],
                            playlistSourceCompositeKey: sourceCompositeKey
                        )
                        let trackSourceCompositeKey = track?.sourceCompositeKey
                            ?? snapshot.sourceCompositeKey
                            ?? snapshot.librarySectionID.flatMap { sectionID in
                                sourceCompositeKey.map { "\($0):\(sectionID)" }
                            }
                            ?? sourceCompositeKey
                        if track != nil {
                            foundCount += 1
                        }
                        if fallbackArtworkPath == nil {
                            if let album = track?.album,
                               let path = album.thumbPath,
                               !path.isEmpty {
                                fallbackArtworkPath = path
                                fallbackArtworkRatingKey = album.ratingKey
                                fallbackArtworkSourceCompositeKey = album.sourceCompositeKey
                                    ?? trackSourceCompositeKey
                            } else if let path = track?.thumbPath ?? snapshot.thumbPath,
                                      !path.isEmpty {
                                fallbackArtworkPath = path
                                fallbackArtworkSourceCompositeKey = trackSourceCompositeKey
                            }
                        }
                        let playlistTrack = rowsByOrder.removeValue(forKey: Int32(index)) ?? CDPlaylistTrack(context: context)
                        playlistTrack.order = Int32(index)
                        playlistTrack.playlistRatingKey = playlist.ratingKey
                        playlistTrack.playlistSourceCompositeKey = playlist.sourceCompositeKey
                        playlistTrack.playlistItemID = snapshot.playlistItemID
                        playlistTrack.trackRatingKey = snapshot.ratingKey
                        playlistTrack.trackSourceCompositeKey = trackSourceCompositeKey
                        playlistTrack.trackKey = snapshot.key
                        playlistTrack.trackTitle = snapshot.title
                        playlistTrack.trackArtistName = snapshot.artistName
                        playlistTrack.trackAlbumName = snapshot.albumName
                        playlistTrack.trackDuration = snapshot.duration
                        playlistTrack.trackThumbPath = snapshot.thumbPath
                        playlistTrack.playlist = playlist
                        playlistTrack.track = track
                    }

                    rowsByOrder.values.forEach(context.delete)

                    playlist.fallbackArtworkPath = fallbackArtworkPath
                    playlist.fallbackArtworkRatingKey = fallbackArtworkRatingKey
                    playlist.fallbackArtworkSourceCompositeKey = fallbackArtworkSourceCompositeKey

                    try context.save()
                    context.reset()
                    EnsembleLogger.debug("✅ Saved \(foundCount) cached tracks for playlist \(playlistRatingKey) (out of \(snapshots.count) server tracks)")
                    continuation.resume()
                } catch {
                    context.rollback()
                    EnsembleLogger.debug("❌ Error saving playlist tracks: \(error)")
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func bestTrackMatch(
        from candidates: [CDTrack],
        playlistSourceCompositeKey: String?
    ) -> CDTrack? {
        guard let playlistSourceCompositeKey else {
            return candidates.first
        }

        if let exactMatch = candidates.first(where: { $0.sourceCompositeKey == playlistSourceCompositeKey }) {
            return exactMatch
        }

        guard let playlistServerSourceKey = serverSourceKey(from: playlistSourceCompositeKey) else {
            return nil
        }

        return candidates.first {
            serverSourceKey(from: $0.sourceCompositeKey) == playlistServerSourceKey
        }
    }

    private static func serverSourceKey(from sourceCompositeKey: String?) -> String? {
        guard let sourceCompositeKey else { return nil }
        let components = sourceCompositeKey.split(separator: ":")
        guard components.count >= 3 else { return nil }
        return components.prefix(3).joined(separator: ":")
    }

    public func deletePlaylists(sourceCompositeKey: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.coreDataStack.performBackgroundTask { context in
                let request = CDPlaylist.fetchRequest()
                request.predicate = NSPredicate(format: "sourceCompositeKey == %@", sourceCompositeKey)

                do {
                    let playlists = try context.fetch(request)
                    for playlist in playlists {
                        context.delete(playlist)
                    }
                    if !playlists.isEmpty {
                        try context.save()
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
    
    @discardableResult
    public func deletePlaylist(ratingKey: String, sourceCompositeKey: String) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            coreDataStack.performBackgroundTask { context in
                do {
                    let request: NSFetchRequest<CDPlaylist> = CDPlaylist.fetchRequest()
                    request.predicate = RepositoryPredicates.ratingKey(ratingKey, sourceCompositeKey: sourceCompositeKey)
                    let playlists = try context.fetch(request)
                    for playlist in playlists {
                        self.recordArtworkInvalidation(ArtworkInvalidationInfo(
                            ratingKey: playlist.ratingKey,
                            type: .playlist,
                            reason: .removed,
                            sourceCompositeKey: sourceCompositeKey
                        ))
                        context.delete(playlist)
                    }
                    if !playlists.isEmpty { try context.save() }
                    continuation.resume(returning: !playlists.isEmpty)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func removeOrphanedPlaylists(notIn validRatingKeys: Set<String>, forSource sourceKey: String) async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            coreDataStack.performBackgroundTask { context in
                do {
                    let request: NSFetchRequest<CDPlaylist> = CDPlaylist.fetchRequest()
                    request.predicate = RepositoryPredicates.sourceScopedOrphan(
                        sourceKey: sourceKey,
                        validRatingKeys: validRatingKeys
                    )
                    let localPlaylists = try context.fetch(request)

                    var removedCount = 0
                    for playlist in localPlaylists {
                        if !validRatingKeys.contains(playlist.ratingKey) {
                            self.recordArtworkInvalidation(ArtworkInvalidationInfo(
                                ratingKey: playlist.ratingKey,
                                type: .playlist,
                                reason: .removed,
                                sourceCompositeKey: sourceKey
                            ))
                            context.delete(playlist)
                            removedCount += 1
                        }
                    }

                    if removedCount > 0 {
                        try context.save()
                    }
                    continuation.resume(returning: removedCount)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

extension PlaylistSyncState {
    init(_ playlist: CDPlaylist, hasMemberships: Bool? = nil) {
        self.init(
            key: playlist.key,
            title: playlist.title,
            summary: playlist.summary,
            compositePath: playlist.compositePath,
            isSmart: playlist.isSmart,
            duration: Int(playlist.duration),
            trackCount: Int(playlist.trackCount),
            dateAdded: playlist.dateAdded,
            dateModified: playlist.dateModified,
            lastPlayed: playlist.lastPlayed,
            lastRatedAt: playlist.lastRatedAt,
            rating: Int(playlist.rating),
            actionCapabilities: playlist.persistedActionCapabilities,
            hasMemberships: hasMemberships ?? !(playlist.playlistTracks?.count == 0)
        )
    }
}
