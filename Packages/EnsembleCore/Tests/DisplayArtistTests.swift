import EnsembleCore
import XCTest

final class DisplayArtistTests: XCTestCase {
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
