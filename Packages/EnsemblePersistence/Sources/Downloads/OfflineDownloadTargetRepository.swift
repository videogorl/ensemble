import CoreData
import Foundation

public struct OfflineTrackReference: Hashable, Sendable, Codable {
    public let trackRatingKey: String
    public let trackSourceCompositeKey: String

    public init(trackRatingKey: String, trackSourceCompositeKey: String) {
        self.trackRatingKey = trackRatingKey
        self.trackSourceCompositeKey = trackSourceCompositeKey
    }

    public var membershipID: String {
        "\(trackSourceCompositeKey)|\(trackRatingKey)"
    }
}

public protocol OfflineDownloadTargetRepositoryProtocol: Sendable {
    func fetchTargets() async throws -> [CDOfflineDownloadTarget]
    func fetchTarget(key: String) async throws -> CDOfflineDownloadTarget?

    func upsertTarget(
        key: String,
        kind: CDOfflineDownloadTarget.Kind,
        ratingKey: String?,
        sourceCompositeKey: String?,
        displayName: String?,
        cloudAccount: String?
    ) async throws -> CDOfflineDownloadTarget

    func updateTarget(
        key: String,
        status: CDOfflineDownloadTarget.Status,
        totalTrackCount: Int,
        completedTrackCount: Int,
        progress: Float,
        lastError: String?
    ) async throws

    func deleteTarget(key: String) async throws

    /// Delete all targets whose sourceCompositeKey matches the given key.
    func deleteTargets(forSourceCompositeKey sourceKey: String) async throws

    /// Delete all targets and their memberships.
    func deleteAllTargets() async throws

    func fetchTrackReferences(targetKey: String) async throws -> [OfflineTrackReference]

    func replaceMemberships(targetKey: String, trackReferences: [OfflineTrackReference]) async throws

    func fetchKeyedTrackReferences(targetKey: String) async throws -> [String: OfflineTrackReference]

    func replaceMemberships(targetKey: String, keyedReferences: [String: OfflineTrackReference]) async throws

    func cloudAccount(ofTarget key: String) async throws -> String?

    func hasAnyMembership(for reference: OfflineTrackReference) async throws -> Bool
    func membershipCount(for reference: OfflineTrackReference) async throws -> Int
    /// Returns only references that are not present in any offline target.
    func unreferencedTrackReferences(
        from references: [OfflineTrackReference]
    ) async throws -> [OfflineTrackReference]

    /// Returns target keys for all targets that contain the given track reference.
    func fetchTargetKeys(containing reference: OfflineTrackReference) async throws -> [String]

    /// Returns the total duration (in milliseconds) of all unique tracks across all download targets.
    func totalTrackDurationMs() async throws -> Int64
}

public extension OfflineDownloadTargetRepositoryProtocol {
    func upsertTarget(
        key: String,
        kind: CDOfflineDownloadTarget.Kind,
        ratingKey: String?,
        sourceCompositeKey: String?,
        displayName: String?
    ) async throws -> CDOfflineDownloadTarget {
        try await upsertTarget(
            key: key, kind: kind, ratingKey: ratingKey, sourceCompositeKey: sourceCompositeKey,
            displayName: displayName, cloudAccount: nil)
    }

    func unreferencedTrackReferences(
        from references: [OfflineTrackReference]
    ) async throws -> [OfflineTrackReference] {
        var result: [OfflineTrackReference] = []
        for reference in references where try await membershipCount(for: reference) == 0 {
            result.append(reference)
        }
        return result
    }
}

public final class OfflineDownloadTargetRepository: OfflineDownloadTargetRepositoryProtocol, @unchecked Sendable {
    private let coreDataStack: CoreDataStack

    public init(coreDataStack: CoreDataStack = .shared) {
        self.coreDataStack = coreDataStack
    }

    public func fetchTargets() async throws -> [CDOfflineDownloadTarget] {
        try await coreDataStack.performViewContext { context in
            let request = CDOfflineDownloadTarget.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]
            return try context.fetch(request)
        }
    }

    public func fetchTarget(key: String) async throws -> CDOfflineDownloadTarget? {
        try await coreDataStack.performViewContext { context in
            let request = CDOfflineDownloadTarget.fetchRequest()
            request.predicate = NSPredicate(format: "key == %@", key)
            request.fetchLimit = 1
            return try context.fetch(request).first
        }
    }

    public func upsertTarget(
        key: String,
        kind: CDOfflineDownloadTarget.Kind,
        ratingKey: String?,
        sourceCompositeKey: String?,
        displayName: String?,
        cloudAccount: String?
    ) async throws -> CDOfflineDownloadTarget {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDOfflineDownloadTarget.fetchRequest()
            request.predicate = NSPredicate(format: "key == %@", key)
            let existing = try context.fetch(request).first
            let target = existing ?? CDOfflineDownloadTarget(context: context)

            target.key = key
            target.targetKind = kind
            target.ratingKey = ratingKey
            target.sourceCompositeKey = sourceCompositeKey
            target.displayName = displayName
            target.updatedAt = Date()
            if target.createdAt == nil {
                target.createdAt = Date()
                target.cloudAccount = cloudAccount
            }
            if target.status == nil {
                target.targetStatus = .pending
            }

            try context.save()
        }

        return try await coreDataStack.performViewContext { mainContext in
            let mainRequest = CDOfflineDownloadTarget.fetchRequest()
            mainRequest.predicate = NSPredicate(format: "key == %@", key)
            mainRequest.fetchLimit = 1
            guard let target = try mainContext.fetch(mainRequest).first else {
                throw NSError(domain: "OfflineDownloadTargetRepository", code: 1)
            }
            return target
        }
    }

    public func updateTarget(
        key: String,
        status: CDOfflineDownloadTarget.Status,
        totalTrackCount: Int,
        completedTrackCount: Int,
        progress: Float,
        lastError: String?
    ) async throws {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDOfflineDownloadTarget.fetchRequest()
            request.predicate = NSPredicate(format: "key == %@", key)
            request.fetchLimit = 1

            if let target = try context.fetch(request).first {
                target.targetStatus = status
                target.totalTrackCount = Int32(totalTrackCount)
                target.completedTrackCount = Int32(completedTrackCount)
                target.progress = progress
                target.lastError = lastError
                target.updatedAt = Date()
                try context.save()
            }
        }
    }

    public func deleteTarget(key: String) async throws {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDOfflineDownloadTarget.fetchRequest()
            request.predicate = NSPredicate(format: "key == %@", key)
            request.fetchLimit = 1
            if let target = try context.fetch(request).first {
                context.delete(target)
                try context.save()
            }
        }
    }

    public func deleteTargets(forSourceCompositeKey sourceKey: String) async throws {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDOfflineDownloadTarget.fetchRequest()
            request.predicate = NSPredicate(format: "sourceCompositeKey == %@", sourceKey)
            let targets = try context.fetch(request)

            // Delete memberships then targets
            for target in targets {
                if let memberships = target.memberships as? Set<CDOfflineDownloadMembership> {
                    for membership in memberships {
                        context.delete(membership)
                    }
                }
                context.delete(target)
            }

            if context.hasChanges {
                try context.save()
            }
        }
    }

    public func countTargets(forSourceCompositeKey sourceKey: String) async throws -> Int {
        try await coreDataStack.performBackgroundContext { context in
            let request = NSFetchRequest<NSFetchRequestResult>(entityName: "CDOfflineDownloadTarget")
            request.predicate = NSPredicate(format: "sourceCompositeKey == %@", sourceKey)
            return try context.count(for: request)
        }
    }

    public func countAllTargets() async throws -> Int {
        try await coreDataStack.performBackgroundContext { context in
            let request = NSFetchRequest<NSFetchRequestResult>(entityName: "CDOfflineDownloadTarget")
            return try context.count(for: request)
        }
    }

    public func deleteAllTargets() async throws {
        try await coreDataStack.performBackgroundContext { context in
            // Delete all memberships
            let membershipRequest = CDOfflineDownloadMembership.fetchRequest()
            let memberships = try context.fetch(membershipRequest)
            for membership in memberships {
                context.delete(membership)
            }

            // Delete all targets
            let targetRequest = CDOfflineDownloadTarget.fetchRequest()
            let targets = try context.fetch(targetRequest)
            for target in targets {
                context.delete(target)
            }

            if context.hasChanges {
                try context.save()
            }
        }
    }

    /// Returns the target's references ordered by source then rating key, the order
    /// `DownloadTargetReconciler` builds its resolved list in. The order is applied here, not
    /// with a sort descriptor, because an unindexed ORDER BY made SQLite spill a temp file per call.
    public func fetchTrackReferences(targetKey: String) async throws -> [OfflineTrackReference] {
        try await coreDataStack.performBackgroundContext { context in
            let request = NSFetchRequest<NSDictionary>(entityName: "CDOfflineDownloadMembership")
            request.resultType = .dictionaryResultType
            request.predicate = NSPredicate(format: "targetKey == %@", targetKey)
            request.propertiesToFetch = ["trackRatingKey", "trackSourceCompositeKey"]
            return Set(
                try context.fetch(request).compactMap { row -> OfflineTrackReference? in
                guard let ratingKey = row["trackRatingKey"] as? String,
                      let sourceCompositeKey = row["trackSourceCompositeKey"] as? String else { return nil }
                return OfflineTrackReference(trackRatingKey: ratingKey, trackSourceCompositeKey: sourceCompositeKey)
                }
            )
            .sorted {
                if $0.trackSourceCompositeKey != $1.trackSourceCompositeKey {
                    return $0.trackSourceCompositeKey < $1.trackSourceCompositeKey
                }
                return $0.trackRatingKey < $1.trackRatingKey
            }
        }
    }

    public func replaceMemberships(targetKey: String, trackReferences: [OfflineTrackReference]) async throws {
        try await replaceMemberships(
            targetKey: targetKey,
            keyedReferences: Dictionary(trackReferences.map { ($0.membershipID, $0) }) { first, _ in first }
        )
    }

    public func cloudAccount(ofTarget key: String) async throws -> String? {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDOfflineDownloadTarget.fetchRequest()
            request.predicate = NSPredicate(format: "key == %@", key)
            request.fetchLimit = 1
            return try context.fetch(request).first?.cloudAccount
        }
    }

    public func fetchKeyedTrackReferences(targetKey: String) async throws -> [String: OfflineTrackReference] {
        let prefix = membershipID(targetKey: targetKey, key: "")
        return try await coreDataStack.performBackgroundContext { context in
            let request = NSFetchRequest<NSDictionary>(entityName: "CDOfflineDownloadMembership")
            request.resultType = .dictionaryResultType
            request.predicate = NSPredicate(format: "targetKey == %@", targetKey)
            request.propertiesToFetch = ["id", "trackRatingKey", "trackSourceCompositeKey"]
            var references: [String: OfflineTrackReference] = [:]
            for row in try context.fetch(request) {
                guard let id = row["id"] as? String, id.hasPrefix(prefix),
                    let ratingKey = row["trackRatingKey"] as? String,
                    let sourceCompositeKey = row["trackSourceCompositeKey"] as? String
                else { continue }
                references[String(id.dropFirst(prefix.count))] = OfflineTrackReference(
                    trackRatingKey: ratingKey, trackSourceCompositeKey: sourceCompositeKey
                )
            }
            return references
        }
    }

    public func replaceMemberships(targetKey: String, keyedReferences: [String: OfflineTrackReference]) async throws {
        let trackReferences = keyedReferences
        try await coreDataStack.performBackgroundContext { context in
            // Use merge-by-property policy to handle concurrent writes from
            // different targets referencing the same CDTrack objects.
            context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

            do {
                try self.performReplaceMemberships(
                    targetKey: targetKey,
                    trackReferences: trackReferences,
                    context: context
                )
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && (error.code == NSManagedObjectMergeError || error.code == NSManagedObjectConstraintMergeError) {
                // Single retry on merge conflict
                context.rollback()
                do {
                    try self.performReplaceMemberships(
                        targetKey: targetKey,
                        trackReferences: trackReferences,
                        context: context
                    )
                } catch {
                    throw error
                }
            } catch {
                throw error
            }
        }
    }

    /// Core membership replacement logic, extracted for retry support.
    private func performReplaceMemberships(
        targetKey: String,
        trackReferences: [String: OfflineTrackReference],
        context: NSManagedObjectContext
    ) throws {
        let targetRequest = CDOfflineDownloadTarget.fetchRequest()
        targetRequest.predicate = NSPredicate(format: "key == %@", targetKey)
        targetRequest.fetchLimit = 1

        guard let target = try context.fetch(targetRequest).first else {
            throw NSError(domain: "OfflineDownloadTargetRepository", code: 2)
        }

        let membershipRequest = CDOfflineDownloadMembership.fetchRequest()
        membershipRequest.predicate = NSPredicate(format: "targetKey == %@", targetKey)
        let existingMemberships = try context.fetch(membershipRequest)
        let existingByID = Dictionary(uniqueKeysWithValues: existingMemberships.map { ($0.id, $0) })

        let incomingMembershipIDs = Set(trackReferences.keys.map { self.membershipID(targetKey: targetKey, key: $0) })

        for membership in existingMemberships where !incomingMembershipIDs.contains(membership.id) {
            context.delete(membership)
        }

        let tracksByReference = try resolveTracks(
            references: Array(Set(trackReferences.values)),
            in: context
        )

        for (key, reference) in trackReferences.sorted(by: { $0.key < $1.key }) {
            let id = self.membershipID(targetKey: targetKey, key: key)
            let membership = existingByID[id] ?? CDOfflineDownloadMembership(context: context)
            membership.id = id
            membership.targetKey = targetKey
            membership.trackRatingKey = reference.trackRatingKey
            membership.trackSourceCompositeKey = reference.trackSourceCompositeKey
            membership.createdAt = membership.createdAt ?? Date()
            membership.target = target
            membership.track = tracksByReference[reference]
        }

        target.updatedAt = Date()
        try context.save()
    }

    public func hasAnyMembership(for reference: OfflineTrackReference) async throws -> Bool {
        try await membershipCount(for: reference) > 0
    }

    public func membershipCount(for reference: OfflineTrackReference) async throws -> Int {
        try await coreDataStack.performViewContext { context in
            let request = CDOfflineDownloadMembership.fetchRequest()
            request.predicate = NSPredicate(
                format: "trackRatingKey == %@ AND trackSourceCompositeKey == %@",
                reference.trackRatingKey,
                reference.trackSourceCompositeKey
            )
            return try context.count(for: request)
        }
    }

    public func unreferencedTrackReferences(
        from references: [OfflineTrackReference]
    ) async throws -> [OfflineTrackReference] {
        let uniqueReferences = Array(Set(references))
        guard !uniqueReferences.isEmpty else { return [] }

        return try await coreDataStack.performBackgroundContext { context in
            var referenced = Set<OfflineTrackReference>()
            let grouped = Dictionary(grouping: uniqueReferences, by: \.trackSourceCompositeKey)

            for (sourceKey, sourceReferences) in grouped {
                let ratingKeys = sourceReferences.map(\.trackRatingKey)
                for start in stride(from: 0, to: ratingKeys.count, by: 500) {
                    let batch = Array(ratingKeys[start..<min(start + 500, ratingKeys.count)])
                    let request = CDOfflineDownloadMembership.fetchRequest()
                    request.predicate = NSPredicate(
                        format: "trackSourceCompositeKey == %@ AND trackRatingKey IN %@",
                        sourceKey,
                        batch
                    )
                    for membership in try context.fetch(request) {
                        referenced.insert(
                            OfflineTrackReference(
                                trackRatingKey: membership.trackRatingKey,
                                trackSourceCompositeKey: membership.trackSourceCompositeKey
                            )
                        )
                    }
                    context.reset()
                }
            }

            return uniqueReferences.filter { !referenced.contains($0) }
        }
    }

    public func fetchTargetKeys(containing reference: OfflineTrackReference) async throws -> [String] {
        try await coreDataStack.performViewContext { context in
            let request = CDOfflineDownloadMembership.fetchRequest()
            request.predicate = NSPredicate(
                format: "trackRatingKey == %@ AND trackSourceCompositeKey == %@",
                reference.trackRatingKey,
                reference.trackSourceCompositeKey
            )
            let memberships = try context.fetch(request)
            return memberships.map(\.targetKey)
        }
    }

    private func resolveTracks(
        references: [OfflineTrackReference],
        in context: NSManagedObjectContext
    ) throws -> [OfflineTrackReference: CDTrack] {
        var result: [OfflineTrackReference: CDTrack] = [:]
        let grouped = Dictionary(grouping: references, by: \.trackSourceCompositeKey)

        for (sourceKey, sourceReferences) in grouped {
            let ratingKeys = sourceReferences.map(\.trackRatingKey)
            for start in stride(from: 0, to: ratingKeys.count, by: 500) {
                let batch = Array(ratingKeys[start..<min(start + 500, ratingKeys.count)])
                let request = CDTrack.fetchRequest()
                request.predicate = NSPredicate(
                    format: "sourceCompositeKey == %@ AND ratingKey IN %@",
                    sourceKey,
                    batch
                )

                for track in try context.fetch(request) {
                    result[
                        OfflineTrackReference(
                            trackRatingKey: track.ratingKey,
                            trackSourceCompositeKey: sourceKey
                        )
                    ] = track
                }
            }
        }

        return result
    }

    public func totalTrackDurationMs() async throws -> Int64 {
        try await coreDataStack.performViewContext { context in
            // Get distinct track ratingKey+source pairs to avoid counting shared tracks multiple times
            let membershipRequest = CDOfflineDownloadMembership.fetchRequest()
            let memberships = try context.fetch(membershipRequest)

            var seenTrackKeys = Set<String>()
            var totalDuration: Int64 = 0

            for membership in memberships {
                let trackKey = "\(membership.trackSourceCompositeKey)|\(membership.trackRatingKey)"
                guard !seenTrackKeys.contains(trackKey) else { continue }
                seenTrackKeys.insert(trackKey)

                if let track = membership.track {
                    totalDuration += track.duration
                }
            }
            return totalDuration
        }
    }

    private func membershipID(targetKey: String, key: String) -> String {
        "\(targetKey)|\(key)"
    }
}
