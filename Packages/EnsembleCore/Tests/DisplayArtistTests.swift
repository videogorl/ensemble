import EnsembleCore
import XCTest

final class DisplayArtistTests: XCTestCase {
    func testGroupMergesNormalizedNamesAndPreservesBackingArtists() {
        let subscriber = Artist(
            id: "11617",
            key: "/library/metadata/11617",
            name: "AJR",
            sourceCompositeKey: "plex:subscriber:server:3"
        )
        let freeShared = Artist(
            id: "11617",
            key: "/library/metadata/11617",
            name: "ajr",
            sourceCompositeKey: "plex:free:server:3"
        )
        let testLibrary = Artist(
            id: "1",
            key: "/library/metadata/1",
            name: "A J R",
            sourceCompositeKey: "plex:free:test-server:1"
        )

        let grouped = DisplayArtist.group([subscriber, freeShared, testLibrary])

        XCTAssertEqual(grouped.count, 2)
        XCTAssertEqual(grouped[0].name, "AJR")
        XCTAssertTrue(grouped[0].isMerged)
        XCTAssertEqual(grouped[0].artists.map(\.sourceScopedID), [
            "plex:subscriber:server:3||11617",
            "plex:free:server:3||11617"
        ])
        XCTAssertFalse(grouped[1].isMerged)
        XCTAssertEqual(grouped[1].primaryArtist.sourceScopedID, "plex:free:test-server:1||1")
    }

    func testArtistGroupingMatchesFeedForTypographicVariants() {
        for names in [["Guns N’ Roses", "GUNS N' ROSES"], ["half•alive", "half·alive", "half-alive"]] {
            let artists = names.enumerated().map { index, name in
                Artist(id: "\(index)", key: "/artist/\(index)", name: name, sourceCompositeKey: "plex:a:s:\(index)")
            }
            let feedItems = artists.map {
                HubItem(id: $0.id, type: "artist", title: $0.name, subtitle: nil, thumbPath: nil,
                        year: nil, sourceCompositeKey: $0.sourceCompositeKey!, artist: $0)
            }
            let expectedIDs = [artists.map(\.id)]
            XCTAssertEqual(DisplayArtist.group(artists).map { $0.artists.map(\.id) }, expectedIDs)
            XCTAssertEqual(DisplayHubItem.group(feedItems).map { $0.items.map(\.id) }, expectedIDs)
            XCTAssertEqual(DisplayArtist.group(artists).first?.name, names[0])
        }
    }

    func testGroupUsesSourceScopedIDForSingles() {
        let artist = Artist(
            id: "42",
            key: "/library/metadata/42",
            name: "The Cars",
            sourceCompositeKey: "plex:account:server:1"
        )

        let grouped = DisplayArtist.group([artist])

        XCTAssertEqual(grouped.first?.id, "single:plex:account:server:1||42")
    }

    func testMergedArtistUsesArtworkBackedArtistForArtwork() {
        let missingArtwork = Artist(
            id: "1",
            key: "/library/metadata/1",
            name: "AJR",
            sourceCompositeKey: "plex:test:server:1"
        )
        let artworkBacked = Artist(
            id: "11617",
            key: "/library/metadata/11617",
            name: "AJR",
            thumbPath: "/library/metadata/11617/thumb/1779789836",
            sourceCompositeKey: "plex:main:server:3"
        )

        let displayArtist = DisplayArtist.merged(
            name: "AJR",
            normalizedName: "ajr",
            artists: [missingArtwork, artworkBacked]
        )

        XCTAssertEqual(displayArtist.primaryArtist.sourceScopedID, "plex:test:server:1||1")
        XCTAssertEqual(displayArtist.artworkArtist.sourceScopedID, "plex:main:server:3||11617")
        XCTAssertEqual(displayArtist.thumbPath, "/library/metadata/11617/thumb/1779789836")
    }

    func testGroupUsesPreferredLibraryDisplayName() {
        let apple = Artist(
            id: "apple-1",
            key: "apple-1",
            name: "Panic! At The Disco",
            sourceCompositeKey: "appleMusic:device:system:library"
        )
        let plex = Artist(
            id: "plex-1",
            key: "/library/metadata/plex-1",
            name: "Panic! at the Disco",
            sourceCompositeKey: "plex:acct:srv:1"
        )

        let grouped = DisplayArtist.group(
            [apple, plex],
            preferences: EnsembleMergingPreferences(
                isEnabled: true,
                mergeArtists: true,
                preferredSourceKeys: ["plex:acct:srv:1", "appleMusic:device:system:library"]
            )
        )

        XCTAssertEqual(grouped.count, 1)
        XCTAssertEqual(grouped[0].name, "Panic! at the Disco")
        XCTAssertEqual(grouped[0].primaryArtist.name, "Panic! at the Disco")
    }

    func testGroupAlwaysUnifiesArtistsEvenWhenMergingIsOff() {
        let apple = Artist(
            id: "apple-1",
            key: "apple-1",
            name: "Metric",
            sourceCompositeKey: "appleMusic:device:system:library"
        )
        let plex = Artist(
            id: "plex-1",
            key: "/library/metadata/plex-1",
            name: "METRIC",
            sourceCompositeKey: "plex:acct:srv:1"
        )
        let preferences = EnsembleMergingPreferences(
            isEnabled: false,
            mergeArtists: false,
            preferredSourceKeys: ["plex:acct:srv:1", "appleMusic:device:system:library"]
        )

        let grouped = DisplayArtist.group([apple, plex], preferences: preferences)
        XCTAssertEqual(grouped.count, 1)
        XCTAssertTrue(grouped[0].isMerged)
        XCTAssertEqual(grouped[0].name, "METRIC")
        XCTAssertEqual(grouped[0].artists.map(\.id), ["plex-1", "apple-1"])

        let hubItems = [
            HubItem(
                id: apple.id, type: "artist", title: apple.name, subtitle: nil, thumbPath: nil,
                year: nil, sourceCompositeKey: apple.sourceCompositeKey!, artist: apple),
            HubItem(
                id: plex.id, type: "artist", title: plex.name, subtitle: nil, thumbPath: nil,
                year: nil, sourceCompositeKey: plex.sourceCompositeKey!, artist: plex),
        ]
        let groupedHubs = DisplayHubItem.group(hubItems, preferences: preferences)
        XCTAssertEqual(groupedHubs.count, 1)
        XCTAssertEqual(groupedHubs[0].items.map(\.id), ["plex-1", "apple-1"])
    }
}
