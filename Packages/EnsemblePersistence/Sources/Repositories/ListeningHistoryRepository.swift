import CoreData
import Foundation
import os

/// Where a listen came from.
public enum ListenOrigin: String, Codable, Sendable {
    /// Played in Ensemble and written by its recorder.
    case ensemble
    /// Read back from the Plex server's play history.
    case plexHistory
    /// Plays made elsewhere, derived from an Apple Music play-count change.
    case appleCountDelta
}

extension ListenOrigin {
    /// The origins that sync through iCloud. `plexHistory` and `appleCountDelta` rows are never
    /// uploaded: every device derives those itself, from the server's history and from Apple's play
    /// counts. A synced origin's row ids must name their author (see `ListenRecord.makeID`),
    /// because an upload is "the rows this device wrote".
    public static let synced: Set<ListenOrigin> = [.ensemble]
}

public struct ListenRecord: Equatable, Codable, Sendable {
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

    /// Separates the author's device id from the unique part in a synced row's id.
    public static let authorSeparator = ":"

    /// A new row id that names the device that wrote the row. That is how a device tells its own
    /// rows (to upload) from rows another device sent it (never re-uploaded) without a column.
    public static func makeID(deviceID: String?) -> String {
        let unique = UUID().uuidString
        return deviceID.map { "\($0)\(authorSeparator)\(unique)" } ?? unique
    }

    /// The row as another device should store it: an id from before ids named their author
    /// belongs to the device that uploads it.
    public func named(forAuthor deviceID: String) -> ListenRecord {
        guard !id.contains(Self.authorSeparator) else { return self }
        return ListenRecord(
            id: "\(deviceID)\(Self.authorSeparator)\(id)",
            sourceCompositeKey: sourceCompositeKey, trackKey: trackKey, title: title,
            artistName: artistName, albumName: albumName, genreNames: genreNames, year: year,
            duration: duration, startedAt: startedAt, secondsListened: secondsListened,
            completed: completed, skipped: skipped, contextKind: contextKind, contextID: contextID,
            deviceName: deviceName, devicePlatform: devicePlatform, origin: origin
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
    /// As `record(_:)`, but a listen that started at or before `clearedAt` (read inside the write) is
    /// not stored, so a play still in flight when a Clear lands never reappears in the cleared log.
    func record(_ listen: ListenRecord, clearedAt: @escaping @Sendable () -> Date?) async throws
    /// Stores imported listens in one save. A listen without a duration takes its duration, genres
    /// and year from the library row with the same source and track key, when there is one. Skips
    /// ids already stored and any play an `ensemble` row already covers (same source and track,
    /// started within the track's length of the imported time). Returns how many rows were added.
    /// `clearedAt` is read inside the write, and listens that started at or before it are dropped, so a
    /// Clear ahead of this write in the queue wins.
    func importListens(_ listens: [ListenRecord], clearedAt: @escaping @Sendable () -> Date?) async throws -> Int
    /// Stores rows another device uploaded: inserts, or replaces the stored row with the same id
    /// (a device rewrites a row as more is heard). Rows that are not of a synced origin are
    /// ignored. A row that arrives completed removes the one imported play it duplicates, the same
    /// as a locally recorded row. A stored row never goes backwards: an incoming row with the same id
    /// that heard less, or is not completed while the stored one is, is dropped, so two deliveries
    /// of one day in either order end the same. `clearedAt` is read inside the write, and rows that
    /// started at or before it are dropped, so a Clear that lands while rows are being written wins.
    /// Returns how many rows were stored or changed.
    func upsertSyncedListens(_ listens: [ListenRecord], clearedAt: @escaping @Sendable () -> Date?) async throws -> Int
    /// The synced-origin rows this device wrote that started in `from..<to`, oldest first. Rows
    /// that arrived from another device are excluded.
    func fetchOwnSyncableListens(deviceID: String, from: Date, to: Date) async throws -> [ListenRecord]
    /// The start of every calendar day holding a row this device wrote, read in pages.
    func ownSyncableDayStarts(deviceID: String, calendar: Calendar) async throws -> Set<Date>
    func count() async throws -> Int
    /// Stores the listens for plays a running play count gained in each window (see `CountDelta`):
    /// one row per added play, less the completed Ensemble plays that finished in that window, counted
    /// in the same write. A window that starts before `clearedAt`, or a play dated at or before it, writes nothing. Returns how many rows were added.
    func importCountDeltas(
        sourceCompositeKey: String,
        _ deltas: [CountDelta],
        clearedAt: @escaping @Sendable () -> Date?
    ) async throws -> Int
    /// Listens in start order, oldest first.
    func fetchListens(limit: Int) async throws -> [ListenRecord]
    func deleteAll() async throws
    /// Removes the listens that started at or before `cutoff`, leaving ones a new listen began meanwhile.
    func deleteListens(startedThrough cutoff: Date) async throws
    /// Brings the artist and album (and the spelling of the title) of the source's plays, of every origin,
    /// up to the library's current values for tracks the library still has, so a rename or merge made at
    /// the source reaches past plays. The artist is the album artist, which is what every play is credited
    /// to; `refreshesArtist` is false for a source whose library does not know the real album artist.
    /// A row is refreshed only when its stored title matches the library track's under a loose comparison,
    /// so a track key the source reused for another song never relabels a play. An empty value never
    /// replaces a stored one. Rows whose track is absent keep their snapshot, rows that already match are
    /// not written, and nothing is inserted. `ownDays` holds the start of each calendar day (in
    /// `calendar`) with a changed synced row this device wrote (its id names `ownDeviceID`, or no one),
    /// which must be uploaded again; it is filled even when a later page fails (`completed` is false).
    func refreshNamesFromLibrary(
        sourceCompositeKey: String,
        ownDeviceID: String?,
        calendar: Calendar,
        refreshesArtist: Bool
    ) async throws -> ListenNameRefresh
}

/// What a name refresh changed.
public struct ListenNameRefresh: Sendable, Equatable {
    public var changed = 0
    /// False when a page failed; what was committed before it is still reported.
    public var completed = true
    public var ownDays: Set<Date> = []
}

/// A running play count's gain for one track over one window, in plays.
public struct CountDelta: Sendable, Equatable {
    public let trackKey: String
    public let title: String
    public let artistName: String?
    public let albumName: String?
    /// How many plays the count gained.
    public let added: Int
    /// When the count was last read, and when it was read now.
    public let since: Date
    public let until: Date
    /// The source's last-played date, or the read time when it gave none.
    public let playedAt: Date

    public init(
        trackKey: String, title: String, artistName: String?, albumName: String?,
        added: Int, since: Date, until: Date, playedAt: Date
    ) {
        self.trackKey = trackKey
        self.title = title
        self.artistName = artistName
        self.albumName = albumName
        self.added = added
        self.since = since
        self.until = until
        self.playedAt = playedAt
    }
}

extension ListeningHistoryRepositoryProtocol {
    public func record(_ listen: ListenRecord, clearedAt: @escaping @Sendable () -> Date?) async throws {
        try await record(listen)
    }

    public func refreshNamesFromLibrary(
        sourceCompositeKey: String, ownDeviceID: String?, calendar: Calendar, refreshesArtist: Bool
    ) async throws -> ListenNameRefresh { ListenNameRefresh() }

    public func deleteListens(startedThrough cutoff: Date) async throws { try await deleteAll() }

    /// Stores imported listens with no Clear cutoff.
    public func importListens(_ listens: [ListenRecord]) async throws -> Int {
        try await importListens(listens, clearedAt: { nil })
    }

    /// Stores rows from another device with no Clear cutoff.
    public func upsertSyncedListens(_ listens: [ListenRecord]) async throws -> Int {
        try await upsertSyncedListens(listens, clearedAt: { nil })
    }
}

public final class ListeningHistoryRepository: ListeningHistoryRepositoryProtocol, @unchecked Sendable {
    let coreDataStack: CoreDataStack
    /// Every write runs on this one context; see `write`.
    private let writer: NSManagedObjectContext
    /// Counts stored changes across every instance; see `ListeningTotalsReading.changeGeneration`.
    static let generation = OSAllocatedUnfairLock(initialState: 0)
    static func didChange() {
        generation.withLock { $0 += 1 }
        NotificationCenter.default.post(name: .listeningHistoryDidChange, object: nil)
    }

    public init(coreDataStack: CoreDataStack = .shared) {
        self.coreDataStack = coreDataStack
        self.writer = coreDataStack.newBackgroundContext()
    }

    public func record(_ listen: ListenRecord) async throws { try await record(listen, clearedAt: { nil }) }

    public func record(_ listen: ListenRecord, clearedAt: @escaping @Sendable () -> Date?) async throws {
        try await write { context in
            if let cutoff = clearedAt(), listen.startedAt <= cutoff { return }
            try Self.upsert(listen, in: context, keepsNames: true)
            if context.hasChanges {
                try context.save()
                Self.didChange()
            }
        }
    }

    public func upsertSyncedListens(_ listens: [ListenRecord], clearedAt: @escaping @Sendable () -> Date?) async throws -> Int {
        let synced = listens.filter { ListenOrigin.synced.contains($0.origin) }
        guard !synced.isEmpty else { return 0 }
        return try await write { context in
            var changed = 0
            // A Clear can move the cutoff while rows are being written; redo against the new one.
            for _ in 0..<3 {
                context.rollback()
                changed = 0
                let cutoff = clearedAt()
                for listen in synced where cutoff.map({ listen.startedAt > $0 }) ?? true {
                    if try Self.upsert(listen, in: context, neverGoesBackwards: true) { changed += 1 }
                }
                if clearedAt() == cutoff { break }
            }
            if context.hasChanges {
                try context.save()
                Self.didChange()
            }
            return changed
        }
    }

    /// Inserts or updates the row with this id. Returns whether anything differed.
    @discardableResult
    private static func upsert(_ listen: ListenRecord, in context: NSManagedObjectContext, neverGoesBackwards: Bool = false, keepsNames: Bool = false) throws -> Bool {
        let request = CDListen.fetchRequest()
        // A synced row's id is `<author>:<uuid>`; this device's rows from before ids named an author
        // are stored under the bare `<uuid>`, and are the same row.
        let alias = listen.id.split(separator: ListenRecord.authorSeparator.first!, maxSplits: 1).last.map(String.init)
        request.predicate = NSPredicate(format: "id IN %@", [listen.id] + (alias.map { [$0] } ?? []))
        let found = try context.fetch(request)
        let stored = found.first { $0.id == listen.id } ?? found.first
        if let stored, ListenRecord(stored) == listen { return false }
        if neverGoesBackwards, let stored,
           listen.secondsListened < stored.secondsListened || (stored.completed && !listen.completed) {
            return false
        }
        let wasCompleted = stored?.completed ?? false
        let row = stored ?? CDListen(context: context)
        // A local progress update must not write the recorder's snapshot names back over a library
        // correction; a row from another device may carry newer names and replaces them.
        let names = keepsNames ? stored.map { ($0.title, $0.artistName, $0.albumName) } : nil
        fill(row, from: listen)
        if let names { (row.title, row.artistName, row.albumName) = names }
        if listen.completed, !wasCompleted, listen.origin == .ensemble {
            try deleteImportedDuplicate(of: listen, in: context)
            try deleteCountRow(coveredBy: listen, in: context)
        }
        return true
    }

    public func fetchOwnSyncableListens(deviceID: String, from: Date, to: Date) async throws -> [ListenRecord] {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDListen.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                Self.ownSyncablePredicate(deviceID: deviceID),
                NSPredicate(format: "startedAt >= %@ AND startedAt < %@", from as NSDate, to as NSDate),
            ])
            request.sortDescriptors = [NSSortDescriptor(key: "startedAt", ascending: true)]
            return try context.fetch(request).map(ListenRecord.init)
        }
    }

    public func ownSyncableDayStarts(deviceID: String, calendar: Calendar) async throws -> Set<Date> {
        try await coreDataStack.performBackgroundContext { context in
            var days = Set<Date>()
            var offset = 0
            let pageSize = 5_000
            while true {
                let request = NSFetchRequest<NSDictionary>(entityName: "CDListen")
                request.resultType = .dictionaryResultType
                request.propertiesToFetch = ["startedAt"]
                request.predicate = Self.ownSyncablePredicate(deviceID: deviceID)
                request.sortDescriptors = [NSSortDescriptor(key: "startedAt", ascending: true)]
                request.fetchOffset = offset
                request.fetchLimit = pageSize
                let page = try context.fetch(request)
                for case let date as Date in page.compactMap({ $0["startedAt"] }) {
                    days.insert(calendar.startOfDay(for: date))
                }
                if page.count < pageSize { return days }
                offset += pageSize
            }
        }
    }

    /// Synced-origin rows written by this device: ids that name it, or that name no one (rows
    /// from before ids named their author, which only this device could have written).
    private static func ownSyncablePredicate(deviceID: String) -> NSPredicate {
        NSPredicate(
            format: "origin IN %@ AND (NOT (id CONTAINS %@) OR id BEGINSWITH %@)",
            ListenOrigin.synced.map(\.rawValue),
            ListenRecord.authorSeparator,
            deviceID + ListenRecord.authorSeparator
        )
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
        try await deleteListens(startedThrough: .distantFuture)
    }

    public func deleteListens(startedThrough cutoff: Date) async throws {
        try await write { context in
            // In batches so the context never holds the whole history.
            while true {
                let request = CDListen.fetchRequest()
                request.predicate = NSPredicate(format: "startedAt <= %@", cutoff as NSDate)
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

    public func refreshNamesFromLibrary(
        sourceCompositeKey: String,
        ownDeviceID: String?,
        calendar: Calendar,
        refreshesArtist: Bool
    ) async throws -> ListenNameRefresh {
        try await write { context in
            let pageSize = 500
            var offset = 0
            var result = ListenNameRefresh()
            while true {
                do {
                    let page = try Self.refreshPage(
                        sourceCompositeKey: sourceCompositeKey, offset: offset, limit: pageSize,
                        refreshesArtist: refreshesArtist, in: context
                    )
                    if page.rows == 0 { break }
                    offset += page.rows
                    if context.hasChanges {
                        try context.save()
                        Self.didChange()
                    }
                    // Counted only once the page is saved, so a failed save leaves nothing claimed.
                    for row in page.changedRows {
                        result.changed += 1
                        // Only a row this device wrote goes back up; each device corrects and uploads its own.
                        if ListenOrigin.synced.map(\.rawValue).contains(row.origin),
                           !row.id.contains(ListenRecord.authorSeparator)
                            || ownDeviceID.map({ row.id.hasPrefix($0 + ListenRecord.authorSeparator) }) == true {
                            result.ownDays.insert(calendar.startOfDay(for: row.startedAt))
                        }
                    }
                } catch {
                    // What earlier pages committed still counts; the rest is tried again next time.
                    context.rollback()
                    result.completed = false
                    break
                }
                context.reset()
            }
            return result
        }
    }

    /// One page of the source's rows with the library's values applied. Returns the page size and the
    /// rows that changed (as values read before the context is reset).
    private static func refreshPage(
        sourceCompositeKey: String, offset: Int, limit: Int, refreshesArtist: Bool, in context: NSManagedObjectContext
    ) throws -> (rows: Int, changedRows: [(id: String, origin: String, startedAt: Date)]) {
        let request = CDListen.fetchRequest()
        request.predicate = NSPredicate(format: "sourceCompositeKey == %@", sourceCompositeKey)
        request.sortDescriptors = [NSSortDescriptor(key: "id", ascending: true)]
        request.fetchOffset = offset
        request.fetchLimit = limit
        let page = try context.fetch(request)
        if page.isEmpty { return (0, []) }

        let tracks = CDTrack.fetchRequest()
        tracks.predicate = NSPredicate(
            format: "sourceCompositeKey == %@ AND ratingKey IN %@", sourceCompositeKey, Set(page.map(\.trackKey))
        )
        tracks.relationshipKeyPathsForPrefetching = ["album", "album.artist"]
        let library = Dictionary(try context.fetch(tracks).map { ($0.ratingKey, $0) }) { first, _ in first }
        var changedRows: [(id: String, origin: String, startedAt: Date)] = []
        for row in page {
            guard let track = library[row.trackKey], let libraryTitle = usable(track.title),
                  looselyEqual(row.title, libraryTitle) else { continue }
            // The current related objects first: the album's artist row is what playback reads.
            let artists = [track.album?.artist?.name, track.album?.albumArtist, track.album?.artistName].compactMap(usable)
            let albums = [track.album?.title, track.albumName].compactMap(usable)
            // A reused track key can name another song with the same title: the play must also keep
            // its album (an artist rename or merge) or its artist (an album rename). Neither: keep the snapshot.
            guard albums.contains(where: { looselyEqual(row.albumName ?? "", $0) })
                || artists.contains(where: { looselyEqual(row.artistName ?? "", $0) }) else { continue }
            var differs = false
            if row.title != libraryTitle { row.title = libraryTitle; differs = true }
            if refreshesArtist, let artist = artists.first, row.artistName != artist {
                row.artistName = artist
                differs = true
            }
            if let album = albums.first, row.albumName != album {
                row.albumName = album
                differs = true
            }
            if differs { changedRows.append((row.id, row.origin, row.startedAt)) }
        }
        return (page.count, changedRows)
    }

    /// The text when it is a real name: an empty one, or one of the app's placeholders, is missing and
    /// never replaces a stored name.
    private static func usable(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !["Unknown Album", "Unknown Artist"].contains(text) else { return nil }
        return text
    }

    /// Whether two titles are the same song spelled differently: case, accents and punctuation aside.
    private static func looselyEqual(_ stored: String, _ library: String) -> Bool {
        func key(_ text: String) -> String {
            let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            let letters = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            return letters.isEmpty ? folded.trimmingCharacters(in: .whitespacesAndNewlines) : String(String.UnicodeScalarView(letters))
        }
        let stored = key(stored)
        return !stored.isEmpty && stored == key(library)
    }

    public func importListens(_ listens: [ListenRecord], clearedAt: @escaping @Sendable () -> Date?) async throws -> Int {
        guard !listens.isEmpty else { return 0 }
        return try await write { context in
            // Read inside the write: a Clear ahead of this block in the queue has already run.
            let cutoff = clearedAt()
            return try Self.insert(listens.filter { listen in cutoff.map { listen.startedAt > $0 } ?? true }, in: context)
        }
    }

    public func importCountDeltas(
        sourceCompositeKey: String,
        _ deltas: [CountDelta],
        clearedAt: @escaping @Sendable () -> Date?
    ) async throws -> Int {
        guard !deltas.isEmpty else { return 0 }
        return try await write { context in
            let cutoff = clearedAt()
            // Plays Ensemble recorded that finished inside a window are already in Apple's rise.
            // Counted in the same block that writes, so a play stored meanwhile cannot be missed.
            let earliest = deltas.map(\.since).min()!.addingTimeInterval(-Self.longestTrack)
            let request = CDListen.fetchRequest()
            request.predicate = NSPredicate(
                format: "origin == %@ AND completed == YES AND sourceCompositeKey == %@ AND trackKey IN %@ AND startedAt >= %@",
                ListenOrigin.ensemble.rawValue, sourceCompositeKey, Set(deltas.map(\.trackKey)), earliest as NSDate
            )
            let plays = Dictionary(grouping: try context.fetch(request), by: \.trackKey)
            var records: [ListenRecord] = []
            // A window that starts before the cutoff mixes cleared and later plays: it writes nothing.
            for delta in deltas where cutoff.map({ delta.since >= $0 && delta.playedAt > $0 }) ?? true {
                let own = (plays[delta.trackKey] ?? []).filter { play in
                    let finished = play.startedAt.addingTimeInterval(max(play.secondsListened, 0))
                    return finished >= delta.since && finished <= delta.until
                }.count
                let outside = delta.added - own
                guard outside > 0 else { continue }
                records += (0..<outside).map { index in
                    ListenRecord(
                        id: "appleCount:\(sourceCompositeKey):\(delta.trackKey):\(Int(delta.since.timeIntervalSince1970)):\(index)",
                        sourceCompositeKey: sourceCompositeKey,
                        trackKey: delta.trackKey,
                        title: delta.title,
                        artistName: delta.artistName,
                        albumName: delta.albumName,
                        startedAt: delta.playedAt,
                        completed: true,
                        origin: .appleCountDelta
                    )
                }
            }
            return try Self.insert(records, in: context)
        }
    }

    /// Stores listens not already stored, in one save. Count rows are exempt from the nearby-play rule:
    /// they were reconciled against Ensemble's plays by count.
    private static func insert(_ listens: [ListenRecord], in context: NSManagedObjectContext) throws -> Int {
        guard !listens.isEmpty else { return 0 }
        let existingIDs = try existingIDs(of: listens, in: context)
        var fresh = listens.filter { !existingIDs.contains($0.id) }
        let library = try libraryDetails(for: fresh, in: context)
        for index in fresh.indices where fresh[index].duration == 0 {
            guard let details = library[TrackKey(fresh[index])] else { continue }
            fresh[index].duration = details.duration
            fresh[index].year = details.year
            if fresh[index].genreNames.isEmpty { fresh[index].genreNames = details.genreNames }
        }

        var plays = try completedPlays(near: fresh, in: context)
        var added = 0
        for listen in fresh {
            let key = TrackKey(listen)
            if listen.origin != .appleCountDelta, let starts = plays[key] {
                let window = doubleCountWindow(for: listen)
                let range = listen.startedAt.addingTimeInterval(-window)...listen.startedAt.addingTimeInterval(window)
                if starts.contains(where: range.contains) { continue }
            }
            fill(CDListen(context: context), from: listen)
            if listen.origin == .ensemble && listen.completed {
                plays[key, default: []].append(listen.startedAt)
            }
            added += 1
        }
        if context.hasChanges {
            try context.save()
            didChange()
        }
        return added
    }

    /// The longest track a play can belong to when looking back from a window's start.
    private static let longestTrack: TimeInterval = 4 * 3600

    /// Runs on the one writing context. Its queue runs one block at a time, so a check and the write
    /// it guards are never interleaved with another write, and a Clear is ordered against them.
    private func write<T>(_ block: @escaping (NSManagedObjectContext) throws -> T) async throws -> T {
        let context = writer
        return try await withCheckedThrowingContinuation { continuation in
            context.perform {
                defer { context.reset() }
                do {
                    continuation.resume(returning: try block(context))
                } catch {
                    context.rollback()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private struct LibraryDetails {
        let duration: TimeInterval
        let genreNames: [String]
        let year: Int
    }

    private static func libraryDetails(
        for listens: [ListenRecord],
        in context: NSManagedObjectContext
    ) throws -> [TrackKey: LibraryDetails] {
        let needing = listens.filter { $0.duration == 0 }
        guard !needing.isEmpty else { return [:] }
        let request = CDTrack.fetchRequest()
        request.predicate = NSPredicate(
            format: "sourceCompositeKey IN %@ AND ratingKey IN %@",
            Set(needing.map(\.sourceCompositeKey)),
            Set(needing.map(\.trackKey))
        )
        request.relationshipKeyPathsForPrefetching = ["album"]
        var details: [TrackKey: LibraryDetails] = [:]
        for track in try context.fetch(request) {
            guard let source = track.sourceCompositeKey else { continue }
            details[TrackKey(source, track.ratingKey)] = LibraryDetails(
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

    private struct TrackKey: Hashable {
        let source: String
        let track: String

        init(_ source: String, _ track: String) {
            self.source = source
            self.track = track
        }

        init(_ listen: ListenRecord) {
            self.init(listen.sourceCompositeKey, listen.trackKey)
        }
    }

    private static func completedPlays(
        near listens: [ListenRecord],
        in context: NSManagedObjectContext
    ) throws -> [TrackKey: [Date]] {
        let candidates = listens.filter { $0.origin != .appleCountDelta }
        guard !candidates.isEmpty else { return [:] }
        var earliest = Date.distantFuture
        var latest = Date.distantPast
        for listen in candidates {
            let window = doubleCountWindow(for: listen)
            earliest = min(earliest, listen.startedAt.addingTimeInterval(-window))
            latest = max(latest, listen.startedAt.addingTimeInterval(window))
        }

        let request = CDListen.fetchRequest()
        request.fetchBatchSize = 256
        request.predicate = NSPredicate(
            format:
                "origin == %@ AND completed == YES AND sourceCompositeKey IN %@ AND trackKey IN %@ AND startedAt >= %@ AND startedAt <= %@",
            ListenOrigin.ensemble.rawValue, Set(candidates.map(\.sourceCompositeKey)), Set(candidates.map(\.trackKey)),
            earliest as NSDate, latest as NSDate
        )
        var plays: [TrackKey: [Date]] = [:]
        for row in try context.fetch(request) {
            plays[TrackKey(row.sourceCompositeKey, row.trackKey), default: []].append(row.startedAt)
        }
        return plays
    }

    /// The imported row that duplicates a play Ensemble just completed, when it came first.
    private static func deleteImportedDuplicate(of listen: ListenRecord, in context: NSManagedObjectContext) throws {
        let window = doubleCountWindow(for: listen)
        let request = CDListen.fetchRequest()
        request.predicate = NSPredicate(
            format: "origin == %@ AND sourceCompositeKey == %@ AND trackKey == %@ AND startedAt >= %@ AND startedAt <= %@",
            ListenOrigin.plexHistory.rawValue,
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

    /// An Ensemble play from another device can reach this device after Apple's count already
    /// included it and produced a count row. The row is dated at the source's last play, which marks the
    /// end of a play on another clock in whole seconds, so it is matched by the play's span (start to
    /// end) with a small skew allowance, and by window: the row's id names the window's start, which
    /// must not come after the play ended. One row is removed; a window that already subtracted the
    /// play had no row for it.
    private static func deleteCountRow(coveredBy listen: ListenRecord, in context: NSManagedObjectContext) throws {
        let skew: TimeInterval = 5
        let end = listen.startedAt.addingTimeInterval(max(listen.duration, listen.secondsListened))
        let request = CDListen.fetchRequest()
        request.predicate = NSPredicate(
            format: "origin == %@ AND sourceCompositeKey == %@ AND trackKey == %@ AND startedAt >= %@ AND startedAt <= %@",
            ListenOrigin.appleCountDelta.rawValue, listen.sourceCompositeKey, listen.trackKey,
            listen.startedAt.addingTimeInterval(-skew) as NSDate, end.addingTimeInterval(skew) as NSDate
        )
        request.sortDescriptors = [NSSortDescriptor(key: "startedAt", ascending: true)]
        // "appleCount:<source>:<track>:<window start seconds>:<index>"
        let covering = try context.fetch(request).first { row in
            let parts = row.id.split(separator: ":")
            return parts.count >= 2
                && Double(parts[parts.count - 2]).map { $0 <= end.timeIntervalSince1970 + skew } == true
        }
        if let covering { context.delete(covering) }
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

public extension Notification.Name {
    /// Posted, on any thread, whenever a listen is stored, changed or removed. An import posts once
    /// per batch, so observers should debounce.
    static let listeningHistoryDidChange = Notification.Name("EnsembleListeningHistoryDidChange")
}
