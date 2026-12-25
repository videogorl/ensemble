import EnsembleSupport
import XCTest

final class EnsembleDirectoriesTests: XCTestCase {
    func testTestProcessesNeverUseTheUsersFolders() {
        let temporary = FileManager.default.temporaryDirectory.path
        XCTAssertTrue(EnsembleDirectories.documents.path.hasPrefix(temporary))
        XCTAssertTrue(EnsembleDirectories.applicationSupport.path.hasPrefix(temporary))
    }
}
