import CoreData
import Foundation

extension LibraryRepository {
    // MARK: - Tracks

    private func fetchTracks(configure: @escaping (NSFetchRequest<CDTrack>) -> Void) async throws -> [CDTrack] {
        try await withCheckedThrowingContinuation { continuation in
            let context = coreDataStack.viewContext
            context.perform {
                let request = CDTrack.fetchRequest()
                configure(request)
                do {
                    continuation.resume(returning: try context.fetch(request))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func fetchTracks() async throws -> [CDTrack] {
        try await fetchTracks { request in
            request.sortDescriptors = [
                NSSortDescriptor(key: "title", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:)))
            ]
            request.relationshipKeyPathsForPrefetching = ["album", "album.artist"]
        }
    }

    public func fetchTracks(forSource sourceCompositeKey: String) async throws -> [CDTrack] {
        try await fetchTracks { request in
            request.predicate = NSPredicate(format: "sourceCompositeKey == %@", sourceCompositeKey)
            request.sortDescriptors = [
                NSSortDescriptor(key: "artistName", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:))),
                NSSortDescriptor(key: "albumName", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:))),
                NSSortDescriptor(key: "discNumber", ascending: true),
                NSSortDescriptor(key: "trackNumber", ascending: true)
            ]
            request.fetchBatchSize = 50
            request.relationshipKeyPathsForPrefetching = ["album", "album.artist"]
        }
    }

    /// Reads the track identities once, then hydrates them in batches by identity. A sync that writes between
    /// batches cannot make a row repeat or be skipped; rows deleted in the meantime are dropped, and rows
    /// inserted in the meantime wait for the next read.
    public func mapTracks<Value: Sendable>(
        forSources sourceCompositeKeys: Set<String>,
        batchSize: Int,
        _ transform: @escaping @Sendable (CDTrack) -> Value?
    ) async throws -> [Value] {
        let context = coreDataStack.newBackgroundContext()
        let ids = try await trackIDs(in: context) {
            NSPredicate(format: "sourceCompositeKey IN %@", Array(sourceCompositeKeys))
        }
        return try await mapTracks(ids, in: context, batchSize: batchSize, transform)
    }

    public func mapTrackCandidates<Value: Sendable>(
        for requests: [TrackCandidateRequest],
        inSources sourceCompositeKeys: Set<String>,
        batchSize: Int,
        _ transform: @escaping @Sendable (CDTrack, Range<Int>) -> Value?
    ) async throws -> [Value] {
        guard !requests.isEmpty, !sourceCompositeKeys.isEmpty else { return [] }
        let idContext = coreDataStack.newBackgroundContext()
        let hydrationContext = coreDataStack.newBackgroundContext()
        // Page over a stable set of IDs while still dropping rows deleted before hydration.
        try await idContext.perform { try idContext.setQueryGenerationFrom(.current) }
        let pageSize = max(batchSize, 1)
        var values: [Value] = []
        for chunk in TrackCandidateRequest.chunks(of: requests) {
            let candidates = Array(requests[chunk])
            var offset = 0
            while true {
                try Task.checkCancellation()
                let ids = try await trackIDs(in: idContext, limit: pageSize, offset: offset) {
                    TrackCandidateRequest.predicate(for: candidates, inSources: sourceCompositeKeys)
                }
                if ids.isEmpty { break }
                values += try await mapTrackBatch(ids, in: hydrationContext) { transform($0, chunk) }
                if ids.count < pageSize { break }
                offset += ids.count
            }
        }
        return values
    }

    /// The IDs of the rows `predicate` matches, or none when it returns nil.
    private func trackIDs(
        in context: NSManagedObjectContext,
        limit: Int = 0,
        offset: Int = 0,
        matching predicate: @escaping @Sendable () -> NSPredicate?
    ) async throws -> [NSManagedObjectID] {
        try await context.perform {
            guard let predicate = predicate() else { return [] }
            let request = CDTrack.fetchRequest() as! NSFetchRequest<NSFetchRequestResult>
            request.resultType = .managedObjectIDResultType
            request.includesPropertyValues = false
            request.predicate = predicate
            request.fetchLimit = limit
            request.fetchOffset = offset
            request.sortDescriptors = [
                NSSortDescriptor(key: "sourceCompositeKey", ascending: true),
                NSSortDescriptor(key: "ratingKey", ascending: true)
            ]
            return try context.fetch(request) as? [NSManagedObjectID] ?? []
        }
    }

    private func mapTracks<Value: Sendable>(
        _ ids: [NSManagedObjectID],
        in context: NSManagedObjectContext,
        batchSize: Int,
        _ transform: @escaping @Sendable (CDTrack) -> Value?
    ) async throws -> [Value] {
        var values: [Value] = []
        values.reserveCapacity(ids.count)
        let batchSize = max(batchSize, 1)
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = Array(ids[start..<min(start + batchSize, ids.count)])
            values += try await mapTrackBatch(batch, in: context, transform)
        }
        return values
    }

    /// Release the hydrated rows after mapping so only the returned values accumulate.
    private func mapTrackBatch<Value: Sendable>(
        _ ids: [NSManagedObjectID],
        in context: NSManagedObjectContext,
        _ transform: @escaping @Sendable (CDTrack) -> Value?
    ) async throws -> [Value] {
        try Task.checkCancellation()
        return try await context.perform {
            defer { context.reset() }
            let request = CDTrack.fetchRequest()
            request.predicate = NSPredicate(format: "SELF IN %@", ids)
            request.relationshipKeyPathsForPrefetching = ["album", "album.artist"]
            let rowsByID = Dictionary(
                try context.fetch(request).map { ($0.objectID, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            return ids.compactMap { rowsByID[$0].flatMap(transform) }
        }
    }

    public func fetchTracksBatch(forReferences references: [OfflineTrackReference]) async throws -> [String: CDTrack] {
        guard !references.isEmpty else { return [:] }
        return try await withCheckedThrowingContinuation { continuation in
            let context = coreDataStack.viewContext
            context.perform {
                do {
                    let ratingKeys = Array(Set(references.map(\.trackRatingKey)))
                    let request = CDTrack.fetchRequest()
                    request.predicate = NSPredicate(format: "ratingKey IN %@", ratingKeys)
                    request.relationshipKeyPathsForPrefetching = ["album", "album.artist"]

                    let requestedKeys = Set(references.map(\.membershipID))
                    let tracks = try context.fetch(request)
                    var result: [String: CDTrack] = [:]
                    result.reserveCapacity(min(tracks.count, requestedKeys.count))
                    for track in tracks {
                        guard let sourceCompositeKey = track.sourceCompositeKey else { continue }
                        let key = "\(sourceCompositeKey)|\(track.ratingKey)"
                        guard requestedKeys.contains(key) else { continue }
                        result[key] = track
                    }
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func fetchTrackStatsBySource(sourceCompositeKeys: Set<String>) async throws -> [String: TrackSourceStats] {
        guard !sourceCompositeKeys.isEmpty else { return [:] }
        return try await coreDataStack.performBackgroundContext { context in
            let request = NSFetchRequest<NSDictionary>(entityName: "CDTrack")
            request.resultType = .dictionaryResultType
            request.predicate = NSPredicate(format: "sourceCompositeKey IN %@", Array(sourceCompositeKeys))
            request.propertiesToFetch = ["sourceCompositeKey", "duration"]

            let rows = try context.fetch(request)
            var result: [String: TrackSourceStats] = [:]
            result.reserveCapacity(sourceCompositeKeys.count)
            for row in rows {
                guard let sourceCompositeKey = row["sourceCompositeKey"] as? String else { continue }
                let durationMs = (row["duration"] as? NSNumber)?.int64Value ?? 0
                let current = result[sourceCompositeKey] ?? TrackSourceStats(trackCount: 0, totalDurationMs: 0)
                result[sourceCompositeKey] = TrackSourceStats(
                    trackCount: current.trackCount + 1,
                    totalDurationMs: current.totalDurationMs + durationMs
                )
            }
            return result
        }
    }

    public func countTracks(sourceCompositeKeys: Set<String>?) async throws -> Int {
        guard sourceCompositeKeys?.isEmpty != true else { return 0 }
        return try await withCheckedThrowingContinuation { continuation in
            let context = coreDataStack.viewContext
            context.perform {
                let request = CDTrack.fetchRequest()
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

    public func countTracks(forSource sourceCompositeKey: String) async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            let context = coreDataStack.viewContext
            context.perform {
                let request = CDTrack.fetchRequest()
                request.predicate = NSPredicate(format: "sourceCompositeKey == %@", sourceCompositeKey)
                do {
                    continuation.resume(returning: try context.count(for: request))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func fetchSiriEligibleTracks() async throws -> [CDTrack] {
        try await fetchTracks { request in
            // Explicit provider favorite wins; legacy tracks continue to derive favorites from rating.
            request.predicate = NSPredicate(
                format: "isFavorite == YES OR (isFavorite == nil AND rating >= 8) OR playCount > 0 OR lastPlayed != nil"
            )
            request.sortDescriptors = [
                NSSortDescriptor(key: "lastPlayed", ascending: false),
                NSSortDescriptor(key: "playCount", ascending: false),
                NSSortDescriptor(key: "rating", ascending: false)
            ]
            request.fetchLimit = 2000
            request.relationshipKeyPathsForPrefetching = ["album"]
        }
    }

    public func fetchTracks(forAlbum albumRatingKey: String, sourceCompositeKey: String) async throws -> [CDTrack] {
        try await fetchTracks { request in
            request.predicate = NSPredicate(
                format: "album.ratingKey == %@ AND sourceCompositeKey == %@",
                albumRatingKey,
                sourceCompositeKey
            )
            request.sortDescriptors = [
                NSSortDescriptor(key: "discNumber", ascending: true),
                NSSortDescriptor(key: "trackNumber", ascending: true)
            ]
            request.relationshipKeyPathsForPrefetching = ["album", "album.artist"]
        }
    }

    public func fetchTracks(forArtist artistRatingKey: String, sourceCompositeKey: String) async throws -> [CDTrack] {
        try await fetchTracks { request in
            request.predicate = NSPredicate(
                format: "album.artist.ratingKey == %@ AND sourceCompositeKey == %@",
                artistRatingKey,
                sourceCompositeKey
            )
            request.sortDescriptors = [
                NSSortDescriptor(key: "album.year", ascending: false),
                NSSortDescriptor(key: "album.title", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:))),
                NSSortDescriptor(key: "discNumber", ascending: true),
                NSSortDescriptor(key: "trackNumber", ascending: true)
            ]
            request.fetchBatchSize = 50
            request.relationshipKeyPathsForPrefetching = ["album", "album.artist"]
        }
    }

    public func mapFavoriteTracks<Value: Sendable>(
        _ transform: @escaping @Sendable ([CDTrack]) -> [Value]
    ) async throws -> [Value] {
        try await coreDataStack.performBackgroundContext { context in
            let request = CDTrack.fetchRequest()
            request.predicate = Self.favoriteTrackPredicate
            request.sortDescriptors = [
                NSSortDescriptor(
                    key: "title", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:)))
            ]
            request.fetchBatchSize = 512
            request.relationshipKeyPathsForPrefetching = ["album", "album.artist", "download"]
            return try transform(context.fetch(request))
        }
    }

    public func fetchFavoriteTracks() async throws -> [CDTrack] {
        try await fetchTracks { request in
            // Rating 8+ is 4+ stars
            request.predicate = Self.favoriteTrackPredicate
            request.sortDescriptors = [
                NSSortDescriptor(key: "title", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:)))
            ]
        }
    }
    public func fetchFavoriteTracksSnapshot() throws -> [CDTrack] {
        let context = coreDataStack.viewContext
        var result: Result<[CDTrack], Error>!
        context.performAndWait {
            let request = CDTrack.fetchRequest()
            request.predicate = Self.favoriteTrackPredicate
            request.sortDescriptors = [
                NSSortDescriptor(
                    key: "title",
                    ascending: true,
                    selector: #selector(NSString.localizedCaseInsensitiveCompare(_:))
                )
            ]
            result = Result { try context.fetch(request) }
        }
        return try result.get()
    }

    // Matches `MediaRating`, which this package can't import.
    private static var favoriteTrackPredicate: NSPredicate {
        NSPredicate(format: "isFavorite == YES OR (isFavorite == nil AND rating >= 8)")
    }

    public func fetchTrack(ratingKey: String, sourceCompositeKey: String?) async throws -> CDTrack? {
        guard let sourceCompositeKey else { return nil }
        return try await coreDataStack.performViewContext { context in
            let request = CDTrack.fetchRequest()
            request.predicate = RepositoryPredicates.ratingKey(
                ratingKey,
                sourceCompositeKey: sourceCompositeKey
            )
            request.fetchLimit = 1
            return try context.fetch(request).first
        }
    }

    public func updateTrackTitle(ratingKey: String, sourceCompositeKey: String?, title: String) async throws {
        let trimmed = Self.normalizedTrackTitle(title, streamKey: nil)
        guard !trimmed.isEmpty else { return }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            coreDataStack.performBackgroundTask { context in
                do {
                    let request = CDTrack.fetchRequest()
                    request.predicate = RepositoryPredicates.ratingKey(ratingKey, sourceCompositeKey: sourceCompositeKey)
                    request.fetchLimit = 1

                    guard let track = try context.fetch(request).first else {
                        continuation.resume()
                        return
                    }

                    track.title = trimmed
                    track.dateModified = Date()
                    track.updatedAt = Date()
                    try context.save()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func deleteTrack(ratingKey: String, sourceCompositeKey: String?) async throws {
        guard coreDataStack.finishMembershipBackfill() else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            coreDataStack.performBackgroundTask { context in
                do {
                    let request = CDTrack.fetchRequest()
                    request.predicate = RepositoryPredicates.ratingKey(ratingKey, sourceCompositeKey: sourceCompositeKey)
                    request.fetchLimit = 1

                    guard let track = try context.fetch(request).first else {
                        continuation.resume()
                        return
                    }

                    self.deleteTrackManagedObject(track, in: context)
                    if context.hasChanges {
                        try context.save()
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func upsertTrack(
        ratingKey: String,
        key: String,
        title: String,
        artistName: String?,
        albumName: String?,
        albumRatingKey: String?,
        trackNumber: Int?,
        discNumber: Int?,
        duration: Int?,
        thumbPath: String?,
        streamKey: String?,
        dateAdded: Date?,
        dateModified: Date?,
        lastPlayed: Date?,
        lastRatedAt: Date? = nil,
        rating: Int?,
        playCount: Int?,
        genreNames: String? = nil,
        sourceCompositeKey: String? = nil
    ) async throws -> CDTrack {
        try await withCheckedThrowingContinuation { continuation in
            coreDataStack.performBackgroundTask { context in
                let request = CDTrack.fetchRequest()
                request.predicate = RepositoryPredicates.ratingKey(ratingKey, sourceCompositeKey: sourceCompositeKey)

                do {
                    let existing = try context.fetch(request).first
                    let track = existing ?? CDTrack(context: context)

                    track.ratingKey = ratingKey
                    track.key = key
                    track.title = Self.normalizedTrackTitle(title, streamKey: streamKey)
                    track.artistName = artistName
                    track.albumName = albumName
                    track.trackNumber = Int32(trackNumber ?? 0)
                    track.discNumber = Int32(discNumber ?? 1)
                    track.duration = Int64(duration ?? 0)
                    track.thumbPath = thumbPath
                    track.streamKey = streamKey
                    track.genreNames = genreNames

                    if track.dateAdded == nil, let added = dateAdded {
                        track.dateAdded = added
                    }

                    track.dateModified = dateModified
                    track.lastPlayed = lastPlayed
                    track.lastRatedAt = lastRatedAt
                    track.rating = Int16(rating ?? 0)
                    track.playCount = Int32(playCount ?? 0)
                    track.updatedAt = Date()
                    track.sourceCompositeKey = sourceCompositeKey

                    if let albumKey = albumRatingKey {
                        // Detect album reparenting for existing tracks
                        let oldAlbumKey = existing?.album?.ratingKey
                        if let oldKey = oldAlbumKey, oldKey != albumKey {
                            self.recordReparent(TrackReparentInfo(
                                trackRatingKey: ratingKey,
                                oldAlbumRatingKey: oldKey,
                                newAlbumRatingKey: albumKey,
                                sourceCompositeKey: sourceCompositeKey
                            ))
                        }

                        let albumRequest = CDAlbum.fetchRequest()
                        albumRequest.predicate = RepositoryPredicates.ratingKey(albumKey, sourceCompositeKey: sourceCompositeKey)
                        track.album = try context.fetch(albumRequest).first

                        // If album metadata arrived without a usable title, backfill from track-level album name.
                        if
                            let album = track.album,
                            let resolvedAlbumName = albumName?.trimmingCharacters(in: .whitespacesAndNewlines),
                            !resolvedAlbumName.isEmpty
                        {
                            let existingAlbumTitle = album.title.trimmingCharacters(in: .whitespacesAndNewlines)
                            if existingAlbumTitle.isEmpty || existingAlbumTitle == "Unknown Album" {
                                album.title = resolvedAlbumName
                            }
                        }
                    }

                    if let sourceKey = sourceCompositeKey {
                        let sourceRequest = CDMusicSource.fetchRequest()
                        sourceRequest.predicate = NSPredicate(format: "compositeKey == %@", sourceKey)
                        track.source = try context.fetch(sourceRequest).first
                        try self.relinkPlaylistMemberships(
                            to: [ratingKey: track],
                            sourceCompositeKey: sourceKey,
                            in: context
                        )
                    }

                    try context.save()

                    let mainContext = self.coreDataStack.viewContext
                    mainContext.perform {
                        let mainRequest = CDTrack.fetchRequest()
                        mainRequest.predicate = RepositoryPredicates.ratingKey(ratingKey, sourceCompositeKey: sourceCompositeKey)
                        if let mainTrack = try? mainContext.fetch(mainRequest).first {
                            continuation.resume(returning: mainTrack)
                        } else {
                            continuation.resume(throwing: NSError(domain: "LibraryRepository", code: 1, userInfo: nil))
                        }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
