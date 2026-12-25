import XCTest
@testable import EnsembleRules

final class TrackPlatformPlayabilityTests: XCTestCase {
    func testOnlyLibraryOnlyAppleMusicIsUnplayableAndOnlyOnTVOS() {
        let cases: [(isAppleMusic: Bool, hasCatalogID: Bool, isTVOS: Bool, unplayable: Bool)] = [
            (true, false, true, true),    // library-only Apple Music on tvOS
            (true, true, true, false),    // has a catalog ID
            (false, false, true, false),  // Plex
            (true, false, false, false)   // same song on iOS and macOS
        ]
        for c in cases {
            let reason = Track.platformUnplayableReason(isAppleMusic: c.isAppleMusic, hasCatalogID: c.hasCatalogID, isTVOS: c.isTVOS)
            XCTAssertEqual(reason != nil, c.unplayable, "\(c)")
        }
    }

    func testLibraryOnlyKeyHasNoCatalogID() {
        let source = MusicSourceIdentifier.appleMusic.compositeKey
        let libraryOnly = Track(id: "i.1", key: "apple-library:i.1", title: "A", duration: 1, sourceCompositeKey: source)
        let withCatalog = Track(id: "i.2", key: "apple-library-catalog:123", title: "B", duration: 1, sourceCompositeKey: source)
        XCTAssertNil(libraryOnly.appleMusicCatalogID)
        XCTAssertEqual(withCatalog.appleMusicCatalogID, "123")
        XCTAssertTrue(libraryOnly.isPlayable, "macOS and iOS play it")
    }
}
