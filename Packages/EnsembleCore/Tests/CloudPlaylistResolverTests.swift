@testable import EnsembleCore
import EnsembleDomain
import EnsemblePersistence
import XCTest

final class CloudPlaylistResolverTests: XCTestCase {
    private let plexKey = "plex:account:server-1:1"
    private let otherPlexKey = "plex:account:server-2:1"
    private let appleKey = MusicSourceIdentifier.appleMusic.compositeKey

    func testResolutionRanksEveryProvenCopyByThisDevicesPreferences() {
        let plexFirst = EnsembleMergingPreferences(mergeTracks: true, preferredSourceKeys: [plexKey, otherPlexKey, appleKey])
        let appleFirst = EnsembleMergingPreferences(mergeTracks: true, preferredSourceKeys: [appleKey, plexKey, otherPlexKey])
        let allSources = [plexKey, otherPlexKey, appleKey]
        let plex = row(id: "101", source: plexKey)
        let otherPlex = row(id: "202", source: otherPlexKey)
        let appleLibrary = row(id: "i.ABC", key: "apple-library-catalog:555", source: appleKey)
        let song = query()

        struct Case {
            let name: String
            let query: TrackCopyQuery
            let rows: [Track]
            var sourceKeys: [String]? = nil
            var authorized = true
            var subscribed = true
            let preferences: EnsembleMergingPreferences
            var unplayable: Set<String> = []
            let copies: [String]
            let chosen: String?
        }

        let cases = [
            Case(
                name: "Songs merging off still matches",
                query: song,
                rows: [appleLibrary, plex],
                preferences: EnsembleMergingPreferences(mergeTracks: false, preferredSourceKeys: allSources),
                copies: ["101", "i.ABC"],
                chosen: "101"
            ),
            Case(
                name: "falls back to the next copy that can play",
                query: song,
                rows: [plex, otherPlex, appleLibrary],
                preferences: plexFirst,
                unplayable: ["101"],
                copies: ["101", "202", "i.ABC"],
                chosen: "202"
            ),
            Case(
                name: "nothing can play: the first copy shows its reason",
                query: song,
                rows: [plex, appleLibrary],
                preferences: plexFirst,
                unplayable: ["101", "i.ABC"],
                copies: ["101", "i.ABC"],
                chosen: "101"
            ),
            Case(
                name: "hidden source is skipped",
                query: song,
                rows: [plex, appleLibrary],
                sourceKeys: [otherPlexKey, appleKey],
                preferences: plexFirst,
                copies: ["i.ABC"],
                chosen: "i.ABC"
            ),
            Case(
                name: "one second apart misses",
                query: song,
                rows: [row(id: "101", source: plexKey, duration: 249)],
                preferences: plexFirst,
                copies: [],
                chosen: nil
            ),
            Case(
                name: "half a second rounds up, as the key does",
                query: query(durationMs: 248_500),
                rows: [row(id: "101", source: plexKey, duration: 249.2)],
                preferences: plexFirst,
                copies: ["101"],
                chosen: "101"
            ),
            Case(
                name: "just under half a second rounds down",
                query: query(durationMs: 248_500),
                rows: [row(id: "101", source: plexKey, duration: 248.499)],
                preferences: plexFirst,
                copies: [],
                chosen: nil
            ),
            Case(
                name: "missing disc can't match",
                query: query(discNumber: nil),
                rows: [plex],
                preferences: plexFirst,
                copies: [],
                chosen: nil
            ),
            Case(
                name: "reused rating key with the same duration is rejected",
                query: query(title: "Stadium Love", album: nil, trackNumber: nil, discNumber: nil, plexHint: "101"),
                rows: [plex],
                preferences: plexFirst,
                copies: [],
                chosen: nil
            ),
            Case(
                name: "hint with corroborating title and artist is accepted",
                query: query(album: nil, trackNumber: nil, discNumber: nil, plexHint: "101"),
                rows: [plex],
                preferences: plexFirst,
                copies: ["101"],
                chosen: "101"
            ),
            Case(
                name: "hint whose merge key conflicts is rejected",
                query: query(trackNumber: 4, plexHint: "101"),
                rows: [plex],
                preferences: plexFirst,
                copies: [],
                chosen: nil
            ),
            Case(
                name: "unauthorized Apple Music copy never beats Plex",
                query: song,
                rows: [plex, appleLibrary],
                authorized: false,
                preferences: appleFirst,
                copies: ["101"],
                chosen: "101"
            ),
            Case(
                name: "unsubscribed Apple Music library copy goes after a playable Plex copy",
                query: song,
                rows: [plex, appleLibrary],
                subscribed: false,
                preferences: appleFirst,
                copies: ["i.ABC", "101"],
                chosen: "101"
            ),
            Case(
                name: "unsubscribed and nothing can play: the first-ranked copy shows its reason",
                query: song,
                rows: [plex, appleLibrary],
                subscribed: false,
                preferences: appleFirst,
                unplayable: ["101", "i.ABC"],
                copies: ["i.ABC", "101"],
                chosen: "i.ABC"
            ),
            Case(
                name: "unsubscribed Apple Music library copy still plays when nothing else can",
                query: song,
                rows: [plex, appleLibrary],
                subscribed: false,
                preferences: appleFirst,
                unplayable: ["101"],
                copies: ["i.ABC", "101"],
                chosen: "i.ABC"
            ),
            Case(
                name: "malformed numbers and durations from another device can't match",
                query: query(trackNumber: Int.max, durationMs: Int.max),
                rows: [plex],
                preferences: plexFirst,
                copies: [],
                chosen: nil
            ),
            Case(
                name: "unsubscribed catalog-only copy doesn't count",
                query: query(appleCatalogID: "777"),
                rows: [plex],
                subscribed: false,
                preferences: appleFirst,
                copies: ["101"],
                chosen: "101"
            ),
            Case(
                name: "Apple Music not in the preferred list ranks last",
                query: song,
                rows: [appleLibrary, plex],
                sourceKeys: [appleKey, plexKey],
                preferences: EnsembleMergingPreferences(mergeTracks: true, preferredSourceKeys: [plexKey]),
                copies: ["101", "i.ABC"],
                chosen: "101"
            ),
            Case(
                name: "catalog-only copy is ranked with the others",
                query: query(appleCatalogID: "777"),
                rows: [plex],
                preferences: appleFirst,
                copies: ["777", "101"],
                chosen: "777"
            ),
            Case(
                name: "added from Apple Music, but Plex ranks higher",
                query: query(appleCatalogID: "555", appleLibraryID: "i.ABC"),
                rows: [appleLibrary, plex],
                preferences: plexFirst,
                copies: ["101", "i.ABC"],
                chosen: "101"
            ),
            Case(
                name: "added from Plex, but the Apple Music library copy ranks higher",
                query: query(plexHint: "101"),
                rows: [plex, appleLibrary],
                preferences: appleFirst,
                copies: ["i.ABC", "101"],
                chosen: "i.ABC"
            ),
        ]

        for testCase in cases {
            let resolution = CloudPlaylistResolver.resolve(
                testCase.query,
                rows: testCase.rows,
                eligibility: .init(
                    sourceKeys: testCase.sourceKeys ?? allSources,
                    isAppleMusicAuthorized: testCase.authorized,
                    canPlayAppleMusicCatalog: testCase.subscribed
                ),
                preferences: testCase.preferences,
                canPlay: { !testCase.unplayable.contains($0.id) }
            )
            XCTAssertEqual(resolution.copies.map(\.id), testCase.copies, testCase.name)
            XCTAssertEqual(resolution.track?.id, testCase.chosen, testCase.name)
        }
    }

    /// The real SQLite read: chunks of 50 requests, hydration batches of 200, and the final checks in `resolve`.
    func testLibraryRowsReadThroughSQLiteFindOnlyProvenCopies() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = LibraryRepository(coreDataStack: .onDisk(at: directory.appendingPathComponent("Ensemble.sqlite")))
        let hiddenKey = "plex:account:server-3:1"

        func input(_ ratingKey: String, key: String? = nil, title: String = "Gimme Sympathy", track: Int = 3, disc: Int = 1, ms: Int) -> TrackUpsertInput {
            TrackUpsertInput(
                ratingKey: ratingKey, key: key ?? "/library/metadata/\(ratingKey)", title: title, artistName: "Metric",
                albumName: "Fantasies", albumRatingKey: nil, trackNumber: track, discNumber: disc, duration: ms,
                thumbPath: nil, streamKey: nil, dateAdded: nil, dateModified: nil, lastPlayed: nil, rating: nil, playCount: nil
            )
        }
        // 250 rows with the same numbers and duration but other titles fill more than one hydration batch.
        let fillers = (0 ..< 250).map { input("f\($0)", title: "Filler \($0)", ms: 249_000) }
        try await repository.batchUpsertTracks(fillers + [
            input("101", ms: 249_200),        // 248,500 ms rounds to the same second
            input("102", ms: 248_499),        // a different second
            input("103", track: 4, ms: 249_000),
            input("104", disc: 2, ms: 249_000),
        ], sourceCompositeKey: plexKey)
        // The same rating key on another server is another song.
        try await repository.batchUpsertTracks([input("101", title: "Stadium Love", ms: 249_000)], sourceCompositeKey: otherPlexKey)
        try await repository.batchUpsertTracks([input("101", ms: 249_000)], sourceCompositeKey: hiddenKey)
        // No track number, so only its exact-key hint finds it.
        try await repository.batchUpsertTracks(
            [input("i.ABC", key: "apple-library-catalog:555", track: 0, ms: 249_000)],
            sourceCompositeKey: appleKey
        )

        let target = query(durationMs: 248_500, plexHint: "101", appleCatalogID: "555")
        var queries = (0 ..< 60).map { query(title: "Song \($0)", trackNumber: 20 + $0) }
        queries[0] = target
        queries[1] = query(durationMs: Int.max)
        queries[2] = query(durationMs: -5)
        queries[3] = query(trackNumber: Int.max)
        queries[59] = query(durationMs: 248_500) // the same song again, in the second chunk

        let sources = [plexKey, otherPlexKey, appleKey]
        let rows = try await CloudPlaylistResolver.libraryRows(for: queries, sourceKeys: Set(sources), repository: repository)
        let resolutions = zip(queries, rows).map {
            CloudPlaylistResolver.resolve(
                $0,
                rows: $1,
                eligibility: .init(sourceKeys: sources, isAppleMusicAuthorized: true, canPlayAppleMusicCatalog: true),
                preferences: EnsembleMergingPreferences(preferredSourceKeys: sources),
                canPlay: { _ in true }
            )
        }
        func ids(_ tracks: [Track]) -> [String] { tracks.map { "\($0.sourceCompositeKey ?? "")|\($0.id)" } }

        XCTAssertFalse(rows.joined().contains { $0.sourceCompositeKey == hiddenKey || $0.title.hasPrefix("Filler") })
        XCTAssertEqual(rows[0].count, 2)
        XCTAssertEqual(rows[59].count, 1)
        XCTAssertEqual(ids(resolutions[0].copies), ["\(plexKey)|101", "\(appleKey)|i.ABC"])
        XCTAssertEqual(ids(resolutions[59].copies), ["\(plexKey)|101"])
        for index in 1 ..< 59 {
            XCTAssertEqual(resolutions[index].copies, [], "query \(index)")
        }
    }

    private func query(
        title: String = "Gimme Sympathy",
        album: String? = "Fantasies",
        trackNumber: Int? = 3,
        discNumber: Int? = 1,
        durationMs: Int = 248_000,
        plexHint: String? = nil,
        appleCatalogID: String? = nil,
        appleLibraryID: String? = nil
    ) -> TrackCopyQuery {
        TrackCopyQuery(
            title: title,
            artist: "Metric",
            album: album,
            trackNumber: trackNumber,
            discNumber: discNumber,
            durationMs: durationMs,
            plexServerID: plexHint == nil ? nil : "server-1",
            plexRatingKey: plexHint,
            appleCatalogID: appleCatalogID,
            appleLibraryID: appleLibraryID
        )
    }

    private func row(id: String, key: String? = nil, source: String, duration: TimeInterval = 248) -> Track {
        Track(
            id: id,
            key: key ?? "/library/metadata/\(id)",
            title: "Gimme Sympathy",
            artistName: "Metric",
            albumName: "Fantasies",
            trackNumber: 3,
            discNumber: 1,
            duration: duration,
            sourceCompositeKey: source
        )
    }
}
