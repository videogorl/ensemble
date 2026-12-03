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
            Case(name: "Apple ranks higher and has no copy: library only, the song has a copy", copies: [plex], preferences: appleFirst, expected: (true, false)),
            Case(name: "Plex ranks higher: no lookup", copies: [plex], preferences: plexFirst, expected: (false, false)),
            Case(name: "Apple already has a copy", copies: [appleLibrary, plex], preferences: appleFirst, expected: (false, false)),
            Case(name: "no copy at all: library, then catalog", copies: [], preferences: appleFirst, expected: (true, true)),
            Case(name: "unsubscribed: no catalog search", copies: [], preferences: appleFirst, subscribed: false, expected: (true, false)),
            Case(name: "unauthorized: nothing", copies: [], preferences: appleFirst, authorized: false, expected: (false, false)),
            Case(name: "macOS and tvOS: no library lookup", copies: [plex], preferences: appleFirst, library: false, expected: (false, false)),
            Case(name: "macOS: no catalog search", copies: [], preferences: appleFirst, library: false, catalog: false, expected: (false, false)),
            Case(name: "no merge key: nothing can be accepted", query: query(title: " "), copies: [], preferences: appleFirst, expected: (false, false)),
        ]
        for testCase in cases {
            let needs = CloudPlaylistResolver.lookupNeeds(
                for: testCase.query ?? query(),
                copies: testCase.copies,
                eligibility: .init(sourceKeys: [plexKey, appleKey], isAppleMusicAuthorized: testCase.authorized, canPlayAppleMusicCatalog: testCase.subscribed),
                preferences: testCase.preferences,
                supportsLibraryLookup: testCase.library,
                supportsCatalogSearch: testCase.catalog
            )
            XCTAssertEqual(needs.library, testCase.expected.library, testCase.name)
            XCTAssertEqual(needs.catalog, testCase.expected.catalog, testCase.name)
        }
    }

    func testLookupAcceptsOnlyAnExactMergeKey() {
        func song(_ id: String, title: String = "Gimme Sympathy", album: String? = "Fantasies", track: Int? = 3, disc: Int? = 1, duration: TimeInterval? = 248) -> AppleMusicLookupSong {
            AppleMusicLookupSong(id: id, title: title, artist: "Metric", album: album, trackNumber: track, discNumber: disc, duration: duration)
        }
        let songs = [
            song("nil-disc", disc: nil), song("nil-track", track: nil), song("other-album", album: "Live It Out"),
            song("other-title", title: "Help I'm Alive"), song("a-second-off", duration: 250), song("nil-duration", duration: nil),
            song("exact"), song("later-exact"),
        ]
        XCTAssertEqual(CloudPlaylistResolver.exactMatch(in: songs, for: query())?.id, "exact")
        XCTAssertNil(CloudPlaylistResolver.exactMatch(in: Array(songs.prefix(6)), for: query()))
        XCTAssertNil(CloudPlaylistResolver.exactMatch(in: songs, for: query(discNumber: nil)), "a nil disc on the query has no key")
    }

    func testSavedCatalogMatchNeverBeatsAnotherCopy() {
        let eligibility = CloudPlaylistResolver.Eligibility(sourceKeys: [plexKey, appleKey], isAppleMusicAuthorized: true, canPlayAppleMusicCatalog: true)
        func chosen(_ copies: [Track], subscribed: Bool = true) -> String? {
            CloudPlaylistResolver.chosenTrack(
                copies: copies, savedCatalogID: "777", query: query(),
                eligibility: .init(sourceKeys: eligibility.sourceKeys, isAppleMusicAuthorized: true, canPlayAppleMusicCatalog: subscribed),
                canPlay: { _ in true }
            )?.id
        }
        XCTAssertEqual(chosen([]), "777")
        XCTAssertNil(chosen([], subscribed: false), "an unsubscribed device can't play the saved match")
        XCTAssertEqual(chosen([row(id: "101", source: plexKey)]), "101", "a new copy wins even over a better-ranked saved match")
        XCTAssertEqual(chosen([row(id: "i.ABC", key: "apple-library:i.ABC", source: appleKey)]), "i.ABC")
    }

    @MainActor
    func testLookupsSaveMatchesAndKeepErrorsOutOfMisses() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let client = FakeLookupClient()
        let lookups = CloudPlaylistLookups(client: client, store: .init(defaults: defaults), supportsLibraryLookup: true, supportsCatalogSearch: true)
        let epoch = CloudPlaylistLookups.Epoch(sourceKeys: [plexKey, appleKey], isAppleMusicEnabled: true, isAppleMusicAuthorized: true, libraryRevision: 1)
        let song = query()
        let target = CloudPlaylistLookups.Target(recordName: "a", query: song, searchesLibrary: true, searchesCatalog: true)
        func saved(_ epoch: CloudPlaylistLookups.Epoch, names: [String] = ["a"]) -> CloudPlaylistLookups.Saved {
            lookups.saved(zone: "z", knownZones: ["z"], items: names.map { ($0, song) }, epoch: epoch)[0]
        }
        func apple(_ id: String, disc: Int? = 1) -> AppleMusicLookupSong {
            AppleMusicLookupSong(id: id, title: "Gimme Sympathy", artist: "Metric", album: "Fantasies", trackNumber: 3, discNumber: disc, duration: 248)
        }

        // An error or timeout is not a miss: the next pass asks again.
        client.library = .failure(URLError(.timedOut))
        client.catalog = .failure(URLError(.timedOut))
        var outcome = await lookups.lookUp(target, zone: "z", epoch: epoch) { true }
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(saved(epoch), .init())
        outcome = await lookups.lookUp(target, zone: "z", epoch: epoch) { true }
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(client.libraryCalls, 2)
        XCTAssertEqual(client.catalogCalls, 0)

        // A nil disc is a miss, and a miss is remembered.
        client.library = .success([apple("nil-disc", disc: nil)])
        client.catalog = .success([apple("nil-disc", disc: nil)])
        outcome = await lookups.lookUp(target, zone: "z", epoch: epoch) { true }
        XCTAssertEqual(outcome, .missed)
        XCTAssertEqual(saved(epoch), .init(libraryMissed: true, catalogMissed: true))

        // Any library, source, visibility or authorization change forgets misses.
        let changed = CloudPlaylistLookups.Epoch(sourceKeys: [plexKey], isAppleMusicEnabled: true, isAppleMusicAuthorized: true, libraryRevision: 1)
        XCTAssertEqual(saved(changed), .init())

        // The library match is memory only; the catalog match is saved as an ID.
        client.library = .success([apple("i.ABC")])
        outcome = await lookups.lookUp(target, zone: "z", epoch: epoch) { true }
        XCTAssertEqual(outcome, .matched)
        XCTAssertEqual(saved(epoch).libraryCopy?.id, "i.ABC")
        XCTAssertEqual(saved(epoch).libraryCopy?.key, "apple-library:i.ABC")
        XCTAssertNil(saved(epoch).catalogID, "a library match ends the lookup before the catalog")
        _ = saved(changed)
        client.catalog = .success([apple("777")])
        outcome = await lookups.lookUp(
            CloudPlaylistLookups.Target(recordName: "a", query: song, searchesLibrary: false, searchesCatalog: true), zone: "z", epoch: epoch
        ) { true }
        XCTAssertEqual(outcome, .matched)
        XCTAssertEqual(saved(epoch).catalogID, "777")
        let repeated = CloudPlaylistLookups.Target(recordName: "b", query: song, searchesLibrary: false, searchesCatalog: true)
        let catalogCalls = client.catalogCalls
        outcome = await lookups.lookUp(repeated, zone: "z", epoch: epoch) { true }
        XCTAssertEqual(outcome, .skipped)
        XCTAssertEqual(client.catalogCalls, catalogCalls)
        let repeatedItems = lookups.saved(zone: "z", knownZones: ["z"], items: [("a", song), ("b", song)], epoch: epoch)
        XCTAssertEqual(repeatedItems.map(\.catalogID), ["777", "777"])
        let relaunched = CloudPlaylistLookups(client: client, store: .init(defaults: defaults), supportsLibraryLookup: true, supportsCatalogSearch: true)
        let afterRelaunch = relaunched.saved(zone: "z", knownZones: ["z"], items: [("a", song)], epoch: epoch)[0]
        XCTAssertEqual(afterRelaunch, .init(catalogID: "777"), "memory results are gone, the saved catalog ID stays")

        // Removing the item, or turning Apple Music off, drops the saved ID.
        XCTAssertNil(saved(epoch, names: ["b"]).catalogID)
        XCTAssertNil(saved(epoch).catalogID)
        _ = await lookups.lookUp(
            CloudPlaylistLookups.Target(recordName: "a", query: song, searchesLibrary: false, searchesCatalog: true), zone: "z", epoch: epoch
        ) { true }
        let off = CloudPlaylistLookups.Epoch(sourceKeys: [plexKey], isAppleMusicEnabled: false, isAppleMusicAuthorized: false, libraryRevision: 1)
        XCTAssertNil(saved(off).catalogID)
        XCTAssertNil(saved(epoch).catalogID)
    }

    @MainActor
    func testSavedCatalogMatchRequiresTheItemsMergeIdentity() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = CloudPlaylistCatalogMatchStore(defaults: defaults)
        let identity = try XCTUnwrap(query().identity)
        let match = CloudPlaylistCatalogMatchStore.Match(identity: identity, catalogID: "777")
        store.save(["z": ["a": match], "other-account": ["a": match]])
        let lookups = CloudPlaylistLookups(store: store)
        let epoch = CloudPlaylistLookups.Epoch(sourceKeys: [appleKey], isAppleMusicEnabled: true, isAppleMusicAuthorized: true, libraryRevision: 0)
        let items = [("a", query(title: "Stadium Love"))]

        XCTAssertNil(lookups.saved(zone: "z", knownZones: ["z"], items: items, epoch: epoch)[0].catalogID)
        XCTAssertEqual(store.load(), [:])
    }

    @MainActor
    func testLookupsDoNothingWhereThePlatformCannot() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let client = FakeLookupClient()
        client.library = .success([AppleMusicLookupSong(id: "i.ABC", title: "Gimme Sympathy", artist: "Metric", album: "Fantasies", trackNumber: 3, discNumber: 1, duration: 248)])
        client.catalog = client.library
        let lookups = CloudPlaylistLookups(client: client, store: .init(defaults: defaults), supportsLibraryLookup: false, supportsCatalogSearch: false)
        let epoch = CloudPlaylistLookups.Epoch(sourceKeys: [appleKey], isAppleMusicEnabled: true, isAppleMusicAuthorized: true, libraryRevision: 0)
        let target = CloudPlaylistLookups.Target(recordName: "a", query: query(), searchesLibrary: true, searchesCatalog: true)
        let outcome = await lookups.lookUp(target, zone: "z", epoch: epoch) { true }
        // Reading saved results, which tap-time playback does, never reaches the client either.
        _ = lookups.saved(zone: "z", knownZones: ["z"], items: [("a", query())], epoch: epoch)
        XCTAssertEqual(outcome, .skipped)
        XCTAssertEqual(client.libraryCalls + client.catalogCalls, 0)
    }

    @MainActor
    func testLookupDropsLateResultsWhenItsInputsChange() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let client = FakeLookupClient()
        let started = AsyncStream<Void>.makeStream()
        let response = AsyncStream<[AppleMusicLookupSong]>.makeStream()
        client.libraryResponse = {
            started.continuation.yield()
            return await response.stream.first { _ in true } ?? []
        }
        let lookups = CloudPlaylistLookups(client: client, store: .init(defaults: defaults), supportsLibraryLookup: true, supportsCatalogSearch: true)
        let epoch = CloudPlaylistLookups.Epoch(sourceKeys: [appleKey], isAppleMusicEnabled: true, isAppleMusicAuthorized: true, libraryRevision: 0)
        let song = query()
        let target = CloudPlaylistLookups.Target(recordName: "a", query: song, searchesLibrary: true, searchesCatalog: true)
        var isCurrent = true
        let lookup = Task { await lookups.lookUp(target, zone: "z", epoch: epoch) { isCurrent } }

        _ = await started.stream.first { _ in true }
        isCurrent = false
        response.continuation.yield([])
        let outcome = await lookup.value

        XCTAssertEqual(outcome, .skipped)
        XCTAssertEqual(lookups.saved(zone: "z", knownZones: ["z"], items: [("a", song)], epoch: epoch), [.init()])
        XCTAssertEqual(client.catalogCalls, 0)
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

private final class FakeLookupClient: CloudPlaylistLookupClient, @unchecked Sendable {
    var library: Result<[AppleMusicLookupSong], Error> = .success([])
    var libraryResponse: (@Sendable () async -> [AppleMusicLookupSong])?
    var catalog: Result<[AppleMusicLookupSong], Error> = .success([])
    private(set) var libraryCalls = 0
    private(set) var catalogCalls = 0

    func librarySongs(titled title: String) async throws -> [AppleMusicLookupSong] {
        libraryCalls += 1
        if let libraryResponse { return await libraryResponse() }
        return try library.get()
    }

    func catalogSongs(title: String, artist: String?) async throws -> [AppleMusicLookupSong] {
        catalogCalls += 1
        return try catalog.get()
    }
}
