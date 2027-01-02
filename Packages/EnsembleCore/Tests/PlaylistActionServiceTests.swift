import EnsembleDomain
import EnsemblePersistence
import XCTest
@testable import EnsembleCore

final class PlaylistActionServiceTests: XCTestCase {
    private let service = PlaylistActionService()

    func testDefaultServerSourceKeyPrefersProvidedTracksThenCurrentTrack() {
        let track = makeTrack(id: "track-1", sourceCompositeKey: "plex:account:server-a:library")
        let currentTrack = makeTrack(id: "track-2", sourceCompositeKey: "plex:account:server-b:library")

        XCTAssertEqual(
            service.defaultServerSourceKey(for: [track], currentTrack: currentTrack),
            "plex:account:server-a"
        )
        XCTAssertEqual(
            service.defaultServerSourceKey(for: [], currentTrack: currentTrack),
            "plex:account:server-b"
        )
        XCTAssertNil(service.defaultServerSourceKey(for: [], currentTrack: nil))
    }

    /// "Add to <merged playlist>" lands on the group's copy on the song's own server, as the Add to Playlist sheet
    /// picks it; with merging off, or for a standalone playlist, on the named playlist.
    func testAddTargetFollowsTheSheetRuleForMergedGroups() {
        let apple = MusicSourceIdentifier.appleMusic.compositeKey
        let a = Playlist(id: "a", key: "/a", title: "Focus", sourceCompositeKey: "plex:account:server-a")
        let b = Playlist(id: "b", key: "/b", title: "focus", sourceCompositeKey: "plex:account:server-b")
        let am = Playlist(id: "am", key: "am", title: "Focus", sourceCompositeKey: apple)
        let solo = Playlist(id: "solo", key: "/solo", title: "Solo", sourceCompositeKey: "plex:account:server-a")
        let onlyPlex = [a, b, solo]
        let withApple = [a, b, am]
        var off = EnsembleMergingPreferences.default
        off.mergePlaylists = false

        let songA = makeTrack(id: "t", sourceCompositeKey: "plex:account:server-a:library")
        let songB = makeTrack(id: "t", sourceCompositeKey: "plex:account:server-b:library")
        let songC = makeTrack(id: "t", sourceCompositeKey: "plex:account:server-c:library")
        let songApple = makeTrack(id: "t", sourceCompositeKey: apple)

        let cases: [(name: String, named: Playlist, song: Track, visible: [Playlist], preferences: EnsembleMergingPreferences, expected: String?)] = [
            ("song on the representative's server", a, songA, onlyPlex, .default, "a"),
            ("song on the other server", a, songB, onlyPlex, .default, "b"),
            ("named copy is on the other server", b, songA, onlyPlex, .default, "a"),
            ("song's server has no copy", a, songC, onlyPlex, .default, nil),
            ("Apple Music song with an Apple Music copy", a, songApple, withApple, .default, "am"),
            ("Plex song with an Apple Music copy present", am, songA, withApple, .default, "a"),
            ("Apple Music song, Plex copies only", a, songApple, onlyPlex, .default, nil),
            ("merging off keeps the named playlist", a, songB, onlyPlex, off, "a"),
            ("standalone playlist keeps itself", solo, songB, onlyPlex, .default, "solo"),
            ("hidden playlist is never a target, merging", Playlist(id: "h", key: "/h", title: "Hidden", sourceCompositeKey: "plex:account:server-a"), songA, onlyPlex, .default, nil),
            ("hidden playlist is never a target, merging off", Playlist(id: "h", key: "/h", title: "Hidden", sourceCompositeKey: "plex:account:server-a"), songA, onlyPlex, off, nil)
        ]
        for testCase in cases {
            XCTAssertEqual(
                service.addTarget(for: testCase.named, tracks: [testCase.song], currentTrack: nil, among: testCase.visible, preferences: testCase.preferences)?.id,
                testCase.expected, testCase.name
            )
        }
    }

    func testCompatibleTrackCountUsesServerIdentityStrictly() {
        let tracks = [
            makeTrack(id: "same-library", sourceCompositeKey: "plex:account:server:library-a"),
            makeTrack(id: "same-server", sourceCompositeKey: "plex:account:server:library-b"),
            makeTrack(id: "other-server", sourceCompositeKey: "plex:account:other:library"),
            makeTrack(id: "unknown", sourceCompositeKey: nil)
        ]
        let playlist = makePlaylist(sourceCompositeKey: "plex:account:server:playlist-library")

        XCTAssertEqual(service.compatibleTrackCount(tracks, for: playlist), 2)
        XCTAssertEqual(service.compatibleTrackCount(tracks, forServerSourceKey: "plex:account:server"), 2)
        XCTAssertEqual(service.compatibleTrackCount(tracks, forServerSourceKey: "plex:account:missing"), 0)
        XCTAssertEqual(service.compatibleTrackCount(tracks, forServerSourceKey: nil), 0)
    }

    func testCompatibleTracksDedupeAndRejectUnknownSources() {
        let tracks = [
            makeTrack(id: "same", sourceCompositeKey: "plex:account:server:library-a"),
            makeTrack(id: "same", sourceCompositeKey: "plex:account:server:library-a"),
            makeTrack(id: "other", sourceCompositeKey: "plex:account:other:library"),
            makeTrack(id: "unknown", sourceCompositeKey: nil)
        ]

        let compatible = service.tracks(tracks, compatibleWithServerSourceKey: "plex:account:server")

        XCTAssertEqual(compatible.map(\.id), ["same"])
        XCTAssertEqual(compatible[0].sourceCompositeKey, "plex:account:server:library-a")
        XCTAssertTrue(service.tracks(tracks, compatibleWithServerSourceKey: nil).isEmpty)
    }

    func testExcludingExistingTracksUsesSourceScopedIdentity() {
        let tracks = [
            makeTrack(id: "already-present", sourceCompositeKey: "plex:account:server:library-a"),
            makeTrack(id: "same-id-other-source", sourceCompositeKey: "plex:account:server:library-a"),
            makeTrack(id: "new", sourceCompositeKey: "plex:account:server:library-a")
        ]
        let existingTracks = [
            makeTrack(id: "already-present", sourceCompositeKey: "plex:account:server:library-a"),
            makeTrack(id: "same-id-other-source", sourceCompositeKey: "plex:account:other:library")
        ]

        let remaining = service.tracks(tracks, excluding: existingTracks)

        XCTAssertEqual(remaining.map(\.id), ["same-id-other-source", "new"])
    }

    func testAppleMusicPlaylistAcceptsOnlyAppleMusicTracks() {
        let apple = makeTrack(id: "apple", sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey)
        let plex = makeTrack(id: "plex", sourceCompositeKey: "plex:account:server:library")

        XCTAssertEqual(
            service.defaultServerSourceKey(for: [apple], currentTrack: nil),
            MusicSourceIdentifier.appleMusic.compositeKey
        )
        XCTAssertEqual(
            service.tracks([apple, apple, plex], compatibleWithServerSourceKey: MusicSourceIdentifier.appleMusic.compositeKey).map(\.id),
            ["apple"]
        )
        XCTAssertEqual(
            service.compatibleTrackCount([apple, plex], forServerSourceKey: MusicSourceIdentifier.appleMusic.compositeKey),
            1
        )
    }

    func testAppleMusicDuplicateMatchesCatalogAndLibraryRepresentations() {
        let catalogTrack = makeAppleTrack(id: "1752214923", key: "apple-catalog")
        let libraryTrack = makeAppleTrack(
            id: "i.kGOb19mSB4rKq9",
            key: "apple-library:i.kGOb19mSB4rKq9",
            albumName: "Espresso - Single"
        )

        XCTAssertTrue(service.tracks([catalogTrack], excluding: [libraryTrack]).isEmpty)
        XCTAssertEqual(
            service.tracks([catalogTrack, libraryTrack], compatibleWithServerSourceKey: MusicSourceIdentifier.appleMusic.compositeKey).count,
            1
        )
    }

    func testAppleMusicTracksWithDifferentCatalogIDsAreNotDeduplicatedByMetadata() {
        let first = makeAppleTrack(id: "catalog-1", key: "apple-catalog")
        let second = makeAppleTrack(id: "catalog-2", key: "apple-catalog")

        XCTAssertEqual(
            service.tracks(
                [first, second],
                compatibleWithServerSourceKey: MusicSourceIdentifier.appleMusic.compositeKey
            ).map(\.id),
            ["catalog-1", "catalog-2"]
        )
    }

    func testPlaylistCreationOptionsListOnlySourcesThatCanTakeAPlaylist() {
        let account = PlexAccountConfig(
            id: "account",
            authToken: "token",
            servers: [
                makeServer(id: "mixed", name: "Zebra Server", enabledLibraries: [false, true]),
                makeServer(id: "off", name: "Off Server", enabledLibraries: [false, false]),
                makeServer(id: "empty", name: "Empty Server", enabledLibraries: []),
            ]
        )

        XCTAssertEqual(
            NowPlayingViewModel.playlistCreationOptions(plexAccounts: [account], includesAppleMusic: true),
            [
                PlaylistServerOption(
                    id: MusicSourceIdentifier.appleMusic.compositeKey,
                    name: MusicSourceType.appleMusic.capabilities.displayName
                ),
                PlaylistServerOption(id: "plex:account:mixed", name: "Zebra Server")
            ]
        )
        XCTAssertEqual(
            NowPlayingViewModel.playlistCreationOptions(plexAccounts: [account], includesAppleMusic: false).map(\.id),
            ["plex:account:mixed"]
        )
    }

    func testMatchingPlaylistUsesNormalizedTitleAndExactSource() {
        let apple = makePlaylist(
            id: "apple",
            title: "  Mixed Queue ",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        let plex = makePlaylist(
            id: "plex",
            title: "Mixed Queue",
            sourceCompositeKey: "plex:account:server:library"
        )

        XCTAssertEqual(
            service.playlist(
                named: "mixed queue",
                forServerSourceKey: "plex:account:server",
                in: [apple, plex]
            )?.id,
            "plex"
        )
        XCTAssertNil(
            service.playlist(
                named: "Mixed Queue",
                forServerSourceKey: "plex:account:other",
                in: [apple, plex]
            )
        )
    }

    /// An add sends only what the server's current membership lacks: all present sends nothing, some present sends
    /// the missing ones, and the cache is never consulted here.
    func testLiveMembershipFiltersWhatIsSent() {
        let key = "plex:account:server:library"
        let a = makeTrack(id: "A", sourceCompositeKey: key)
        let b = makeTrack(id: "B", sourceCompositeKey: key)
        let member = { (id: String) in PlaylistTrackSnapshot(ratingKey: id, title: id) }
        let cases: [([Track], [PlaylistTrackSnapshot], [String])] = [
            ([a], [member("A")], []),
            ([a, b], [member("A")], ["B"]),
            ([a, b], [], ["A", "B"]),
            ([a, b], [member("A"), member("B"), member("C")], [])
        ]
        for (tracks, members, expected) in cases {
            XCTAssertEqual(service.tracks(tracks, excludingMembers: members).map(\.id), expected)
        }
    }

    /// Apple Music: only a shared ID suppresses a send. The same title, artist and duration with different or missing
    /// IDs (a clean and an explicit version) is still sent.
    func testLiveMembershipSuppressesAppleMusicOnProvenIdentityOnly() {
        let explicit = makeAppleTrack(id: "catalog-explicit", key: "apple-catalog")
        let member = { (id: String, key: String) in
            PlaylistTrackSnapshot(ratingKey: id, key: key, title: "Espresso", artistName: "Sabrina Carpenter", duration: 175.5)
        }
        let cases: [(PlaylistTrackSnapshot, Bool)] = [
            (member("catalog-explicit", "apple-library-catalog:x"), true),
            (member("i.lib1", "apple-library-catalog:catalog-explicit"), true),
            (member("catalog-clean", "apple-catalog"), false),
            (member("i.lib2", "apple-library:i.lib2"), false),
            (member("i.lib3", ""), false)
        ]
        for (snapshot, suppressed) in cases {
            XCTAssertEqual(service.tracks([explicit], excludingMembers: [snapshot]).isEmpty, suppressed, snapshot.ratingKey)
        }
    }

    private func makeServer(id: String, name: String, enabledLibraries: [Bool]) -> PlexServerConfig {
        PlexServerConfig(
            id: id,
            name: name,
            url: "https://\(id).example.com",
            token: "token",
            libraries: enabledLibraries.enumerated().map { index, isEnabled in
                PlexLibraryConfig(id: "\(index)", key: "\(index)", title: "Library \(index)", isEnabled: isEnabled)
            }
        )
    }

    private func makeTrack(id: String, sourceCompositeKey: String?) -> Track {
        Track(
            id: id,
            key: "/tracks/\(id)",
            title: "Track \(id)",
            sourceCompositeKey: sourceCompositeKey
        )
    }

    private func makePlaylist(
        id: String = "playlist",
        title: String = "Playlist",
        sourceCompositeKey: String?
    ) -> Playlist {
        Playlist(
            id: id,
            key: "/playlists/\(id)",
            title: title,
            sourceCompositeKey: sourceCompositeKey
        )
    }

    private func makeAppleTrack(id: String, key: String, albumName: String = "Short n' Sweet (Deluxe)") -> Track {
        Track(
            id: id,
            key: key,
            title: "Espresso",
            artistName: "Sabrina Carpenter",
            albumName: albumName,
            duration: 175.5,
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
    }
}
