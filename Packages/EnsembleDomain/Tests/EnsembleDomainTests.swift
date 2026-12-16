import XCTest
@testable import EnsembleDomain

final class EnsembleDomainTests: XCTestCase {
    func testSyncableCredentialShapeDecodes() throws {
        let json = """
        [{
          "accountId": "account-1",
          "email": "user@example.com",
          "plexUsername": "user",
          "displayTitle": "User",
          "authToken": "token",
          "servers": [{
            "serverId": "server-1",
            "serverName": "Server",
            "serverToken": "server-token",
            "libraries": [{
              "id": "3",
              "key": "3",
              "title": "Music",
              "isEnabled": true
            }]
          }]
        }]
        """.data(using: .utf8)!

        let credentials = try JSONDecoder().decode([EnsembleAccountCredential].self, from: json)

        XCTAssertEqual(credentials.first?.displayName, "User")
        XCTAssertEqual(credentials.first?.servers.first?.libraries.first?.title, "Music")
    }

    func testLibraryTitleSortingMatchesIOSRules() {
        XCTAssertEqual("The Beatles".ensembleSortingKey, "Beatles")
        XCTAssertEqual("A Tribe Called Quest".ensembleSortingKey, "Tribe Called Quest")
        XCTAssertEqual("An Awesome Wave".ensembleSortingKey, "Awesome Wave")
        XCTAssertEqual("Therapy?".ensembleSortingKey, "Therapy?")
    }

    func testLibraryTitleIndexingMatchesIOSRules() {
        XCTAssertEqual("The Beatles".ensembleIndexingLetter, "B")
        XCTAssertEqual("'Til Tuesday".ensembleIndexingLetter, "T")
        XCTAssertEqual("1999".ensembleIndexingLetter, "#")
    }

    func testLegacyMediaSummaryDecodesWithoutSmartPlaylistMetadata() throws {
        let data = Data(#"{"id":"1","kind":"playlist","title":"Mix","sourceKey":"plex:a:s"}"#.utf8)

        let summary = try JSONDecoder().decode(EnsembleMediaSummary.self, from: data)

        XCTAssertNil(summary.isSmart)
    }

    func testQueuePolicySharesHistoryShuffleAndDisplayRules() {
        XCTAssertEqual(EnsembleQueuePolicy.displayLimit, 50)
        XCTAssertEqual(EnsembleQueuePolicy.nextRepeatRawValue(current: 0, caseCount: 3), 1)
        XCTAssertEqual(EnsembleQueuePolicy.nextRepeatRawValue(current: 2, caseCount: 3), 0)

        var history = ["old"]
        EnsembleQueuePolicy.recordToHistory(
            "current",
            history: &history,
            maximumCount: 2,
            identity: { $0 },
            normalized: { $0 }
        )
        EnsembleQueuePolicy.recordToHistory(
            "current",
            history: &history,
            maximumCount: 2,
            identity: { $0 },
            normalized: { $0 }
        )
        XCTAssertEqual(history, ["old", "current"])

        let shuffled = EnsembleQueuePolicy.shuffledQueue(
            ["played", "current", "candidate", "generated"],
            currentQueueIndex: 1,
            history: ["played"],
            identity: { $0 },
            source: { $0 == "generated" ? .autoplay : .continuePlaying },
            shuffle: { $0.reverse() }
        )
        XCTAssertEqual(shuffled.items, ["current", "candidate", "generated"])
        XCTAssertEqual(shuffled.currentQueueIndex, 0)

        let persisted = EnsembleQueuePolicy.queueForPersistence(
            ["current", "manual", "generated"],
            currentQueueIndex: 0,
            source: { $0 == "generated" ? .autoplay : .continuePlaying }
        )
        XCTAssertEqual(persisted, ["current", "manual"])
    }

    func testQueueAdvanceTable() {
        struct Row {
            let name: String
            let current: Int
            let count: Int
            let trigger: EnsembleQueueAdvanceTrigger
            let repeatMode: EnsembleQueueRepeat
            let autoplay: Bool
            var unplayable: Set<Int> = []
            let expected: EnsembleQueueAdvance
        }

        let rows = [
            Row(name: "mid-queue next", current: 0, count: 3, trigger: .next, repeatMode: .off, autoplay: false, expected: .item(index: 1, wrapped: false)),
            Row(name: "mid-queue end skips unplayable", current: 0, count: 3, trigger: .naturalEnd, repeatMode: .off, autoplay: false, unplayable: [1], expected: .item(index: 2, wrapped: false)),
            Row(name: "repeat one holds a natural end", current: 1, count: 3, trigger: .naturalEnd, repeatMode: .one, autoplay: true, expected: .repeatCurrent),
            Row(name: "repeat one does not hold next", current: 1, count: 3, trigger: .next, repeatMode: .one, autoplay: false, expected: .item(index: 2, wrapped: false)),
            Row(name: "G3: next at last wraps under repeat one", current: 2, count: 3, trigger: .next, repeatMode: .one, autoplay: false, expected: .item(index: 0, wrapped: true)),
            Row(name: "G3: next at last wraps under repeat all", current: 2, count: 3, trigger: .next, repeatMode: .all, autoplay: false, expected: .item(index: 0, wrapped: true)),
            Row(name: "Q2: repeat all wraps before autoplay", current: 2, count: 3, trigger: .naturalEnd, repeatMode: .all, autoplay: true, expected: .item(index: 0, wrapped: true)),
            Row(name: "G2: next at last continues with autoplay", current: 2, count: 3, trigger: .next, repeatMode: .off, autoplay: true, expected: .continuation),
            Row(name: "G2: next at last without autoplay ends", current: 2, count: 3, trigger: .next, repeatMode: .off, autoplay: false, expected: .endOfQueue),
            Row(name: "G1: natural end at last ends", current: 2, count: 3, trigger: .naturalEnd, repeatMode: .off, autoplay: false, expected: .endOfQueue),
            Row(name: "next blocked by unavailable items", current: 0, count: 3, trigger: .next, repeatMode: .off, autoplay: true, unplayable: [1, 2], expected: .unavailable),
            Row(name: "natural end past unavailable items continues", current: 0, count: 3, trigger: .naturalEnd, repeatMode: .off, autoplay: true, unplayable: [1, 2], expected: .continuation),
            Row(name: "empty queue ends", current: -1, count: 0, trigger: .next, repeatMode: .all, autoplay: true, expected: .endOfQueue)
        ]

        for row in rows {
            let advance = EnsembleQueuePolicy.advance(
                after: row.current,
                count: row.count,
                trigger: row.trigger,
                repeatMode: row.repeatMode,
                isAutoplayEnabled: row.autoplay,
                isPlayable: { !row.unplayable.contains($0) }
            )
            XCTAssertEqual(advance, row.expected, row.name)
        }
    }

    func testReorderWhileShuffledSurvivesTurningShuffleOff() {
        // Original order a b c d. The moved item follows its new predecessor,
        // or precedes its new successor when it was dropped first.
        let cases: [(queue: [String], moved: String, expected: [String])] = [
            (["d", "a", "c", "b"], "b", ["a", "c", "b", "d"]),
            (["b", "d", "a", "c"], "b", ["a", "c", "b", "d"]),
            (["c", "a", "d", "b"], "a", ["b", "c", "a", "d"]),
            (["x", "a"], "missing", ["a", "b", "c", "d"])
        ]
        for testCase in cases {
            XCTAssertEqual(
                EnsembleQueuePolicy.unshuffledOrder(
                    ["a", "b", "c", "d"],
                    carryingMoveOf: testCase.moved,
                    in: testCase.queue,
                    identity: { $0 }
                ),
                testCase.expected
            )
        }
    }

    func testShuffleDoesNotDuplicateCurrentAutoplayItem() {
        let shuffled = EnsembleQueuePolicy.shuffledQueue(
            ["manual", "current-auto", "future-auto"],
            currentQueueIndex: 1,
            history: [],
            identity: { $0 },
            source: { $0.contains("auto") ? .autoplay : .continuePlaying },
            shuffle: { _ in }
        )

        XCTAssertEqual(shuffled.items, ["current-auto", "manual", "future-auto"])
    }

    func testAutoplayIgnoresUpNextItemsForSeedAndLookahead() {
        let source: (String) -> EnsembleQueueItemSource = {
            $0.hasPrefix("next") ? .upNext : $0.hasPrefix("auto") ? .autoplay : .continuePlaying
        }
        let radio = ["radio", "next-1", "auto-1", "auto-2"]

        XCTAssertEqual(EnsembleQueuePolicy.autoplaySeedIndex(in: radio, source: source), 0)
        XCTAssertEqual(
            EnsembleQueuePolicy.autoplayLookaheadCount(in: radio, currentQueueIndex: 0, source: source),
            2
        )

        let withPlayLast = ["radio", "next-1", "last-1", "auto-1"]
        XCTAssertEqual(EnsembleQueuePolicy.autoplaySeedIndex(in: withPlayLast, source: source), 2)
        XCTAssertNil(EnsembleQueuePolicy.autoplaySeedIndex(in: ["next-1", "auto-1"], source: source))
    }

    func testCrossDeviceLibraryFlagsMergeByTimestampAndDecodeLegacyPayload() throws {
        let local = EnsembleLibraryFlagEntry(key: "library", isEnabled: true, updatedAt: 20)
        let staleRemote = EnsembleLibraryFlagEntry(key: "library", isEnabled: false, updatedAt: 10)
        let freshRemote = EnsembleLibraryFlagEntry(key: "library", isEnabled: false, updatedAt: 30)

        XCTAssertEqual(
            EnsembleLibraryFlagPolicy.merged(
                local: [local.key: local],
                remote: [staleRemote.key: staleRemote]
            )[local.key],
            local
        )
        XCTAssertEqual(
            EnsembleLibraryFlagPolicy.merged(
                local: [local.key: local],
                remote: [freshRemote.key: freshRemote]
            )[local.key],
            freshRemote
        )

        let legacyData = try JSONEncoder().encode(["legacy": true])
        XCTAssertEqual(
            EnsembleLibraryFlagPolicy.decodedEntries(from: legacyData)?["legacy"],
            EnsembleLibraryFlagEntry(key: "legacy", isEnabled: true)
        )
    }

    func testSourceScopeCompatibilityRequiresTheSameParsedServer() {
        XCTAssertTrue(EnsembleSourceScope.isCompatible("plex:a:s", "plex:a:s:3"))
        XCTAssertTrue(EnsembleSourceScope.isCompatible("plex:a:s:2", "plex:a:s:3"))
        XCTAssertFalse(EnsembleSourceScope.isCompatible("plex:a:s:3", "plex:a:other:3"))
        XCTAssertFalse(EnsembleSourceScope.isCompatible("malformed", "plex:a:s:3"))
    }

    func testMergingPrefersTheFirstAvailableSourceAndPreservesAmbiguousVariants() {
        struct Item: Equatable {
            let name: String
            let source: String
            let identity: String?
        }

        let preferences = EnsembleMergingPreferences(
            preferredSourceKeys: ["plex:a:preferred:1", "plex:a:fallback:2"]
        )
        let collapsed = EnsembleMergeIdentity.collapsed(
            [
                Item(name: "fallback", source: "plex:a:fallback:2", identity: "same"),
                Item(name: "ambiguous", source: "plex:a:fallback:2", identity: nil),
                Item(name: "preferred", source: "plex:a:preferred", identity: "same")
            ],
            preferences: preferences,
            identity: \.identity,
            sourceKey: \.source
        )

        XCTAssertEqual(collapsed.map(\.name), ["preferred", "ambiguous"])
        XCTAssertNil(EnsembleMergeIdentity.albumFamily(
            title: "Album",
            artist: "Artist",
            year: nil
        ))
    }

    func testPreferredSourceOrderingPreservesTiesAndExactLibraryPriority() {
        let preferences = EnsembleMergingPreferences(
            preferredSourceKeys: ["plex:a:s:2", "plex:a:other:1", "plex:a:s:1"]
        )
        let sources: [String?] = [nil, "plex:a:s:1", "unknown", "plex:a:other:1", "plex:a:s", "plex:a:s:2"]

        XCTAssertEqual(
            preferences.ordered(sources, sourceKey: { $0 }),
            ["plex:a:s", "plex:a:s:2", "plex:a:other:1", "plex:a:s:1", nil, "unknown"]
        )
        XCTAssertEqual(EnsembleMergingPreferences.default.ordered(sources, sourceKey: { $0 }), sources)
    }

    func testUnrankedNewLibraryOnRankedServerDefaultsToEndOfPreferredLibraries() {
        let preferences = EnsembleMergingPreferences(
            preferredSourceKeys: ["plex:a:s:3", "appleMusic:device:system:library"]
        )
        let enabledSources = [
            "plex:a:s:1",
            "plex:a:s:3",
            "appleMusic:device:system:library",
            "plex:a:other:2",
        ]

        XCTAssertEqual(
            preferences.ordered(enabledSources, sourceKey: { $0 }),
            [
                "plex:a:s:3",
                "appleMusic:device:system:library",
                "plex:a:s:1",
                "plex:a:other:2",
            ]
        )
        XCTAssertEqual(preferences.rank(for: "plex:a:s"), 0)
        XCTAssertEqual(preferences.rank(for: "plex:a:s:1"), Int.max)
    }

    func testMergeNormalizationPreservesFoldedUTF8() {
        let inputs = [
            "", " \t\r\n\u{B}\u{C}", "  A\tB\nC\r\nD\u{B}E\u{C}F  ", "I + i", "VOL. 2 (LIVE)",
            String(decoding: 0...127, as: UTF8.self), "‘Don’t’ “Go”", "CAFÉ\u{a0}de\u{301}jà\u{300}",
            "ＦＵＬＬ　ＷＩＤＴＨ", "Straße İΣ Ꭰ", "half•ALIVE", "a·2•山", "•one · two·", "a••b",
        ]
        for input in inputs {
            let folded =
                input
                .replacingOccurrences(of: "’", with: "'")
                .replacingOccurrences(of: "‘", with: "'")
                .replacingOccurrences(of: "”", with: "\"")
                .replacingOccurrences(of: "“", with: "\"")
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
                .lowercased()
            let expected = folded.isEmpty ? nil : folded
            let artist = expected?.replacingOccurrences(
                of: #"(?<=[\p{L}\p{N}])[•·](?=[\p{L}\p{N}])"#, with: "-", options: .regularExpression
            )
            XCTAssertEqual(
                EnsembleMergeIdentity.normalized(input).map { Array($0.utf8) }, expected.map { Array($0.utf8) }, input)
            XCTAssertEqual(
                EnsembleMergeIdentity.normalizedArtist(input).map { Array($0.utf8) }, artist.map { Array($0.utf8) },
                input)
        }
    }

    func testMergeIdentityNormalizesCaseAndTypographicQuotes() {
        let expected = EnsembleMergeIdentity.normalized("Don't Judge Me")

        XCTAssertEqual(EnsembleMergeIdentity.normalized("DON’T JUDGE ME"), expected)
        XCTAssertEqual(EnsembleMergeIdentity.normalized("Don‘t Judge Me"), expected)
        XCTAssertEqual(
            EnsembleMergeIdentity.normalized("“Dirty Computer”"),
            EnsembleMergeIdentity.normalized("\"Dirty Computer\"")
        )
        XCTAssertNotEqual(
            EnsembleMergeIdentity.normalized("Janelle Monáe Feat. Brian Wilson"),
            EnsembleMergeIdentity.normalized("Janelle Monáe ft. Brian Wilson")
        )
    }

    func testArtistIdentityMatchesDotSeparatorsWithoutRemovingOtherPunctuation() {
        for name in ["half•alive", "half·alive", "HALF-ALIVE"] {
            XCTAssertEqual(EnsembleMergeIdentity.normalizedArtist(name), "half-alive", name)
        }
        for name in ["!!!", "AC/DC", "A.B", "•Artist", "Artist·", "A • B"] {
            XCTAssertEqual(EnsembleMergeIdentity.normalizedArtist(name), EnsembleMergeIdentity.normalized(name), name)
        }
        XCTAssertNil(EnsembleMergeIdentity.normalizedArtist(nil))
        XCTAssertNotEqual(EnsembleMergeIdentity.normalized("half•alive"), EnsembleMergeIdentity.normalized("half-alive"))
    }

    func testMediaActionCatalogUsesSharedWatchAndIOSOrder() {
        XCTAssertEqual(
            EnsembleMediaActionCatalog.ordered.map(\.action),
            [.play, .shuffle, .radio, .playNext, .playLast, .addToPlaylist,
             .addToRecentPlaylist, .favorite, .pin, .goToAlbum, .goToArtist,
             .share, .delete]
        )
    }

    func testCompanionCommandsRebaseByStableIdentityAndRequireAcknowledgedReplacement() throws {
        let items = [
            EnsembleCompanionQueueIdentity(id: "new-queue-id", sourceKey: "plex:a:s:1", playlistItemID: "track-7")
        ]
        XCTAssertEqual(
            EnsembleCompanionQueuePolicy.matchingIndex(
                itemID: "stale-queue-id",
                sourceKey: "plex:a:s:1",
                stableItemID: "track-7",
                in: items
            ),
            0
        )
        XCTAssertFalse(EnsembleCompanionQueuePolicy.acceptsReplacement(
            commandRevision: 4,
            currentRevision: 5,
            isProtected: false,
            isConfirmed: true
        ))
        XCTAssertFalse(EnsembleCompanionQueuePolicy.acceptsReplacement(
            commandRevision: 5,
            currentRevision: 5,
            isProtected: true,
            isConfirmed: false
        ))
        XCTAssertTrue(EnsembleCompanionQueuePolicy.acceptsReplacement(
            commandRevision: 5,
            currentRevision: 5,
            isProtected: true,
            isConfirmed: true
        ))

        let command = EnsembleCompanionCommand(
            kind: .createPlaylist,
            booleanValue: true,
            repeatMode: .one,
            targetSourceKey: "plex:a:s",
            targetTitle: "Watch Mix"
        )
        let decoded = try JSONDecoder().decode(
            EnsembleCompanionCommand.self,
            from: JSONEncoder().encode(command)
        )
        XCTAssertEqual(decoded.targetTitle, "Watch Mix")
        XCTAssertEqual(decoded.targetSourceKey, "plex:a:s")
        XCTAssertEqual(decoded.booleanValue, true)
        XCTAssertEqual(decoded.repeatMode, .one)
    }

    func testCompanionPlaySendsAWindowAroundTheTappedTrack() {
        let cases: [(count: Int, tapped: Int, limit: Int, range: Range<Int>, start: Int)] = [
            (12, 4, 100, 0..<12, 4),        // a whole album fits
            (1_000, 0, 100, 0..<100, 0),    // first song of a long list
            (1_000, 500, 100, 475..<575, 25), // middle keeps a quarter before it
            (1_000, 999, 100, 900..<1_000, 99), // last song keeps the window full
            (0, 0, 100, 0..<0, 0)
        ]
        for testCase in cases {
            let window = EnsembleCompanionQueuePolicy.playWindow(
                count: testCase.count,
                startIndex: testCase.tapped,
                limit: testCase.limit
            )
            XCTAssertEqual(window.range, testCase.range, "count \(testCase.count), tapped \(testCase.tapped)")
            XCTAssertEqual(window.startIndex, testCase.start, "count \(testCase.count), tapped \(testCase.tapped)")
        }
    }

    func testCompanionPlayStartIndexIsOptionalAndClamped() throws {
        // An older Watch build sends one track and no start index.
        let legacy = Data(#"{"id":"\#(UUID().uuidString)","kind":"play"}"#.utf8)
        let decoded = try JSONDecoder().decode(EnsembleCompanionCommand.self, from: legacy)
        XCTAssertNil(decoded.startIndex)
        XCTAssertEqual(EnsembleCompanionQueuePolicy.startIndex(decoded.startIndex, trackCount: 1), 0)

        let roundTrip = try JSONDecoder().decode(
            EnsembleCompanionCommand.self,
            from: JSONEncoder().encode(EnsembleCompanionCommand(kind: .play, startIndex: 3))
        )
        XCTAssertEqual(roundTrip.startIndex, 3)
        XCTAssertEqual(EnsembleCompanionQueuePolicy.startIndex(3, trackCount: 5), 3)
        XCTAssertEqual(EnsembleCompanionQueuePolicy.startIndex(5, trackCount: 5), 0)
        XCTAssertEqual(EnsembleCompanionQueuePolicy.startIndex(-1, trackCount: 5), 0)
    }

    func testCompanionCollectionRequestRoundTripsAndOlderShapesStillDecode() throws {
        let collection = EnsembleCompanionCollection(
            kind: .playlist,
            members: [.init(id: "1", sourceKey: "plex:a:s1:l"), .init(id: "9", sourceKey: "plex:a:s2:l")],
            order: .title,
            favoritesOnly: true
        )
        let command = EnsembleCompanionCommand(
            kind: .play, itemID: "42", itemSourceKey: "plex:a:s1:l", itemPlaylistItemID: "7", collection: collection
        )
        let decoded = try JSONDecoder().decode(EnsembleCompanionCommand.self, from: JSONEncoder().encode(command))
        XCTAssertEqual(decoded.collection, collection)
        XCTAssertNil(decoded.tracks)
        XCTAssertEqual([decoded.itemID, decoded.itemSourceKey, decoded.itemPlaylistItemID], ["42", "plex:a:s1:l", "7"])

        // Older builds: a command with tracks and no collection, a reply without needsTracks, a snapshot without
        // supportsCollections.
        let legacyCommand = try JSONDecoder().decode(
            EnsembleCompanionCommand.self, from: Data(#"{"id":"\#(UUID().uuidString)","kind":"shuffle","tracks":[]}"#.utf8)
        )
        XCTAssertNil(legacyCommand.collection)
        let legacyReply = try JSONDecoder().decode(
            EnsembleCompanionCommandResponse.self, from: Data(#"{"accepted":false,"errorMessage":"Missing tracks."}"#.utf8)
        )
        XCTAssertNil(legacyReply.needsTracks)
        let snapshot = EnsembleCompanionSessionSnapshot(
            currentTrack: nil, playbackState: .paused, playbackError: nil, currentTime: 0, duration: 0,
            currentQueueIndex: 0, queueCount: 0, isShuffleEnabled: false, repeatMode: .off, updatedAt: Date()
        )
        let legacySnapshot = try JSONDecoder().decode(
            EnsembleCompanionSessionSnapshot.self, from: JSONEncoder().encode(snapshot)
        )
        XCTAssertNil(legacySnapshot.supportsCollections)
    }

    func testCompanionCollectionArrangesTracksAsTheWatchListsThem() {
        typealias Row = (title: String, artist: String, favorite: Bool)
        let rows: [Row] = [
            ("beta", "Zed", false), ("The Alpha", "Ann", true), ("12 Bars", "Bob", true), ("Ångström", "Cy", false)
        ]
        let cases: [(EnsembleCompanionCollection.Order, Bool, [String])] = [
            (.collection, false, ["beta", "The Alpha", "12 Bars", "Ångström"]),
            (.collection, true, ["The Alpha", "12 Bars"]),
            (.title, false, ["12 Bars", "Ångström", "beta", "The Alpha"]),
            (.artist, false, ["The Alpha", "12 Bars", "Ångström", "beta"]),
            // Index letters ignore a leading article: "#", "A" (The Alpha), "B", "Å".
            (.indexedTitleAscending, false, ["12 Bars", "The Alpha", "beta", "Ångström"]),
            (.indexedTitleDescending, false, ["Ångström", "beta", "The Alpha", "12 Bars"])
        ]
        for (order, favoritesOnly, expected) in cases {
            let arranged = EnsembleCompanionCollection.arranged(
                rows, order: order, favoritesOnly: favoritesOnly,
                id: \.title, title: \.title, artist: { $0.artist }, isFavorite: \.favorite
            )
            XCTAssertEqual(arranged.map(\.title), expected, "\(order) favoritesOnly \(favoritesOnly)")
        }

        // Same-titled songs land in the same order whatever order each device read them in.
        typealias Song = (id: String, title: String, artist: String)
        let ties: [Song] = [("9", "Cheap Thrills", "Sia"), ("4", "Cheap Thrills", "Sia feat. Sean Paul"), ("2", "Cheap Thrills", "Sia")]
        for order in [EnsembleCompanionCollection.Order.title, .indexedTitleAscending, .indexedTitleDescending] {
            let arrange = { (songs: [Song]) in
                EnsembleCompanionCollection.arranged(
                    songs, order: order, favoritesOnly: false, id: \.id, title: \.title, artist: { $0.artist }, isFavorite: { _ in false }
                ).map(\.id)
            }
            XCTAssertEqual(arrange(ties), arrange(ties.reversed()), "\(order)")
            XCTAssertEqual(arrange(ties), order == .indexedTitleDescending ? ["4", "9", "2"] : ["2", "9", "4"], "\(order)")
        }
    }

    func testMediaRatingReadsEveryRatingByOneRule() {
        for rating in 0 ... 10 {
            let expected: MediaRating = switch rating {
            case 8...: .favorite
            case 1 ... 4: .disliked
            default: .unrated
            }
            XCTAssertEqual(MediaRating(rating: rating), expected, "rating \(rating)")
        }
        // The source's own favorite state wins over the number.
        XCTAssertEqual(MediaRating(rating: 0, isFavorite: true), .favorite)
        XCTAssertEqual(MediaRating(rating: 10, isFavorite: false), .unrated)
        XCTAssertEqual(MediaRating(rating: 2, isFavorite: false), .disliked)
        for choice in MediaRating.allCases {
            XCTAssertEqual(MediaRating(rating: choice.storedRating), choice)
        }
        XCTAssertEqual(MediaRating.allCases.map(\.sourceRating), [10, nil, 2])
    }
}
