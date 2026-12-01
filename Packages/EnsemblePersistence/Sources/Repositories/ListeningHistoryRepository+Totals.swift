import CoreData
import Foundation

/// What one stored track was listened to for in a range: summed over its rows by the store.
public struct ListenTrackTotal: Equatable, Sendable {
    public let sourceCompositeKey: String
    public let trackKey: String
    public let title: String
    public let artistName: String?
    public let albumName: String?
    /// Time listened. A row without `secondsListened` (an imported play) counts its track duration.
    public let seconds: TimeInterval
    /// Completed listens only.
    public let plays: Int

    public init(
        sourceCompositeKey: String,
        trackKey: String,
        title: String,
        artistName: String?,
        albumName: String?,
        seconds: TimeInterval,
        plays: Int
    ) {
        self.sourceCompositeKey = sourceCompositeKey
        self.trackKey = trackKey
        self.title = title
        self.artistName = artistName
        self.albumName = albumName
        self.seconds = seconds
        self.plays = plays
    }
}

/// Which rows a grouped question looks at.
public enum ListenFilter: Sendable {
    case all
    case skippedOnly
    case withYear

    var condition: String {
        switch self {
        case .all: return "TRUEPREDICATE"
        case .skippedOnly: return "skipped == YES"
        case .withYear: return "year > 0"
        }
    }
}

/// Listening summed over the rows that share the same values of the grouped attributes.
public struct ListenGroup: Equatable, Sendable {
    /// Attribute values as text; an absent attribute has no entry.
    public let values: [String: String]
    public let seconds: TimeInterval
    public let listens: Int
    /// Completed listens only.
    public let plays: Int

    public init(values: [String: String], seconds: TimeInterval, listens: Int, plays: Int) {
        self.values = values
        self.seconds = seconds
        self.listens = listens
        self.plays = plays
    }
}

/// How many times one song, as stored, was completed on a day.
public struct CompletedSongCount: Sendable {
    public struct Key: Hashable, Sendable {
        public let sourceCompositeKey: String
        public let trackKey: String
        public let title: String
        public let artistName: String?
        public let albumName: String?
    }

    public let key: Key
    public let plays: Int
}

public struct ListenTimeProfile: Equatable, Sendable {
    /// Seconds per local day, keyed by the day's start. Days without listening are absent.
    public var daySeconds: [Date: TimeInterval] = [:]
    /// Seconds by weekday and hour: index `(weekday - 1) * 24 + hour`, weekday 1 being Sunday.
    public var clockSeconds = [TimeInterval](repeating: 0, count: 7 * 24)

    public init() {}
}

/// Range questions over the listening log, answered by grouped fetches (or, for the clock and
/// day totals, one paged scan of three columns) so no query loads whole rows.
public protocol ListeningTotalsReading: Sendable {
    /// One total per stored track (and title spelling) listened to in the interval, in no order.
    func trackTotals(in interval: DateInterval, sources: Set<String>?) async throws -> [ListenTrackTotal]
    /// Time listened in each interval, in the order given.
    func secondsTotals(in intervals: [DateInterval], sources: Set<String>?) async throws -> [TimeInterval]
    /// When the first listen started.
    func earliestListen(sources: Set<String>?) async throws -> Date?
    /// One total per distinct combination of the given stored attributes (such as `devicePlatform`).
    func groups(
        by keys: [String],
        matching filter: ListenFilter,
        in interval: DateInterval,
        sources: Set<String>?
    ) async throws -> [ListenGroup]
    /// When each artist (by stored name; "" for none) was first heard, over all history before `end`.
    func firstListens(before end: Date, sources: Set<String>?) async throws -> [String: Date]
    /// Listening by local day and by weekday and hour.
    func timeProfile(in interval: DateInterval, sources: Set<String>?, calendar: Calendar) async throws -> ListenTimeProfile
    /// Folds completed listens one local day at a time, oldest day first, so only a day's songs are in memory.
    func reduceCompletedDays<State: Sendable>(
        in interval: DateInterval,
        sources: Set<String>?,
        calendar: Calendar,
        initial: State,
        _ step: @escaping @Sendable (inout State, Date, [CompletedSongCount]) -> Void
    ) async throws -> State
    /// Bumps whenever a listen is stored, changed or removed, so a screen can tell its numbers are stale.
    var changeGeneration: Int { get }
}

extension ListeningHistoryRepository: ListeningTotalsReading {
    public var changeGeneration: Int { Self.generation.withLock { $0 } }

    public func trackTotals(in interval: DateInterval, sources: Set<String>?) async throws -> [ListenTrackTotal] {
        let keys = ["sourceCompositeKey", "trackKey", "title", "artistName", "albumName"]
        return try await groups(by: keys, matching: .all, in: interval, sources: sources)
            .compactMap { group in
                guard let source = group.values["sourceCompositeKey"],
                      let trackKey = group.values["trackKey"],
                      let title = group.values["title"] else { return nil }
                return ListenTrackTotal(
                    sourceCompositeKey: source,
                    trackKey: trackKey,
                    title: title,
                    artistName: group.values["artistName"],
                    albumName: group.values["albumName"],
                    seconds: group.seconds,
                    plays: group.plays
                )
            }
    }

    public func secondsTotals(in intervals: [DateInterval], sources: Set<String>?) async throws -> [TimeInterval] {
        try await coreDataStack.performBackgroundContext { context in
            try intervals.map { interval in
                try Self.sum("secondsListened", where: "secondsListened > 0", in: interval, sources: sources, context: context)
                    + Self.sum("duration", where: "secondsListened == 0", in: interval, sources: sources, context: context)
            }
        }
    }

    public func earliestListen(sources: Set<String>?) async throws -> Date? {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDListen.fetchRequest()
            request.predicate = sources.map { NSPredicate(format: "sourceCompositeKey IN %@", $0) }
            request.sortDescriptors = [NSSortDescriptor(key: "startedAt", ascending: true)]
            request.fetchLimit = 1
            return try context.fetch(request).first?.startedAt
        }
    }

    public func groups(
        by keys: [String],
        matching filter: ListenFilter,
        in interval: DateInterval,
        sources: Set<String>?
    ) async throws -> [ListenGroup] {
        try await coreDataStack.performBackgroundContext { context in
            let condition = filter.condition
            // Rows heard in Ensemble carry seconds; imported rows carry only the track duration.
            let heard = try Self.groupedRows(
                keys: keys, sum: "secondsListened", where: "secondsListened > 0 AND \(condition)",
                in: interval, sources: sources, context: context
            )
            let estimated = try Self.groupedRows(
                keys: keys, sum: "duration", where: "secondsListened == 0 AND \(condition)",
                in: interval, sources: sources, context: context
            )
            var byValues: [[String: String]: ListenGroup] = [:]
            for group in heard + estimated {
                let previous = byValues[group.values]
                byValues[group.values] = ListenGroup(
                    values: group.values,
                    seconds: group.seconds + (previous?.seconds ?? 0),
                    listens: group.listens + (previous?.listens ?? 0),
                    plays: group.plays + (previous?.plays ?? 0)
                )
            }
            return Array(byValues.values)
        }
    }

    public func firstListens(before end: Date, sources: Set<String>?) async throws -> [String: Date] {
        try await coreDataStack.performBackgroundContext { context in
            let request = NSFetchRequest<NSDictionary>(entityName: "CDListen")
            request.resultType = .dictionaryResultType
            request.predicate = Self.predicate("TRUEPREDICATE", from: nil, to: end, sources: sources)
            request.propertiesToGroupBy = ["artistName"]
            request.propertiesToFetch = [
                "artistName",
                Self.aggregate("first", function: "min:", of: "startedAt", type: .dateAttributeType),
            ]
            var firsts: [String: Date] = [:]
            for row in try context.fetch(request) {
                guard let first = row["first"] as? Date else { continue }
                firsts[(row["artistName"] as? String) ?? ""] = first
            }
            return firsts
        }
    }

    public func timeProfile(
        in interval: DateInterval,
        sources: Set<String>?,
        calendar: Calendar
    ) async throws -> ListenTimeProfile {
        try await coreDataStack.performBackgroundContext { context in
            var profile = ListenTimeProfile()
            let pageSize = 2_000
            var offset = 0
            while true {
                let request = NSFetchRequest<NSDictionary>(entityName: "CDListen")
                request.resultType = .dictionaryResultType
                request.predicate = Self.predicate("TRUEPREDICATE", from: interval.start, to: interval.end, sources: sources)
                request.propertiesToFetch = ["startedAt", "secondsListened", "duration"]
                request.sortDescriptors = [NSSortDescriptor(key: "startedAt", ascending: true), NSSortDescriptor(key: "id", ascending: true)]
                request.fetchOffset = offset
                request.fetchLimit = pageSize
                let page = try context.fetch(request)
                for row in page {
                    guard let start = row["startedAt"] as? Date else { continue }
                    let heard = (row["secondsListened"] as? Double) ?? 0
                    let seconds = heard > 0 ? heard : ((row["duration"] as? Double) ?? 0)
                    profile.daySeconds[calendar.startOfDay(for: start), default: 0] += seconds
                    let parts = calendar.dateComponents([.weekday, .hour], from: start)
                    if let weekday = parts.weekday, let hour = parts.hour {
                        profile.clockSeconds[(weekday - 1) * 24 + hour] += seconds
                    }
                }
                if page.count < pageSize { return profile }
                offset += pageSize
            }
        }
    }

    public func reduceCompletedDays<State: Sendable>(
        in interval: DateInterval,
        sources: Set<String>?,
        calendar: Calendar,
        initial: State,
        _ step: @escaping @Sendable (inout State, Date, [CompletedSongCount]) -> Void
    ) async throws -> State {
        try await coreDataStack.performBackgroundContext { context in
            var state = initial
            var currentDay: Date?
            var counts: [CompletedSongCount.Key: Int] = [:]
            func flush() {
                guard let day = currentDay, !counts.isEmpty else { return }
                step(&state, day, counts.map { CompletedSongCount(key: $0.key, plays: $0.value) })
                counts = [:]
            }
            let pageSize = 2_000
            var offset = 0
            while true {
                let request = NSFetchRequest<NSDictionary>(entityName: "CDListen")
                request.resultType = .dictionaryResultType
                request.predicate = Self.predicate("completed == YES", from: interval.start, to: interval.end, sources: sources)
                request.propertiesToFetch = ["startedAt", "sourceCompositeKey", "trackKey", "title", "artistName", "albumName"]
                request.sortDescriptors = [NSSortDescriptor(key: "startedAt", ascending: true), NSSortDescriptor(key: "id", ascending: true)]
                request.fetchOffset = offset
                request.fetchLimit = pageSize
                let page = try context.fetch(request)
                for row in page {
                    guard let start = row["startedAt"] as? Date,
                          let source = row["sourceCompositeKey"] as? String,
                          let trackKey = row["trackKey"] as? String,
                          let title = row["title"] as? String else { continue }
                    let day = calendar.startOfDay(for: start)
                    if day != currentDay {
                        flush()
                        currentDay = day
                    }
                    let key = CompletedSongCount.Key(
                        sourceCompositeKey: source, trackKey: trackKey, title: title,
                        artistName: row["artistName"] as? String, albumName: row["albumName"] as? String
                    )
                    counts[key, default: 0] += 1
                }
                if page.count < pageSize { break }
                offset += pageSize
            }
            flush()
            return state
        }
    }

    // MARK: - Queries

    private static func predicate(_ condition: String, in interval: DateInterval, sources: Set<String>?) -> NSPredicate {
        predicate(condition, from: interval.start, to: interval.end, sources: sources)
    }

    private static func predicate(_ condition: String, from start: Date?, to end: Date, sources: Set<String>?) -> NSPredicate {
        var format = "startedAt < %@ AND \(condition)"
        var arguments: [Any] = [end as NSDate]
        if let start {
            format += " AND startedAt >= %@"
            arguments.append(start as NSDate)
        }
        if let sources {
            format += " AND sourceCompositeKey IN %@"
            arguments.append(sources)
        }
        return NSPredicate(format: format, argumentArray: arguments)
    }

    private static func aggregate(
        _ name: String,
        function: String,
        of keyPath: String,
        type: NSAttributeType
    ) -> NSExpressionDescription {
        let description = NSExpressionDescription()
        description.name = name
        description.expression = NSExpression(forFunction: function, arguments: [NSExpression(forKeyPath: keyPath)])
        description.expressionResultType = type
        return description
    }

    private static func groupedRows(
        keys: [String],
        sum keyPath: String,
        where condition: String,
        in interval: DateInterval,
        sources: Set<String>?,
        context: NSManagedObjectContext
    ) throws -> [ListenGroup] {
        let request = NSFetchRequest<NSDictionary>(entityName: "CDListen")
        request.resultType = .dictionaryResultType
        request.predicate = predicate(condition, in: interval, sources: sources)
        request.propertiesToGroupBy = keys + ["completed"]
        request.propertiesToFetch = keys + ["completed"] + [
            aggregate("seconds", function: "sum:", of: keyPath, type: .doubleAttributeType),
            aggregate("rows", function: "count:", of: "id", type: .integer64AttributeType),
        ]
        return try context.fetch(request).map { row in
            var values: [String: String] = [:]
            for key in keys {
                if let text = row[key] as? String {
                    values[key] = text
                } else if let number = row[key] as? NSNumber {
                    values[key] = number.stringValue
                }
            }
            let rows = (row["rows"] as? Int) ?? 0
            let completed = (row["completed"] as? Bool) ?? false
            return ListenGroup(
                values: values, seconds: (row["seconds"] as? Double) ?? 0,
                listens: rows, plays: completed ? rows : 0
            )
        }
    }

    private static func sum(
        _ keyPath: String,
        where condition: String,
        in interval: DateInterval,
        sources: Set<String>?,
        context: NSManagedObjectContext
    ) throws -> TimeInterval {
        let request = NSFetchRequest<NSDictionary>(entityName: "CDListen")
        request.resultType = .dictionaryResultType
        request.predicate = predicate(condition, in: interval, sources: sources)
        request.propertiesToFetch = [aggregate("total", function: "sum:", of: keyPath, type: .doubleAttributeType)]
        return (try context.fetch(request).first?["total"] as? Double) ?? 0
    }
}
