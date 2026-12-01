import CoreData
import Foundation
import os

/// Where a listen came from.
public enum ListenOrigin: String, Sendable {
    /// Played in Ensemble and written by its recorder.
    case ensemble
    /// Read back from the Plex server's play history.
    case plexHistory
    /// Plays made elsewhere, derived from an Apple Music play-count change.
    case appleCountDelta
}

public struct ListenRecord: Equatable, Sendable {
    public let id: String
    public let sourceCompositeKey: String
    public let trackKey: String
    public let title: String
    public let artistName: String?
    public let albumName: String?
    public internal(set) var genreNames: [String]
    public internal(set) var year: Int
    public internal(set) var duration: TimeInterval
    public let startedAt: Date
    public let secondsListened: TimeInterval
    public let completed: Bool
    public let skipped: Bool
    public let contextKind: String?
    public let contextID: String?
    public let deviceName: String?
    public let devicePlatform: String?
    public let origin: ListenOrigin

    public init(
        id: String,
        sourceCompositeKey: String,
        trackKey: String,
        title: String,
        artistName: String? = nil,
        albumName: String? = nil,
        genreNames: [String] = [],
        year: Int = 0,
        duration: TimeInterval = 0,
        startedAt: Date,
        secondsListened: TimeInterval = 0,
        completed: Bool,
        skipped: Bool = false,
        contextKind: String? = nil,
        contextID: String? = nil,
        deviceName: String? = nil,
        devicePlatform: String? = nil,
        origin: ListenOrigin
    ) {
        self.id = id
        self.sourceCompositeKey = sourceCompositeKey
        self.trackKey = trackKey
        self.title = title
        self.artistName = artistName
        self.albumName = albumName
        self.genreNames = genreNames
        self.year = year
        self.duration = duration
        self.startedAt = startedAt
        self.secondsListened = secondsListened
        self.completed = completed
        self.skipped = skipped
        self.contextKind = contextKind
        self.contextID = contextID
        self.deviceName = deviceName
        self.devicePlatform = devicePlatform
        self.origin = origin
    }

    init(_ listen: CDListen) {
        self.init(
            id: listen.id,
            sourceCompositeKey: listen.sourceCompositeKey,
            trackKey: listen.trackKey,
            title: listen.title,
            artistName: listen.artistName,
            albumName: listen.albumName,
            genreNames: listen.genreNames.map(Self.splitGenres) ?? [],
            year: Int(listen.year),
            duration: listen.duration,
            startedAt: listen.startedAt,
            secondsListened: listen.secondsListened,
            completed: listen.completed,
            skipped: listen.skipped,
            contextKind: listen.contextKind,
            contextID: listen.contextID,
            deviceName: listen.deviceName,
            devicePlatform: listen.devicePlatform,
            origin: ListenOrigin(rawValue: listen.origin) ?? .ensemble
        )
    }

    /// Genre names are stored as one string, the way the library rows store them.
    static let genreSeparator = ", "

    private static func splitGenres(_ joined: String) -> [String] {
        joined.components(separatedBy: genreSeparator).filter { !$0.isEmpty }
    }
}

public protocol ListeningHistoryRepositoryProtocol: Sendable {
    /// Stores a listen the app recorded itself, or updates the stored row with the same id as more
    /// is heard. When the row first becomes completed, the one imported play it duplicates (same
    /// source and track, nearest in time within the track's length) is removed.
    func record(_ listen: ListenRecord) async throws
    /// Stores imported listens in one save. A listen without a duration takes its duration, genres
    /// and year from the library row with the same source and track key, when there is one. Skips
    /// ids already stored and any play an `ensemble` row already covers (same source and track,
    /// started within the track's length of the imported time). Returns how many rows were added.
    func importListens(_ listens: [ListenRecord]) async throws -> Int
    func count() async throws -> Int
    /// How many completed plays Ensemble itself recorded for each listed track of the source since
    /// `since`. Tracks with none are absent.
    func completedEnsembleListenCounts(
        sourceCompositeKey: String,
        trackKeys: Set<String>,
        since: Date
    ) async throws -> [String: Int]
    /// Listens in start order, oldest first.
    func fetchListens(limit: Int) async throws -> [ListenRecord]
    func deleteAll() async throws
}

public final class ListeningHistoryRepository: ListeningHistoryRepositoryProtocol, @unchecked Sendable {
    let coreDataStack: CoreDataStack
    /// Counts stored changes across every instance; see `ListeningTotalsReading.changeGeneration`.
    static let generation = OSAllocatedUnfairLock(initialState: 0)
    static func didChange() { generation.withLock { $0 += 1 } }

    public init(coreDataStack: CoreDataStack = .shared) {
        self.coreDataStack = coreDataStack
    }

    public func record(_ listen: ListenRecord) async throws {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDListen.fetchRequest()
            request.predicate = NSPredicate(format: "id == %@", listen.id)
            request.fetchLimit = 1
            let stored = try context.fetch(request).first
            let wasCompleted = stored?.completed ?? false
            let row = stored ?? CDListen(context: context)
            Self.fill(row, from: listen)
            if listen.completed, !wasCompleted, listen.origin == .ensemble {
                try Self.deleteImportedDuplicate(of: listen, in: context)
            }
            if context.hasChanges {
                try context.save()
                Self.didChange()
            }
        }
    }

    public func completedEnsembleListenCounts(
        sourceCompositeKey: String,
        trackKeys: Set<String>,
        since: Date
    ) async throws -> [String: Int] {
        guard !trackKeys.isEmpty else { return [:] }
        return try await coreDataStack.performBackgroundContext { context in
            let request = NSFetchRequest<NSDictionary>(entityName: "CDListen")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["trackKey"]
            request.predicate = NSPredicate(
                format: "origin == %@ AND completed == YES AND sourceCompositeKey == %@ AND trackKey IN %@ AND startedAt >= %@",
                ListenOrigin.ensemble.rawValue, sourceCompositeKey, trackKeys, since as NSDate
            )
            return try context.fetch(request).reduce(into: [:]) { counts, row in
                if let key = row["trackKey"] as? String { counts[key, default: 0] += 1 }
            }
        }
    }

    public func count() async throws -> Int {
        try await coreDataStack.performBackgroundContext { context in
            try context.count(for: CDListen.fetchRequest())
        }
    }

    public func fetchListens(limit: Int) async throws -> [ListenRecord] {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDListen.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(key: "startedAt", ascending: true)]
            request.fetchLimit = limit
            return try context.fetch(request).map(ListenRecord.init)
        }
    }

    public func deleteAll() async throws {
        try await coreDataStack.performBackgroundContext { context in
            // In batches so the context never holds the whole history.
            while true {
                let request = CDListen.fetchRequest()
                request.includesPropertyValues = false
                request.fetchLimit = 2_000
                let batch = try context.fetch(request)
                if batch.isEmpty { return }
                batch.forEach(context.delete)
                try context.save()
                Self.didChange()
                context.reset()
            }
        }
    }

    public func importListens(_ listens: [ListenRecord]) async throws -> Int {
        guard !listens.isEmpty else { return 0 }
        return try await coreDataStack.performBackgroundContext { context in
            let existingIDs = try Self.existingIDs(of: listens, in: context)
            let fresh = listens.filter { !existingIDs.contains($0.id) }
            let library = try Self.libraryDetails(for: fresh, in: context)
            var added = 0
            for var listen in fresh {
                if listen.duration == 0, let details = library["\(listen.sourceCompositeKey)|\(listen.trackKey)"] {
                    listen.duration = details.duration
                    listen.year = details.year
                    if listen.genreNames.isEmpty { listen.genreNames = details.genreNames }
                }
                if try Self.hasCompletedEnsembleListen(covering: listen, in: context) { continue }
                Self.fill(CDListen(context: context), from: listen)
                added += 1
            }
            if context.hasChanges {
                try context.save()
                Self.didChange()
            }
            return added
        }
    }

    private struct LibraryDetails {
        let duration: TimeInterval
        let genreNames: [String]
        let year: Int
    }

    /// Library rows for listens that lack a duration, keyed `source|ratingKey`.
    private static func libraryDetails(
        for listens: [ListenRecord],
        in context: NSManagedObjectContext
    ) throws -> [String: LibraryDetails] {
        let needing = listens.filter { $0.duration == 0 }
        guard !needing.isEmpty else { return [:] }
        let request = CDTrack.fetchRequest()
        request.predicate = NSPredicate(
            format: "sourceCompositeKey IN %@ AND ratingKey IN %@",
            Set(needing.map(\.sourceCompositeKey)),
            Set(needing.map(\.trackKey))
        )
        request.relationshipKeyPathsForPrefetching = ["album"]
        var details: [String: LibraryDetails] = [:]
        for track in try context.fetch(request) {
            guard let source = track.sourceCompositeKey else { continue }
            details["\(source)|\(track.ratingKey)"] = LibraryDetails(
                duration: track.durationSeconds,
                genreNames: track.genreNames.map { $0.components(separatedBy: ListenRecord.genreSeparator) } ?? [],
                year: Int(track.album?.year ?? 0)
            )
        }
        return details
    }

    private static func existingIDs(of listens: [ListenRecord], in context: NSManagedObjectContext) throws -> Set<String> {
        let request = NSFetchRequest<NSDictionary>(entityName: "CDListen")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id"]
        request.predicate = NSPredicate(format: "id IN %@", listens.map(\.id))
        return Set(try context.fetch(request).compactMap { $0["id"] as? String })
    }

    private static func fill(_ row: CDListen, from listen: ListenRecord) {
        row.id = listen.id
        row.sourceCompositeKey = listen.sourceCompositeKey
        row.trackKey = listen.trackKey
        row.title = listen.title
        row.artistName = listen.artistName
        row.albumName = listen.albumName
        row.genreNames = listen.genreNames.isEmpty
            ? nil : listen.genreNames.joined(separator: ListenRecord.genreSeparator)
        row.year = Int32(clamping: listen.year)
        row.duration = listen.duration
        row.startedAt = listen.startedAt
        row.secondsListened = listen.secondsListened
        row.completed = listen.completed
        row.skipped = listen.skipped
        row.contextKind = listen.contextKind
        row.contextID = listen.contextID
        row.deviceName = listen.deviceName
        row.devicePlatform = listen.devicePlatform
        row.origin = listen.origin.rawValue
    }

    /// Plex scrobbles a completed Ensemble play, so the same play arrives again in the server's
    /// history, stamped near the time Ensemble started it. A skip is never scrobbled and so
    /// never suppresses a server row.
    private static func hasCompletedEnsembleListen(covering listen: ListenRecord, in context: NSManagedObjectContext) throws -> Bool {
        let window = doubleCountWindow(for: listen)
        let request = CDListen.fetchRequest()
        request.predicate = NSPredicate(
            format: "origin == %@ AND completed == YES AND sourceCompositeKey == %@ AND trackKey == %@ AND startedAt >= %@ AND startedAt <= %@",
            ListenOrigin.ensemble.rawValue,
            listen.sourceCompositeKey,
            listen.trackKey,
            listen.startedAt.addingTimeInterval(-window) as NSDate,
            listen.startedAt.addingTimeInterval(window) as NSDate
        )
        request.fetchLimit = 1
        return try context.count(for: request) > 0
    }

    /// The imported row that duplicates a play Ensemble just completed, when it came first.
    private static func deleteImportedDuplicate(of listen: ListenRecord, in context: NSManagedObjectContext) throws {
        let window = doubleCountWindow(for: listen)
        let request = CDListen.fetchRequest()
        request.predicate = NSPredicate(
            format: "origin != %@ AND sourceCompositeKey == %@ AND trackKey == %@ AND startedAt >= %@ AND startedAt <= %@",
            ListenOrigin.ensemble.rawValue,
            listen.sourceCompositeKey,
            listen.trackKey,
            listen.startedAt.addingTimeInterval(-window) as NSDate,
            listen.startedAt.addingTimeInterval(window) as NSDate
        )
        let nearest = try context.fetch(request).min {
            abs($0.startedAt.timeIntervalSince(listen.startedAt)) < abs($1.startedAt.timeIntervalSince(listen.startedAt))
        }
        if let nearest { context.delete(nearest) }
    }

    /// The track's length, or a generous default when the history row carries none.
    private static func doubleCountWindow(for listen: ListenRecord) -> TimeInterval {
        listen.duration > 0 ? listen.duration : 600
    }
}

#if DEBUG
/// What the automation probe reports about the listening log.
public struct ListeningLogSnapshot: Sendable {
    public let rows: Int
    public let rowsByOrigin: [String: Int]
    /// The newest row the app recorded itself.
    public let latestEnsemble: ListenRecord?
}

extension ListeningHistoryRepository {
    public func automationSnapshot() async throws -> ListeningLogSnapshot {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDListen.fetchRequest()
            request.propertiesToFetch = ["origin"]
            let rowsByOrigin = try context.fetch(request).reduce(into: [String: Int]()) { $0[$1.origin, default: 0] += 1 }

            let latest = CDListen.fetchRequest()
            latest.predicate = NSPredicate(format: "origin == %@", ListenOrigin.ensemble.rawValue)
            latest.sortDescriptors = [NSSortDescriptor(key: "startedAt", ascending: false)]
            latest.fetchLimit = 1
            return ListeningLogSnapshot(
                rows: rowsByOrigin.values.reduce(0, +),
                rowsByOrigin: rowsByOrigin,
                latestEnsemble: try context.fetch(latest).first.map(ListenRecord.init)
            )
        }
    }
}
#endif
