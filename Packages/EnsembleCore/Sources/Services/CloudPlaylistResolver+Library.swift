import EnsembleDomain
import EnsemblePersistence
import Foundation

extension CloudPlaylistResolver {
    private static let hydrationBatchSize = 200

    public static func libraryRows(
        for queries: [TrackCopyQuery],
        sourceKeys: Set<String>,
        repository: LibraryRepositoryProtocol
    ) async throws -> [[Track]] {
        guard !queries.isEmpty, !sourceKeys.isEmpty else { return queries.map { _ in [] } }
        var indicesByIdentity: [String: [Int]] = [:]
        var indicesByHintedID: [String: [Int]] = [:]
        for (index, query) in queries.enumerated() {
            if let identity = query.identity {
                indicesByIdentity[identity, default: []].append(index)
            }
            for id in Set([query.plexRatingKey, query.appleLibraryID, query.appleCatalogID].compactMap { $0 }) {
                indicesByHintedID[id, default: []].append(index)
            }
        }
        let requests = queries.map { candidateRequest(for: $0, sourceKeys: sourceKeys) }
        let (byIdentity, byHintedID) = (indicesByIdentity, indicesByHintedID)
        let routed = try await repository.mapTrackCandidates(
            for: requests,
            inSources: sourceKeys,
            batchSize: hydrationBatchSize
        ) { row, chunk -> (track: Track, indices: [Int])? in
            let track = Track(from: row)
            var indices = MergingProjection.trackIdentity(track).flatMap { byIdentity[$0] } ?? []
            for id in [track.id, track.appleMusicCatalogID].compactMap({ $0 }) {
                indices += (byHintedID[id] ?? []).filter { isHinted(track, by: queries[$0]) }
            }
            indices = indices.filter(chunk.contains)
            return indices.isEmpty ? nil : (track, indices)
        }

        var rows = queries.map { _ in [Track]() }
        for match in routed {
            for index in Set(match.indices) { rows[index].append(match.track) }
        }
        EnsembleLogger.debug("[CloudPlaylistResolver] read \(routed.count) candidate rows for \(queries.count) songs")
        return rows
    }

    private static func candidateRequest(for query: TrackCopyQuery, sourceKeys: Set<String>) -> TrackCandidateRequest {
        var hints: [TrackCandidateRequest.Hint] = []
        if let serverID = query.plexServerID, let ratingKey = query.plexRatingKey {
            let servers = sourceKeys.filter {
                MusicSourceIdentifier(compositeKey: $0)?.type == .plex
                    && EnsembleSourceScope(sourceKey: $0)?.serverID == serverID
            }
            hints.append(.init(sourceCompositeKeys: servers, ratingKey: ratingKey))
        }
        let appleKeys = sourceKeys.filter { MusicSourceIdentifier(compositeKey: $0)?.type == .appleMusic }
        if let libraryID = query.appleLibraryID {
            hints.append(.init(sourceCompositeKeys: appleKeys, ratingKey: libraryID))
        }
        if let catalogID = query.appleCatalogID {
            hints.append(.init(sourceCompositeKeys: appleKeys, key: "apple-library-catalog:\(catalogID)"))
        }
        let durationRange =
            query.identity == nil
            ? nil
            : query.durationMs.map { ms -> ClosedRange<Int64> in
                let second = Int64((Double(ms) / 1000).rounded())
                return (second * 1000 - 500)...(second * 1000 + 500)
            }
        return TrackCandidateRequest(
            trackNumber: query.trackNumber,
            discNumber: query.discNumber,
            durationRange: durationRange,
            hints: hints
        )
    }
}
