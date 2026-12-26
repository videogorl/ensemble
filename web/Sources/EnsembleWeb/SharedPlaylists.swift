import EnsembleDomain
import EnsembleRules

struct SharedPlaylist: Decodable {
    let id: String
    let title: String
    let items: [Item]

    struct Item: Decodable {
        let id: String
        let title: String
        let artist: String?
        let album: String?
        let trackNumber: Int?
        let discNumber: Int?
        let durationMs: Int?
        let plexServerID: String?
        let plexRatingKey: String?
        let appleCatalogID: String?
        let appleLibraryID: String?
        let addedAt: Double
        let position: Double?

        var query: TrackCopyQuery {
            TrackCopyQuery(
                title: title, artist: artist, album: album, trackNumber: trackNumber, discNumber: discNumber,
                durationMs: durationMs, plexServerID: plexServerID, plexRatingKey: plexRatingKey,
                appleCatalogID: appleCatalogID, appleLibraryID: appleLibraryID
            )
        }
    }

    struct Entry: Encodable {
        let id: String
        let copies: [String]
        let chosen: String?
    }

    static func resolve(
        _ playlists: [SharedPlaylist], tracks: [Track], sourceKeys: [String],
        preferences: EnsembleMergingPreferences, reachable: Set<String>
    ) -> [String: [Entry]] {
        guard !playlists.isEmpty else { return [:] }
        var byIdentity: [String: [Track]] = [:]
        var byServer: [String: [String: [Track]]] = [:]
        for track in tracks {
            if let identity = MergingProjection.trackIdentity(track) {
                byIdentity[identity, default: []].append(track)
            }
            if let scope = EnsembleSourceScope(sourceKey: track.sourceCompositeKey) {
                byServer[scope.serverID, default: [:]][track.id, default: []].append(track)
            }
        }
        let eligibility = CloudPlaylistResolver.Eligibility(
            sourceKeys: sourceKeys, isAppleMusicAuthorized: false, canPlayAppleMusicCatalog: false
        )
        var results: [TrackCopyQuery: CloudPlaylistResolver.Resolution] = [:]
        return Dictionary(
            uniqueKeysWithValues: playlists.map { list in
                (
                    list.id,
                    list.items.sorted(by: ordered).map { item in
                        let query = item.query
                        if results[query] == nil {
                            let keyed = query.identity.flatMap { byIdentity[$0] } ?? []
                            let hinted = query.plexServerID.flatMap { byServer[$0] }?[query.plexRatingKey ?? ""] ?? []
                            results[query] = CloudPlaylistResolver.resolve(
                                query, rows: keyed + hinted, eligibility: eligibility, preferences: preferences
                            ) { track in
                                EnsembleSourceScope(sourceKey: track.sourceCompositeKey).map {
                                    reachable.contains($0.serverSourceKey)
                                } ?? false
                            }
                        }
                        let result = results[query]!
                        return Entry(
                            id: item.id, copies: result.copies.map(\.sourceScopedID),
                            chosen: result.track?.sourceScopedID)
                    }
                )
            })
    }

    private static func ordered(_ lhs: Item, _ rhs: Item) -> Bool {
        switch (lhs.position, rhs.position) {
        case (let a?, let b?) where a != b: return a < b
        case (.some, nil): return true
        case (nil, .some): return false
        default: return (lhs.addedAt, lhs.id) < (rhs.addedAt, rhs.id)
        }
    }
}
