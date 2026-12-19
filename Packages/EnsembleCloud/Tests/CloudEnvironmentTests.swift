import XCTest
@testable import EnsembleCloud

final class CloudEnvironmentTests: XCTestCase {
    /// A profile as it sits in a built app: a property list inside signature bytes.
    private func profile(entitlements: String) -> Data {
        var data = Data([0x30, 0x82, 0x00, 0xFF])
        data.append(Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Entitlements</key><dict>\(entitlements)</dict></dict></plist>
        """.utf8))
        data.append(Data([0xA0, 0x82, 0x01]))
        return data
    }

    func testOnlyADevelopmentProfileMeansTheDevelopmentEnvironment() {
        let cases: [(String, CloudEnvironment)] = [
            ("<key>get-task-allow</key><true/>", .development),
            ("<key>get-task-allow</key><false/>", .production), // ad hoc and App Store
            ("<key>aps-environment</key><string>production</string>", .production),
        ]
        for (entitlements, expected) in cases {
            XCTAssertEqual(CloudEnvironment.environment(profile: profile(entitlements: entitlements)), expected, entitlements)
        }
        XCTAssertEqual(CloudEnvironment.environment(profile: Data("not a profile".utf8)), .unknown)
    }
}
