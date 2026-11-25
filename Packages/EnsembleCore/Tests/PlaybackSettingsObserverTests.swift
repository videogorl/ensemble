import XCTest
@testable import EnsembleCore

final class PlaybackSettingsObserverTests: XCTestCase {
    func testPollChangesIgnoresUnchangedSettings() {
        let defaults = makeDefaults()
        defaults.set(
            AudioQualityPreference.defaultStreamingQuality,
            forKey: AudioQualityPreference.streamingQualityKey
        )

        let observer = PlaybackSettingsObserver(defaults: defaults)

        XCTAssertEqual(observer.pollChanges(), PlaybackSettingsChange(streamingQuality: nil))
    }

    func testPollChangesReportsOnlyChangedSettings() {
        let defaults = makeDefaults()
        defaults.set(
            AudioQualityPreference.defaultStreamingQuality,
            forKey: AudioQualityPreference.streamingQualityKey
        )
        let observer = PlaybackSettingsObserver(defaults: defaults)

        defaults.set("low", forKey: AudioQualityPreference.streamingQualityKey)
        XCTAssertEqual(observer.pollChanges(), PlaybackSettingsChange(streamingQuality: "low"))
    }

    func testStoredStreamingQualityDefaultsToHighWhenUnset() {
        let defaults = makeDefaults()

        XCTAssertEqual(
            AudioQualityPreference.storedStreamingQuality(in: defaults),
            AudioQualityPreference.defaultStreamingQuality
        )
    }

    func testCellularStreamingDefaultsToEnabledWhenUnset() {
        let defaults = makeDefaults()

        XCTAssertTrue(AudioQualityPreference.storedAllowStreamingOnCellular(in: defaults))
    }

    func testStoredDownloadQualityDefaultsToHighWhenUnset() {
        let defaults = makeDefaults()

        XCTAssertEqual(
            AudioQualityPreference.storedDownloadQuality(in: defaults),
            AudioQualityPreference.defaultDownloadQuality
        )
    }

    func testAuroraVisualizationDefaultsToEnabledWhenUnset() {
        let defaults = makeDefaults()

        XCTAssertEqual(
            AuroraVisualizationPreference.storedEnabled(in: defaults),
            AuroraVisualizationPreference.defaultEnabled
        )
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "PlaybackSettingsObserverTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
