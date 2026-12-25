import XCTest
@testable import EnsembleUI

final class PlatformAndDragPolicyTests: XCTestCase {
    func testToastDismissalRequiresUpwardVerticalSwipe() {
        for (translation, expected) in [
            (CGSize(width: 0, height: -30), true),
            (CGSize(width: 20, height: -60), true),
            (CGSize(width: 0, height: -29), false),
            (CGSize(width: 0, height: 60), false),
            (CGSize(width: -60, height: -30), false),
            (CGSize(width: -50, height: -50), false),
            (.zero, false)
        ] {
            XCTAssertEqual(ToastBannerView.shouldDismiss(for: translation), expected, "\(translation)")
        }
    }

    func testPlatformPolicySelectsNavigationAndCommands() {
        let phone = EnsemblePlatformFeaturePolicy.resolve(family: .iPhone)
        XCTAssertEqual(phone.rootNavigationShell, .tabs)
        XCTAssertFalse(phone.usesNativeBrowse)
        XCTAssertTrue(phone.commandPolicy.providesSettingsShortcut)
        XCTAssertTrue(phone.commandPolicy.providesRefreshCommand)

        let iPad = EnsemblePlatformFeaturePolicy.resolve(family: .iPad)
        XCTAssertEqual(iPad.rootNavigationShell, .nativeBrowse)
        XCTAssertTrue(iPad.usesNativeBrowse)

        let mac = EnsemblePlatformFeaturePolicy.resolve(family: .macOS)
        XCTAssertEqual(mac.rootNavigationShell, .nativeBrowse)
        XCTAssertTrue(mac.usesNativeBrowse)
        XCTAssertTrue(mac.commandPolicy.providesPlaybackCommandMenu)
    }

    func testDragExportPolicyDefaults() {
        XCTAssertTrue(MediaDragExportPolicy.supportsExternalFilePromise(for: .track))
        XCTAssertFalse(MediaDragExportPolicy.supportsExternalFilePromise(for: .album))
        XCTAssertFalse(MediaDragExportPolicy.supportsExternalFilePromise(for: .playlist))
    }

    func testRootSidebarColumnWidthRemainsResizable() {
        XCTAssertLessThan(RootSidebarColumnWidth.minimum, RootSidebarColumnWidth.ideal)
        XCTAssertLessThan(RootSidebarColumnWidth.ideal, RootSidebarColumnWidth.maximum)
    }
}
