import CoreData
import Foundation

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
    public let genreNames: [String]
    public let year: Int
    public let duration: TimeInterval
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
    /// Stores one listen; a row with the same id is left as it is.
    func record(_ listen: ListenRecord) async throws
    /// Stores imported listens in one save. Skips ids already stored and any play
    /// an `ensemble` row already covers (same source and track, started within
    /// the track's length of the imported time). Returns how many rows were added.
    func importListens(_ listens: [ListenRecord]) async throws -> Int
    func count() async throws -> Int
    /// Listens in start order, oldest first.
    func fetchListens(limit: Int) async throws -> [ListenRecord]
    func deleteAll() async throws
}

public final class ListeningHistoryRepository: ListeningHistoryRepositoryProtocol, @unchecked Sendable {
    private let coreDataStack: CoreDataStack

    public init(coreDataStack: CoreDataStack = .shared) {
        self.coreDataStack = coreDataStack
    }

    public func record(_ listen: ListenRecord) async throws {
        _ = try await importListens([listen], dropsDoubleCounts: false)
    }

    public func importListens(_ listens: [ListenRecord]) async throws -> Int {
        try await importListens(listens, dropsDoubleCounts: true)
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
                context.reset()
            }
        }
    }

    private func importListens(_ listens: [ListenRecord], dropsDoubleCounts: Bool) async throws -> Int {
        guard !listens.isEmpty else { return 0 }
        return try await coreDataStack.performBackgroundContext { context in
            let existingIDs = try Self.existingIDs(of: listens, in: context)
            var added = 0
            for listen in listens where !existingIDs.contains(listen.id) {
                if dropsDoubleCounts, try Self.hasEnsembleListen(covering: listen, in: context) { continue }
                let row = CDListen(context: context)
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
                added += 1
            }
            if context.hasChanges { try context.save() }
            return added
        }
    }

    private static func existingIDs(of listens: [ListenRecord], in context: NSManagedObjectContext) throws -> Set<String> {
        let request = NSFetchRequest<NSDictionary>(entityName: "CDListen")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id"]
        request.predicate = NSPredicate(format: "id IN %@", listens.map(\.id))
        return Set(try context.fetch(request).compactMap { $0["id"] as? String })
    }

    /// Plex scrobbles an Ensemble play, so the same play arrives again in the server's
    /// history, stamped near the time Ensemble started it.
    private static func hasEnsembleListen(covering listen: ListenRecord, in context: NSManagedObjectContext) throws -> Bool {
        let request = CDListen.fetchRequest()
        request.predicate = NSPredicate(
            format: "origin == %@ AND sourceCompositeKey == %@ AND trackKey == %@ AND startedAt >= %@ AND startedAt <= %@",
            ListenOrigin.ensemble.rawValue,
            listen.sourceCompositeKey,
            listen.trackKey,
            listen.startedAt.addingTimeInterval(-Self.doubleCountWindow(for: listen)) as NSDate,
            listen.startedAt.addingTimeInterval(Self.doubleCountWindow(for: listen)) as NSDate
        )
        request.fetchLimit = 1
        return try context.count(for: request) > 0
    }

    /// The track's length, or a generous default when the history row carries none.
    private static func doubleCountWindow(for listen: ListenRecord) -> TimeInterval {
        listen.duration > 0 ? listen.duration : 600
    }
}
