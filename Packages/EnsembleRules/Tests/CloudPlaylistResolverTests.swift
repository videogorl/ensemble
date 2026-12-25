import EnsembleDomain
import XCTest

@testable import EnsembleRules

final class CloudPlaylistResolverTests: XCTestCase {
    private let plexKey = "plex:account:server-1:1"
    private let otherPlexKey = "plex:account:server-2:1"
    private let appleKey = MusicSourceIdentifier.appleMusic.compositeKey

    func testResolutionRanksEveryProvenCopyByThisDevicesPreferences() {
        let plexFirst = EnsembleMergingPreferences(
            mergeTracks: true, preferredSourceKeys: [plexKey, otherPlexKey, appleKey])
        let appleFirst = EnsembleMergingPreferences(
            mergeTracks: true, preferredSourceKeys: [appleKey, plexKey, otherPlexKey])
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

    // MARK: - Lookups (design 3.2 steps 3 and 5, 3.3)

    func testLookupNeedsFollowRankingAndPlatform() {
        let plexFirst = EnsembleMergingPreferences(preferredSourceKeys: [plexKey, appleKey])
        let appleFirst = EnsembleMergingPreferences(preferredSourceKeys: [appleKey, plexKey])
        let plex = row(id: "101", source: plexKey)
        let appleLibrary = row(id: "i.ABC", key: "apple-library-catalog:555", source: appleKey)

        struct Case {
            let name: String
            var query: TrackCopyQuery? = nil
            let copies: [Track]
            let preferences: EnsembleMergingPreferences
            var authorized = true
            var subscribed = true
            var library = true
            var catalog = true
            let expected: (library: Bool, catalog: Bool)
        }
        let cases = [
            Case(
                name: "Apple ranks higher and has no copy: library only, the song has a copy", copies: [plex],
                preferences: appleFirst, expected: (true, false)),
            Case(
                name: "Plex ranks higher: no lookup", copies: [plex], preferences: plexFirst, expected: (false, false)),
            Case(
                name: "Apple already has a copy", copies: [appleLibrary, plex], preferences: appleFirst,
                expected: (false, false)),
            Case(
                name: "no copy at all: library, then catalog", copies: [], preferences: appleFirst,
                expected: (true, true)),
            Case(
                name: "unsubscribed: no catalog search", copies: [], preferences: appleFirst, subscribed: false,
                expected: (true, false)),
            Case(
                name: "unauthorized: nothing", copies: [], preferences: appleFirst, authorized: false,
                expected: (false, false)),
            Case(
                name: "macOS and tvOS: no library lookup", copies: [plex], preferences: appleFirst, library: false,
                expected: (false, false)),
            Case(
                name: "macOS: no catalog search", copies: [], preferences: appleFirst, library: false, catalog: false,
                expected: (false, false)),
            Case(
                name: "no merge key: nothing can be accepted", query: query(title: " "), copies: [],
                preferences: appleFirst, expected: (false, false)),
        ]
        for testCase in cases {
            let needs = CloudPlaylistResolver.lookupNeeds(
                for: testCase.query ?? query(),
                copies: testCase.copies,
                eligibility: .init(
                    sourceKeys: [plexKey, appleKey], isAppleMusicAuthorized: testCase.authorized,
                    canPlayAppleMusicCatalog: testCase.subscribed),
                preferences: testCase.preferences,
                supportsLibraryLookup: testCase.library,
                supportsCatalogSearch: testCase.catalog
            )
            XCTAssertEqual(needs.library, testCase.expected.library, testCase.name)
            XCTAssertEqual(needs.catalog, testCase.expected.catalog, testCase.name)
        }
    }

    func testLookupAcceptsOnlyAnExactMergeKey() {
        func song(
            _ id: String, title: String = "Gimme Sympathy", album: String? = "Fantasies", track: Int? = 3,
            disc: Int? = 1, duration: TimeInterval? = 248
        ) -> AppleMusicLookupSong {
            AppleMusicLookupSong(
                id: id, title: title, artist: "Metric", album: album, trackNumber: track, discNumber: disc,
                duration: duration)
        }
        let songs = [
            song("nil-disc", disc: nil), song("nil-track", track: nil), song("other-album", album: "Live It Out"),
            song("other-title", title: "Help I'm Alive"), song("a-second-off", duration: 250),
            song("nil-duration", duration: nil),
            song("exact"), song("later-exact"),
        ]
        XCTAssertEqual(CloudPlaylistResolver.exactMatch(in: songs, for: query())?.id, "exact")
        XCTAssertNil(CloudPlaylistResolver.exactMatch(in: Array(songs.prefix(6)), for: query()))
        XCTAssertNil(
            CloudPlaylistResolver.exactMatch(in: songs, for: query(discNumber: nil)),
            "a nil disc on the query has no key")
    }

    func testSavedCatalogMatchNeverBeatsAnotherCopy() {
        let eligibility = CloudPlaylistResolver.Eligibility(
            sourceKeys: [plexKey, appleKey], isAppleMusicAuthorized: true, canPlayAppleMusicCatalog: true)
        func chosen(_ copies: [Track], subscribed: Bool = true) -> String? {
            CloudPlaylistResolver.chosenTrack(
                copies: copies, savedCatalogID: "777", query: query(),
                eligibility: .init(
                    sourceKeys: eligibility.sourceKeys, isAppleMusicAuthorized: true,
                    canPlayAppleMusicCatalog: subscribed),
                canPlay: { _ in true }
            )?.id
        }
        XCTAssertEqual(chosen([]), "777")
        XCTAssertNil(chosen([], subscribed: false), "an unsubscribed device can't play the saved match")
        XCTAssertEqual(
            chosen([row(id: "101", source: plexKey)]), "101", "a new copy wins even over a better-ranked saved match")
        XCTAssertEqual(chosen([row(id: "i.ABC", key: "apple-library:i.ABC", source: appleKey)]), "i.ABC")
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
