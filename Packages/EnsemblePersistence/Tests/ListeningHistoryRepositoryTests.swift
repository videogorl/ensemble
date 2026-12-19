import XCTest
@testable import EnsemblePersistence

final class ListeningHistoryRepositoryTests: XCTestCase {
    private let source = "plex:acct:server:lib"

    private func listen(
        _ id: String,
        track: String = "t1",
        at seconds: TimeInterval,
        duration: TimeInterval = 200,
        completed: Bool = true,
        origin: ListenOrigin
    ) -> ListenRecord {
        ListenRecord(
            id: id,
            sourceCompositeKey: source,
            trackKey: track,
            title: "Song \(track)",
            genreNames: ["Rock", "Pop"],
            duration: duration,
            startedAt: Date(timeIntervalSince1970: seconds),
            secondsListened: origin == .ensemble ? 180 : 0,
            completed: completed,
            skipped: !completed,
            origin: origin
        )
    }

    func testRecordRoundTripsAndIgnoresRepeatedIDs() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        let row = listen("a", at: 1_000, origin: .ensemble)

        try await repository.record(row)
        try await repository.record(row)

        let stored = try await repository.fetchListens(limit: 10)
        XCTAssertEqual(stored, [row])
    }

    func testImportSkipsStoredIDsAndPlaysAnEnsembleRowAlreadyCovers() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        try await repository.record(listen("local", track: "t1", at: 10_000, origin: .ensemble))

        let added = try await repository.importListens([
            listen("plex:1", track: "t1", at: 10_190, origin: .plexHistory), // scrobble of the local play
            listen("plex:2", track: "t1", at: 10_400, origin: .plexHistory), // a later play, outside the track length
            listen("plex:3", track: "t2", at: 10_190, origin: .plexHistory), // another track
        ])
        XCTAssertEqual(added, 2)

        let again = try await repository.importListens([
            listen("plex:2", track: "t1", at: 10_400, origin: .plexHistory),
            listen("plex:3", track: "t2", at: 10_190, origin: .plexHistory),
        ])
        XCTAssertEqual(again, 0)
        let total = try await repository.count()
        XCTAssertEqual(total, 3)
    }

    func testImportedPlaysUseInclusivePerSourceWindowsAndSeeEarlierRowsInBatch() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        try await repository.record(listen("local", at: 1_000, origin: .ensemble))
        let other = ListenRecord(
            id: "other", sourceCompositeKey: "other", trackKey: "t1", title: "Song",
            startedAt: Date(timeIntervalSince1970: 1_000), completed: true, origin: .plexHistory
        )
        let added = try await repository.importListens([
            listen("lower", at: 800, origin: .plexHistory),
            listen("upper", at: 1_200, origin: .plexHistory),
            listen("outside", at: 1_200.1, origin: .plexHistory),
            listen("fallback", at: 1_600, duration: 0, origin: .plexHistory),
            other,
            listen("new", at: 3_000, origin: .ensemble),
            listen("duplicate", at: 3_001, origin: .plexHistory),
        ])
        XCTAssertEqual(added, 3)
        let stored = try await repository.fetchListens(limit: 10)
        XCTAssertEqual(Set(stored.map(\.id)), ["local", "outside", "other", "new"])
    }

    func testCountRowsAreReconciledByWindowNotByTimestamp() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        try await repository.record(listen("local", track: "t1", at: 10_000, origin: .ensemble))
        // A count row inside the track length of an Ensemble play is not suppressed on import.
        let added = try await repository.importListens([listen("appleCount:\(source):t1:9000:0", at: 10_050, origin: .appleCountDelta)])
        XCTAssertEqual(added, 1)

        // Completing a local play does not delete it by proximity either.
        try await repository.record(listen("local2", track: "t1", at: 10_060, origin: .ensemble))
        var count = try await repository.count()
        XCTAssertEqual(count, 3)

        // An Ensemble play from another device inside the row's window removes one count row; one
        // outside every window (before it started, or after the row's last play) removes none.
        _ = try await repository.upsertSyncedListens([listen("other:1", track: "t1", at: 8_000, origin: .ensemble)])
        _ = try await repository.upsertSyncedListens([listen("other:2", track: "t1", at: 11_000, origin: .ensemble)])
        count = try await repository.count()
        XCTAssertEqual(count, 5)
        _ = try await repository.upsertSyncedListens([listen("other:3", track: "t1", at: 10_050.45, origin: .ensemble)])
        let rows = try await repository.fetchListens(limit: 10)
        XCTAssertEqual(rows.filter { $0.origin == .appleCountDelta }.count, 0)
        XCTAssertEqual(rows.count, 5)
    }

    func testAClearWinsOverImportsAndDeletesQueuedBeforeIt() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        let cutoff = Date(timeIntervalSince1970: 5_000)
        // Rows from before the Clear that were still on their way are dropped when written.
        let added = try await repository.importListens(
            [listen("plex:old", at: 4_000, origin: .plexHistory), listen("plex:new", at: 6_000, origin: .plexHistory)],
            clearedAt: { cutoff }
        )
        XCTAssertEqual(added, 1)
        let counted = try await repository.importCountDeltas(
            sourceCompositeKey: source,
            [CountDelta(trackKey: "t9", title: "T", artistName: nil, albumName: nil, added: 2,
                        since: Date(timeIntervalSince1970: 1_000), until: Date(timeIntervalSince1970: 7_000),
                        playedAt: Date(timeIntervalSince1970: 4_500))],
            clearedAt: { cutoff }
        )
        XCTAssertEqual(counted, 0)

        // A delete through the cutoff keeps a listen that began after it.
        try await repository.record(listen("early", track: "t2", at: 4_900, origin: .ensemble))
        try await repository.deleteListens(startedThrough: cutoff)
        let ids = try await repository.fetchListens(limit: 10).map(\.id)
        XCTAssertEqual(ids, ["plex:new"])
    }

    func testACountWindowThatSpansTheCutoffWritesNothing() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        // A Clear that landed between chunks of one pass: the window opened before it, the play is after it.
        func delta(since: TimeInterval) -> CountDelta {
            CountDelta(trackKey: "t1", title: "T", artistName: nil, albumName: nil, added: 1,
                       since: Date(timeIntervalSince1970: since), until: Date(timeIntervalSince1970: 9_000),
                       playedAt: Date(timeIntervalSince1970: 8_000))
        }
        let spanning = try await repository.importCountDeltas(
            sourceCompositeKey: source, [delta(since: 4_000)], clearedAt: { Date(timeIntervalSince1970: 5_000) }
        )
        XCTAssertEqual(spanning, 0)
        let after = try await repository.importCountDeltas(
            sourceCompositeKey: source, [delta(since: 6_000)], clearedAt: { Date(timeIntervalSince1970: 5_000) }
        )
        XCTAssertEqual(after, 1)
    }

    func testCountDeltasSubtractEnsemblePlaysFinishedInTheWindowIncludingOneThatStartedBefore() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        // Started before the window (during the earlier read) and finished inside it; and one that
        // finished before the window opened.
        try await repository.record(listen("began-before", track: "t1", at: 9_950, origin: .ensemble))
        try await repository.record(listen("long-before", track: "t1", at: 8_000, origin: .ensemble))
        let delta = CountDelta(
            trackKey: "t1", title: "Song t1", artistName: nil, albumName: nil, added: 2,
            since: Date(timeIntervalSince1970: 10_000), until: Date(timeIntervalSince1970: 11_000),
            playedAt: Date(timeIntervalSince1970: 10_500)
        )
        let first = try await repository.importCountDeltas(sourceCompositeKey: source, [delta], clearedAt: { nil })
        XCTAssertEqual(first, 1)
        let again = try await repository.importCountDeltas(sourceCompositeKey: source, [delta], clearedAt: { nil })
        XCTAssertEqual(again, 0)
    }

    func testALocalSkipNeverSuppressesAnImportedPlay() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        try await repository.record(listen("skip", at: 10_000, completed: false, origin: .ensemble))

        let added = try await repository.importListens([listen("plex:1", at: 10_100, origin: .plexHistory)])

        XCTAssertEqual(added, 1)
    }

    func testCompletingALocalPlayRemovesOnlyTheImportedDuplicateAlreadyStored() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        _ = try await repository.importListens([
            listen("plex:near", at: 10_190, origin: .plexHistory),
            listen("plex:far", at: 10_900, origin: .plexHistory),
            listen("plex:other", track: "t2", at: 10_190, origin: .plexHistory),
        ])

        // Saved as a skip first: nothing is removed. Then it reaches ninety percent.
        try await repository.record(listen("local", at: 10_000, completed: false, origin: .ensemble))
        var ids = Set(try await repository.fetchListens(limit: 10).map(\.id))
        XCTAssertEqual(ids, ["plex:near", "plex:far", "plex:other", "local"])

        try await repository.record(listen("local", at: 10_000, origin: .ensemble))
        ids = Set(try await repository.fetchListens(limit: 10).map(\.id))
        XCTAssertEqual(ids, ["plex:far", "plex:other", "local"])

        // Updating the already completed row again removes nothing more.
        _ = try await repository.importListens([listen("plex:again", at: 10_120, origin: .plexHistory)])
        try await repository.record(listen("local", at: 10_000, origin: .ensemble))
        let total = try await repository.count()
        XCTAssertEqual(total, 3)
    }

    func testRecordUpdatesTheStoredRowByID() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        try await repository.record(listen("local", at: 10_000, completed: false, origin: .ensemble))
        try await repository.record(listen("local", at: 10_000, origin: .ensemble))

        let stored = try await repository.fetchListens(limit: 10)
        XCTAssertEqual(stored.count, 1)
        XCTAssertTrue(stored[0].completed)
    }

    func testSyncedRowsUpsertAndDropTheImportedPlayTheyDuplicateInEitherOrder() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        _ = try await repository.importListens([listen("plex:before", track: "t1", at: 10_190, origin: .plexHistory)])

        // Another device's completed play arrives after the server's copy of it was imported.
        var changed = try await repository.upsertSyncedListens([
            listen("other:1", track: "t1", at: 10_000, origin: .ensemble),
            listen("other:ignored", track: "t3", at: 20_000, origin: .plexHistory),
        ])
        XCTAssertEqual(changed, 1, "a plexHistory row is never taken from another device")
        var ids = Set(try await repository.fetchListens(limit: 10).map(\.id))
        XCTAssertEqual(ids, ["other:1"])

        // Arriving again changes nothing, and the server's copy imported later is still covered.
        changed = try await repository.upsertSyncedListens([listen("other:1", track: "t1", at: 10_000, origin: .ensemble)])
        XCTAssertEqual(changed, 0)
        let added = try await repository.importListens([listen("plex:after", track: "t1", at: 10_150, origin: .plexHistory)])
        XCTAssertEqual(added, 0)

        // A row that was a skip becomes a play on the other device: replaced by id.
        _ = try await repository.upsertSyncedListens([listen("other:2", track: "t2", at: 30_000, completed: false, origin: .ensemble)])
        _ = try await repository.upsertSyncedListens([listen("other:2", track: "t2", at: 30_000, origin: .ensemble)])
        ids = Set(try await repository.fetchListens(limit: 10).map(\.id))
        XCTAssertEqual(ids, ["other:1", "other:2"])
    }

    func testOnlyRowsThisDeviceWroteAreOfferedForUpload() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        try await repository.record(listen("me:1", at: 1_000, origin: .ensemble))
        try await repository.record(listen("legacy-uuid", at: 1_100, origin: .ensemble)) // from before ids named an author
        try await repository.record(listen("other:1", at: 1_200, origin: .ensemble)) // arrived from another device
        _ = try await repository.importListens([listen("plex:1", at: 1_300, origin: .plexHistory)])

        let own = try await repository.fetchOwnSyncableListens(
            deviceID: "me", from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 2_000)
        )
        XCTAssertEqual(own.map(\.id), ["me:1", "legacy-uuid"])

        let bounded = try await repository.fetchOwnSyncableListens(
            deviceID: "me", from: Date(timeIntervalSince1970: 1_050), to: Date(timeIntervalSince1970: 2_000)
        )
        XCTAssertEqual(bounded.map(\.id), ["legacy-uuid"])

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let days = try await repository.ownSyncableDayStarts(deviceID: "me", calendar: utc)
        XCTAssertEqual(days, [Date(timeIntervalSince1970: 0)])
        XCTAssertEqual(own.first?.named(forAuthor: "me").id, "me:1")
        XCTAssertEqual(own.last?.named(forAuthor: "me").id, "me:legacy-uuid")
    }

    func testRenamesInTheLibraryReachEveryPlayOfTracksThatStillExist() async throws {
        let stack = CoreDataStack.inMemory()
        try await stack.performBackgroundContext { context in
            let album = CDAlbum(context: context)
            album.ratingKey = "al1"
            album.key = "/library/metadata/al1"
            album.title = "New Album"
            album.albumArtist = "Janelle Monáe"
            let track = CDTrack(context: context)
            track.ratingKey = "t1"
            track.key = "/library/metadata/t1"
            track.title = "Make Me Feel"
            track.albumName = "New Album"
            track.artistName = "Janelle Monáe feat. X"
            track.sourceCompositeKey = self.source
            track.album = album
            try context.save()
        }
        let repository = ListeningHistoryRepository(coreDataStack: stack)
        func row(_ id: String, track: String, artist: String, origin: ListenOrigin, at: TimeInterval = 5) -> ListenRecord {
            ListenRecord(
                id: id, sourceCompositeKey: source, trackKey: track, title: "Make Me Feel", artistName: artist,
                albumName: "new album", startedAt: Date(timeIntervalSince1970: at), completed: true, origin: origin
            )
        }
        _ = try await repository.importListens([
            row("plex:1", track: "t1", artist: "Janelle Mon\u{FFFD}e", origin: .plexHistory),
            row("plex:2", track: "gone", artist: "Old Name", origin: .plexHistory),
        ])
        try await repository.record(row("me:1", track: "t1", artist: "Janelle Monáe feat. X", origin: .ensemble, at: 200_000))
        _ = try await repository.upsertSyncedListens([row("other:1", track: "t1", artist: "Track Artist", origin: .ensemble, at: 400_000)])

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var refresh = try await repository.refreshNamesFromLibrary(sourceCompositeKey: source, ownDeviceID: "me", calendar: utc, refreshesArtist: true)
        XCTAssertEqual(refresh.changed, 3)
        XCTAssertEqual(refresh.ownDays, [Date(timeIntervalSince1970: 172_800)], "only the row this device wrote is re-uploaded")
        let rows = Dictionary(uniqueKeysWithValues: try await repository.fetchListens(limit: 10).map { ($0.id, $0) })
        XCTAssertEqual(rows["plex:1"]?.artistName, "Janelle Monáe")
        XCTAssertEqual(rows["plex:1"]?.albumName, "New Album")
        XCTAssertEqual(rows["me:1"]?.artistName, "Janelle Monáe")
        XCTAssertEqual(rows["other:1"]?.artistName, "Janelle Monáe")
        XCTAssertEqual(rows["plex:2"]?.artistName, "Old Name", "a track the library lacks keeps its snapshot")

        refresh = try await repository.refreshNamesFromLibrary(sourceCompositeKey: source, ownDeviceID: "me", calendar: utc, refreshesArtist: true)
        XCTAssertEqual(refresh, ListenNameRefresh())
    }

    func testRefreshNeverBlanksNamesNeverRelabelsAnotherSongAndLeavesTheArtistWhenAsked() async throws {
        let stack = CoreDataStack.inMemory()
        try await stack.performBackgroundContext { context in
            let artist = CDArtist(context: context)
            artist.ratingKey = "ar1"
            artist.key = "/library/metadata/ar1"
            artist.name = "Current Artist"
            let album = CDAlbum(context: context)
            album.ratingKey = "al1"
            album.key = "/library/metadata/al1"
            album.title = "Current Album"
            album.albumArtist = "Stale Album Artist"
            album.artist = artist
            func track(_ key: String, title: String, albumName: String?) {
                let track = CDTrack(context: context)
                track.ratingKey = key
                track.key = "/library/metadata/\(key)"
                track.title = title
                track.albumName = albumName
                track.sourceCompositeKey = self.source
                track.album = album
            }
            track("same", title: "Make Me Feel", albumName: "")      // empty track album name loses to the album row
            track("reused", title: "A Different Song", albumName: "Other") // the key now names another song
            track("blank", title: "  ", albumName: nil)               // a blank library title never overwrites
            track("intro", title: "Intro", albumName: nil)
            try context.save()
        }
        let repository = ListeningHistoryRepository(coreDataStack: stack)
        func play(
            _ id: String, track: String, title: String, artist: String = "Old", album: String = "current album"
        ) -> ListenRecord {
            ListenRecord(
                id: id, sourceCompositeKey: source, trackKey: track, title: title, artistName: artist, albumName: album,
                startedAt: Date(timeIntervalSince1970: 5), completed: true, origin: .plexHistory
            )
        }
        _ = try await repository.importListens([
            play("p1", track: "same", title: "make me feel!"),
            play("p2", track: "reused", title: "Original Song"),
            play("p3", track: "blank", title: "Blank"),
            // "Intro" by another artist on another album: the key was reused, the play keeps its snapshot.
            play("p5", track: "intro", title: "Intro", artist: "Other Artist", album: "Other Album"),
            // An album rename keeps the artist: this one follows.
            play("p6", track: "intro", title: "Intro", artist: "Current Artist", album: "Old Album"),
            // A placeholder in the library never replaces a stored name.
            play("p7", track: "same", title: "Make Me Feel", artist: "Current Artist", album: "Current Album"),
        ])
        let refresh = try await repository.refreshNamesFromLibrary(
            sourceCompositeKey: source, ownDeviceID: nil, calendar: .current, refreshesArtist: true
        )
        XCTAssertEqual(refresh.changed, 2)
        let rows = Dictionary(uniqueKeysWithValues: try await repository.fetchListens(limit: 10).map { ($0.id, $0) })
        XCTAssertEqual(rows["p1"]?.title, "Make Me Feel")
        XCTAssertEqual(rows["p1"]?.artistName, "Current Artist", "the album's artist row is read first")
        XCTAssertEqual(rows["p1"]?.albumName, "Current Album", "an empty track album name never wins")
        XCTAssertEqual(rows["p2"]?.artistName, "Old", "a reused key never relabels another song's play")
        XCTAssertEqual(rows["p3"]?.title, "Blank")
        XCTAssertEqual(rows["p5"]?.artistName, "Other Artist")
        XCTAssertEqual(rows["p5"]?.albumName, "Other Album")
        XCTAssertEqual(rows["p6"]?.albumName, "Current Album")

        // A source that does not know its album artists keeps the play's own.
        _ = try await repository.importListens([play("p4", track: "same", title: "Make Me Feel")])
        _ = try await repository.importListens([play("p8", track: "same", title: "Make Me Feel", artist: "Old")])
        _ = try await repository.refreshNamesFromLibrary(
            sourceCompositeKey: source, ownDeviceID: nil, calendar: .current, refreshesArtist: false
        )
        let kept = try await repository.fetchListens(limit: 10).first { $0.id == "p4" }
        XCTAssertEqual(kept?.artistName, "Old")
        XCTAssertEqual(kept?.albumName, "Current Album")

        // Updating a play's progress does not write its snapshot's names back over a correction.
        var again = play("p1", track: "same", title: "make me feel!")
        again = ListenRecord(
            id: again.id, sourceCompositeKey: source, trackKey: "same", title: "stale", artistName: "stale",
            albumName: "stale", startedAt: again.startedAt, completed: true, origin: .ensemble
        )
        try await repository.record(again)
        let updated = try await repository.fetchListens(limit: 10).first { $0.id == "p1" }
        XCTAssertEqual(updated?.title, "Make Me Feel")
        XCTAssertEqual(updated?.artistName, "Current Artist")
    }

    func testPlaceholderNamesNeverReplaceStoredOnesAndAClearedPlayIsNotRecorded() async throws {
        let stack = CoreDataStack.inMemory()
        try await stack.performBackgroundContext { context in
            let album = CDAlbum(context: context)
            album.ratingKey = "al1"
            album.key = "/library/metadata/al1"
            album.title = "Unknown Album"
            album.albumArtist = "Unknown Artist"
            let track = CDTrack(context: context)
            track.ratingKey = "t1"
            track.key = "/library/metadata/t1"
            track.title = "Song"
            track.albumName = "Song Album"
            track.sourceCompositeKey = self.source
            track.album = album
            try context.save()
        }
        let repository = ListeningHistoryRepository(coreDataStack: stack)
        _ = try await repository.importListens([ListenRecord(
            id: "a", sourceCompositeKey: source, trackKey: "t1", title: "Song", artistName: "Real Artist",
            albumName: "Song Album", startedAt: Date(timeIntervalSince1970: 5), completed: true, origin: .plexHistory
        )])
        _ = try await repository.refreshNamesFromLibrary(
            sourceCompositeKey: source, ownDeviceID: nil, calendar: .current, refreshesArtist: true
        )
        let stored = try await repository.fetchListens(limit: 5).first
        XCTAssertEqual(stored?.artistName, "Real Artist")
        XCTAssertEqual(stored?.albumName, "Song Album")

        // A play that began at or before the Clear cutoff is refused by the writer; a later one lands.
        let cutoff = Date(timeIntervalSince1970: 100)
        func ensemble(_ id: String, at: TimeInterval) -> ListenRecord {
            ListenRecord(
                id: id, sourceCompositeKey: source, trackKey: "t1", title: "Song", artistName: "A", albumName: "B",
                startedAt: Date(timeIntervalSince1970: at), completed: false, origin: .ensemble
            )
        }
        try await repository.record(ensemble("old", at: 100), clearedAt: { cutoff })
        try await repository.record(ensemble("new", at: 101), clearedAt: { cutoff })
        let ids = try await repository.fetchListens(limit: 10).map(\.id).sorted()
        XCTAssertEqual(ids, ["a", "new"])

        // A row from another device replaces names; a local progress update keeps them.
        let other = ListenRecord(
            id: "dev2:x", sourceCompositeKey: source, trackKey: "t9", title: "Old Title", artistName: "A", albumName: "B",
            startedAt: Date(timeIntervalSince1970: 500), completed: false, origin: .ensemble
        )
        _ = try await repository.upsertSyncedListens([other])
        let renamed = ListenRecord(
            id: "dev2:x", sourceCompositeKey: source, trackKey: "t9", title: "New Title", artistName: "A", albumName: "B",
            startedAt: Date(timeIntervalSince1970: 500), secondsListened: 5, completed: false, origin: .ensemble
        )
        _ = try await repository.upsertSyncedListens([renamed])
        let synced = try await repository.fetchListens(limit: 10).first { $0.id == "dev2:x" }
        XCTAssertEqual(synced?.title, "New Title")
    }

    func testImportTakesDurationGenresAndYearFromTheMatchingLibraryTrack() async throws {
        let stack = CoreDataStack.inMemory()
        try await stack.performBackgroundContext { context in
            let album = CDAlbum(context: context)
            album.ratingKey = "al1"
            album.key = "/library/metadata/al1"
            album.title = "Album"
            album.year = 1999
            let track = CDTrack(context: context)
            track.ratingKey = "t1"
            track.key = "/library/metadata/t1"
            track.title = "Song t1"
            track.duration = 215_000
            track.genreNames = "Rock, Pop"
            track.sourceCompositeKey = self.source
            track.album = album
            try context.save()
        }
        let repository = ListeningHistoryRepository(coreDataStack: stack)
        let bare = ListenRecord(
            id: "plex:1", sourceCompositeKey: source, trackKey: "t1", title: "Song t1",
            startedAt: Date(timeIntervalSince1970: 5), completed: true, origin: .plexHistory
        )
        let unmatched = ListenRecord(
            id: "plex:2", sourceCompositeKey: source, trackKey: "unmatched:plex:2", title: "Gone",
            startedAt: Date(timeIntervalSince1970: 6), completed: true, origin: .plexHistory
        )

        _ = try await repository.importListens([bare, unmatched])

        let stored = try await repository.fetchListens(limit: 10)
        XCTAssertEqual(stored.map(\.duration), [215, 0])
        XCTAssertEqual(stored.first?.genreNames, ["Rock", "Pop"])
        XCTAssertEqual(stored.first?.year, 1999)
        XCTAssertEqual(stored.last?.title, "Gone")
    }

    func testDeleteAllRemovesEveryRow() async throws {
        let repository = ListeningHistoryRepository(coreDataStack: .inMemory())
        _ = try await repository.importListens((0..<5).map { listen("p\($0)", track: "t\($0)", at: Double($0), origin: .plexHistory) })

        try await repository.deleteAll()

        let total = try await repository.count()
        XCTAssertEqual(total, 0)
    }
}
