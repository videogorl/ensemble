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

/// Range questions over the listening log, answered by grouped fetches so no query loads rows.
public protocol ListeningTotalsReading: Sendable {
    /// One total per stored track (and title spelling) listened to in the interval, in no order.
    func trackTotals(in interval: DateInterval, sourceCompositeKey: String?) async throws -> [ListenTrackTotal]
    /// Time listened in each interval, in the order given.
    func secondsTotals(in intervals: [DateInterval], sourceCompositeKey: String?) async throws -> [TimeInterval]
    /// When the first listen started.
    func earliestListen(sourceCompositeKey: String?) async throws -> Date?
}

extension ListeningHistoryRepository: ListeningTotalsReading {
    public func trackTotals(in interval: DateInterval, sourceCompositeKey: String?) async throws -> [ListenTrackTotal] {
        try await coreDataStack.performBackgroundContext { context in
            // Rows heard in Ensemble carry seconds; imported rows carry only the track duration.
            let heard = try Self.groupedTotals(
                sum: "secondsListened", where: "secondsListened > 0", in: interval, source: sourceCompositeKey, context: context
            )
            let estimated = try Self.groupedTotals(
                sum: "duration", where: "secondsListened == 0", in: interval, source: sourceCompositeKey, context: context
            )
            return Self.merged(heard + estimated)
        }
    }

    public func secondsTotals(in intervals: [DateInterval], sourceCompositeKey: String?) async throws -> [TimeInterval] {
        try await coreDataStack.performBackgroundContext { context in
            try intervals.map { interval in
                try Self.sum("secondsListened", where: "secondsListened > 0", in: interval, source: sourceCompositeKey, context: context)
                    + Self.sum("duration", where: "secondsListened == 0", in: interval, source: sourceCompositeKey, context: context)
            }
        }
    }

    public func earliestListen(sourceCompositeKey: String?) async throws -> Date? {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDListen.fetchRequest()
            request.predicate = sourceCompositeKey.map { NSPredicate(format: "sourceCompositeKey == %@", $0) }
            request.sortDescriptors = [NSSortDescriptor(key: "startedAt", ascending: true)]
            request.fetchLimit = 1
            return try context.fetch(request).first?.startedAt
        }
    }

    private static let groupKeys = ["sourceCompositeKey", "trackKey", "title", "artistName", "albumName", "completed"]

    private static func predicate(_ condition: String, in interval: DateInterval, source: String?) -> NSPredicate {
        var format = "startedAt >= %@ AND startedAt < %@ AND \(condition)"
        var arguments: [Any] = [interval.start as NSDate, interval.end as NSDate]
        if let source {
            format += " AND sourceCompositeKey == %@"
            arguments.append(source)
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

    private static func groupedTotals(
        sum keyPath: String,
        where condition: String,
        in interval: DateInterval,
        source: String?,
        context: NSManagedObjectContext
    ) throws -> [ListenTrackTotal] {
        let request = NSFetchRequest<NSDictionary>(entityName: "CDListen")
        request.resultType = .dictionaryResultType
        request.predicate = predicate(condition, in: interval, source: source)
        request.propertiesToGroupBy = groupKeys
        request.propertiesToFetch = groupKeys + [
            aggregate("seconds", function: "sum:", of: keyPath, type: .doubleAttributeType),
            aggregate("rows", function: "count:", of: "id", type: .integer64AttributeType),
        ]
        return try context.fetch(request).compactMap { row in
            guard let source = row["sourceCompositeKey"] as? String,
                  let trackKey = row["trackKey"] as? String,
                  let title = row["title"] as? String else { return nil }
            let completed = (row["completed"] as? Bool) ?? false
            return ListenTrackTotal(
                sourceCompositeKey: source,
                trackKey: trackKey,
                title: title,
                artistName: row["artistName"] as? String,
                albumName: row["albumName"] as? String,
                seconds: (row["seconds"] as? Double) ?? 0,
                plays: completed ? (row["rows"] as? Int) ?? 0 : 0
            )
        }
    }

    /// The groups differ by `completed` and by which query found them; one total per track and spelling.
    private static func merged(_ groups: [ListenTrackTotal]) -> [ListenTrackTotal] {
        var byKey: [String: ListenTrackTotal] = [:]
        for group in groups {
            let key = [group.sourceCompositeKey, group.trackKey, group.title, group.artistName ?? "", group.albumName ?? ""]
                .joined(separator: "\u{1F}")
            if let existing = byKey[key] {
                byKey[key] = ListenTrackTotal(
                    sourceCompositeKey: group.sourceCompositeKey,
                    trackKey: group.trackKey,
                    title: group.title,
                    artistName: group.artistName,
                    albumName: group.albumName,
                    seconds: existing.seconds + group.seconds,
                    plays: existing.plays + group.plays
                )
            } else {
                byKey[key] = group
            }
        }
        return Array(byKey.values)
    }

    private static func sum(
        _ keyPath: String,
        where condition: String,
        in interval: DateInterval,
        source: String?,
        context: NSManagedObjectContext
    ) throws -> TimeInterval {
        let request = NSFetchRequest<NSDictionary>(entityName: "CDListen")
        request.resultType = .dictionaryResultType
        request.predicate = predicate(condition, in: interval, source: source)
        request.propertiesToFetch = [aggregate("total", function: "sum:", of: keyPath, type: .doubleAttributeType)]
        return (try context.fetch(request).first?["total"] as? Double) ?? 0
    }
}
