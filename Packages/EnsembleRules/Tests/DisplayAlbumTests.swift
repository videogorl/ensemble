@testable import EnsembleRules
import EnsembleDomain
import XCTest

final class DisplayAlbumTests: XCTestCase {
    func testAlbumFamilyGroupingRetainsSourcesAndKeepsDistinctEditionsSeparate() {
        let plex = Album(
            id: "plex",
            key: "/plex",
            title: "Synthetica (Deluxe Edition)",
            artistName: "Metric",
            year: 2012,
            trackCount: 16,
            sourceCompositeKey: "plex:a:s:3"
        )
        let apple = Album(
            id: "apple",
            key: "/apple",
            title: "Synthetica (Deluxe Edition)",
            artistName: "Metric",
            year: 2012,
            trackCount: 16,
            sourceCompositeKey: "appleMusic:a:d:l"
        )
        let standard = Album(
            id: "standard",
            key: "/standard",
            title: "Synthetica",
            artistName: "Metric",
            year: 2012,
            trackCount: 11,
            sourceCompositeKey: "plex:a:s:3"
        )
        let missingYear = Album(
            id: "unknown",
            key: "/unknown",
            title: "Synthetica (Deluxe Edition)",
            artistName: "Metric",
            sourceCompositeKey: "plex:a:other:3"
        )
        let preferences = EnsembleMergingPreferences(
            mergeAlbums: true,
            preferredSourceKeys: ["appleMusic:a:d:l", "plex:a:s:3"]
        )

        let groups = DisplayAlbum.group([plex, apple, standard, missingYear], preferences: preferences)

        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups[0].albums.map(\.id), ["apple", "plex"])
        XCTAssertEqual(groups[0].primaryAlbum.id, "apple")
        XCTAssertEqual(groups[1].primaryAlbum.id, "standard")
        XCTAssertEqual(groups[2].primaryAlbum.id, "unknown")
    }

    func testAlbumTrackProjectionKeepsSourceCopiesInTrackOrder() {
        let plexSource = "plex:a:s:3"
        let appleSource = "appleMusic:a:d:l"
        let tracks = [
            makeTrack(id: "plex-14", title: "Breathing Underwater", number: 14, duration: 230, source: plexSource),
            makeTrack(id: "plex-15", title: "Gimme Sympathy", number: 15, duration: 210, source: plexSource),
            makeTrack(id: "plex-16", title: "Black Sheep", number: 16, duration: 250, source: plexSource),
            makeTrack(id: "apple-14", title: "Breathing Underwater", number: 14, duration: 230, source: appleSource),
            makeTrack(id: "apple-15", title: "Gimme Sympathy", number: 15, duration: 215, source: appleSource),
            makeTrack(id: "apple-16", title: "Black Sheep", number: 16, duration: 250, source: appleSource),
        ]

        let separate = MergingProjection.albumTracks(
            tracks,
            preferences: EnsembleMergingPreferences(
                mergeTracks: false,
                preferredSourceKeys: [plexSource, appleSource]
            )
        )
        let merged = MergingProjection.albumTracks(
            tracks,
            preferences: EnsembleMergingPreferences(
                mergeTracks: true,
                preferredSourceKeys: [plexSource, appleSource]
            )
        )

        XCTAssertEqual(separate.map(\.id), ["plex-14", "apple-14", "plex-15", "apple-15", "plex-16", "apple-16"])
        XCTAssertEqual(merged.map(\.id), ["plex-14", "plex-15", "apple-15", "plex-16"])
        XCTAssertEqual(
            MergingProjection.mutationCandidates(
                for: merged[0],
                in: tracks,
                preferences: EnsembleMergingPreferences(
                    mergeTracks: true,
                    preferredSourceKeys: [plexSource, appleSource]
                )
            ).map(\.id),
            ["plex-14", "apple-14"]
        )
        XCTAssertEqual(
            MergingProjection.mutationCandidates(
                for: merged[2],
                in: tracks,
                preferences: EnsembleMergingPreferences(
                    mergeTracks: true,
                    preferredSourceKeys: [plexSource, appleSource]
                )
            ).map(\.id),
            ["apple-15"]
        )

        let preferences = EnsembleMergingPreferences(
            mergeTracks: true,
            preferredSourceKeys: [plexSource, appleSource]
        )
        let index = MergingProjection.TrackMutationIndex(tracks: tracks, preferences: preferences)
        XCTAssertEqual(index.candidates(for: merged[0]).map(\.id), ["plex-14", "apple-14"])
        XCTAssertEqual(index.candidates(for: merged[2]).map(\.id), ["apple-15"])
        XCTAssertTrue(index.matches(tracks: tracks, preferences: preferences))
        XCTAssertFalse(index.matches(tracks: Array(tracks.dropLast()) + [tracks[0]], preferences: preferences))
    }

    func testDisplayedGroupExcludesHiddenAndDisabledSourcesAndRejectsHiddenTarget() {
        let hiddenPlex = "plex:acct:srv:hidden"
        let visibleApple = "appleMusic:device:system:library"
        let disabledPlex = "plex:acct:srv:disabled"

        let hiddenAlbum = Album(
            id: "h1", key: "/h1", title: "Synthetica", artistName: "Metric",
            albumArtist: "Metric", year: 2012, sourceCompositeKey: hiddenPlex
        )
        let visibleAlbum = Album(
            id: "v1", key: "/v1", title: "Synthetica", artistName: "Metric",
            albumArtist: "Metric", year: 2012, sourceCompositeKey: visibleApple
        )
        let disabledAlbum = Album(
            id: "d1", key: "/d1", title: "Synthetica", artistName: "Metric",
            albumArtist: "Metric", year: 2012, sourceCompositeKey: disabledPlex
        )

        let enabledSources = [
            MusicSourceIdentifier(type: .plex, accountId: "acct", serverId: "srv", libraryId: "hidden"),
            MusicSourceIdentifier.appleMusic,
        ]
        let config = SourceConfigurationSnapshot(
            configuredSources: enabledSources + [
                MusicSourceIdentifier(type: .plex, accountId: "acct", serverId: "srv", libraryId: "disabled")
            ],
            enabledSources: enabledSources,
            authoritativeSourceTypes: [.plex, .appleMusic],
            hasAnySources: true,
            isAuthoritative: true
        )
        let prefs = EnsembleMergingPreferences(
            isEnabled: true,
            mergeAlbums: true,
            preferredSourceKeys: [hiddenPlex, visibleApple]
        )

        let resolved = DisplayAlbum.displayedGroup(
            for: visibleAlbum,
            among: [hiddenAlbum, visibleAlbum, disabledAlbum],
            hiddenSourceCompositeKeys: [hiddenPlex],
            sourceConfiguration: config,
            hiddenMedia: .empty,
            preferences: prefs
        )
        XCTAssertEqual(resolved?.albums.map(\.sourceScopedID), [visibleAlbum.sourceScopedID])

        let hiddenTarget = DisplayAlbum.displayedGroup(
            for: hiddenAlbum,
            among: [hiddenAlbum, visibleAlbum],
            hiddenSourceCompositeKeys: [hiddenPlex],
            sourceConfiguration: config,
            hiddenMedia: .empty,
            preferences: prefs
        )
        XCTAssertNil(hiddenTarget)

        let hiddenByMedia = DisplayAlbum.displayedGroup(
            for: visibleAlbum,
            among: [visibleAlbum],
            hiddenSourceCompositeKeys: [],
            sourceConfiguration: config,
            hiddenMedia: HiddenMediaSnapshot(identities: [
                HiddenMediaIdentity(kind: .album, itemID: "v1", sourceCompositeKey: visibleApple)
            ]),
            preferences: prefs
        )
        XCTAssertNil(hiddenByMedia)
    }

    func testMergingProjectionFailsOverToPlayableCopyWhenPreferredIsOffline() {
        let plexSource = "plex:a:s:3"
        let appleSource = "appleMusic:a:d:l"
        let plexCopy = makeTrack(
            id: "plex-1", title: "Breathing Underwater", number: 1, duration: 230, source: plexSource)
        let appleCopy = makeTrack(
            id: "apple-1", title: "Breathing Underwater", number: 1, duration: 230, source: appleSource)
        let plexOnly = makeTrack(id: "plex-2", title: "Dreams So Real", number: 2, duration: 200, source: plexSource)
        let preferences = EnsembleMergingPreferences(
            isEnabled: true,
            mergeTracks: true,
            preferredSourceKeys: [plexSource, appleSource]
        )

        let offlineFailover = MergingProjection.albumTracks(
            [plexCopy, appleCopy, plexOnly],
            preferences: preferences,
            canPlay: { $0.sourceCompositeKey == appleSource }
        )
        XCTAssertEqual(offlineFailover.map(\.id), ["apple-1", "plex-2"])

        let preferredPlayable = MergingProjection.albumTracks(
            [plexCopy, appleCopy, plexOnly],
            preferences: preferences,
            canPlay: { _ in true }
        )
        XCTAssertEqual(preferredPlayable.map(\.id), ["plex-1", "plex-2"])

        let neitherPlayable = MergingProjection.albumTracks(
            [plexCopy, appleCopy],
            preferences: preferences,
            canPlay: { _ in false }
        )
        XCTAssertEqual(neitherPlayable.map(\.id), ["plex-1"])

        let flatFailover = MergingProjection.tracks(
            [plexCopy, appleCopy, plexOnly],
            preferences: preferences,
            canPlay: { $0.sourceCompositeKey == appleSource }
        )
        XCTAssertEqual(flatFailover.map(\.id), ["apple-1", "plex-2"])
    }

    private func makeTrack(
        id: String,
        title: String,
        number: Int,
        duration: TimeInterval,
        source: String
    ) -> Track {
        Track(
            id: id,
            key: "/\(id)",
            title: title,
            artistName: "Metric",
            albumName: "Synthetica (Deluxe Edition)",
            trackNumber: number,
            duration: duration,
            sourceCompositeKey: source
        )
    }
}
