@testable import EnsembleCore
import EnsembleDomain
import EnsemblePersistence
import XCTest

final class CloudPlaylistResolverTests: XCTestCase {
    private let plexKey = "plex:account:server-1:1"
    private let otherPlexKey = "plex:account:server-2:1"
    private let appleKey = MusicSourceIdentifier.appleMusic.compositeKey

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
