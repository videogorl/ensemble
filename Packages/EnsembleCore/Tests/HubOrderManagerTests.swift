import XCTest

@testable import EnsembleCore

final class HubOrderManagerTests: XCTestCase {
    private final class CountingDefaults: UserDefaults, @unchecked Sendable {
        var reads = 0

        override func stringArray(forKey defaultName: String) -> [String]? {
            reads += 1
            return super.stringArray(forKey: defaultName)
        }
    }

    func testHubOrderReadsEachKeyOnceAndTracksSavesAndResets() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(CountingDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = HubOrderManager(userDefaults: defaults)
        let hubs = ["a", "b"].map { Hub(id: $0, title: $0, type: "album", items: []) }
        defaults.set(["b", "a"], forKey: "hub_order_feed")
        for _ in 0..<3 {
            XCTAssertEqual(manager.applyOrder(to: hubs, for: "feed").map(\.id), ["b", "a"])
            XCTAssertNil(manager.loadOrder(for: "other"))
        }
        XCTAssertEqual(defaults.reads, 2)

        manager.saveOrder(["a"], for: "feed")
        manager.saveDefaultOrder(["b"], for: "feed")
        XCTAssertEqual(manager.loadOrder(for: "feed"), ["a"])
        manager.resetOrder(for: "feed")
        XCTAssertNil(manager.loadOrder(for: "feed"))
        XCTAssertNil(defaults.object(forKey: "hub_order_feed"))
        XCTAssertEqual(manager.applyDefaultOrder(to: hubs, for: "feed").map(\.id), ["b", "a"])
        XCTAssertEqual(defaults.reads, 2)
    }
}
