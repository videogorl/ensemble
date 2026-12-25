import EnsembleCore
import XCTest

final class TrackPlaybackIdentityTests: XCTestCase {
    func testMediaModelsUseSourceScopedID() {
        let album = Album(
            id: "456",
            key: "/library/metadata/456",
            title: "Album",
            sourceCompositeKey: "plex:account:server:1"
        )
        let artist = Artist(
            id: "789",
            key: "/library/metadata/789",
            name: "Artist",
            sourceCompositeKey: "plex:account:server:1"
        )
        let playlist = Playlist(
            id: "321",
            key: "/playlists/321/items",
            title: "Playlist",
            sourceCompositeKey: "plex:account:server"
        )
        let hubItem = HubItem(
            id: "654",
            type: "album",
            title: "Hub Album",
            subtitle: "Artist",
            thumbPath: nil,
            year: nil,
            sourceCompositeKey: "plex:account:server:1",
            album: album
        )

        XCTAssertEqual(album.sourceScopedID, "plex:account:server:1||456")
        XCTAssertEqual(artist.sourceScopedID, "plex:account:server:1||789")
        XCTAssertEqual(playlist.sourceScopedID, "plex:account:server||321")
        XCTAssertEqual(hubItem.sourceScopedID, "plex:account:server:1||654")
    }
}
