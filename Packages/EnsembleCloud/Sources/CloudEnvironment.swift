import Foundation
#if os(macOS)
import Security
#endif

/// The iCloud environment this build talks to. Each one keeps its own files (see
/// `SettingsCloudStore.defaultDirectory`): sync state saved against one environment (change tokens,
/// record tags, unsent edits) must never reach the other when a device moves between a
/// development build and a TestFlight build.
///
/// CloudKit has no call that reports the environment, so it is read from how the build was signed.
enum CloudEnvironment: String {
    case development = "Development"
    case production = "Production"
    /// The signing could not be read. Kept apart from both, so a wrong guess can never mix them.
    case unknown = "Unknown"

    static let current: CloudEnvironment = {
        #if targetEnvironment(simulator)
        return .development // A simulator build is never signed for distribution.
        #elseif os(macOS)
        // The entitlement CloudKit itself reads. A build without it uses Development.
        let signed = SecTaskCreateFromSelf(nil).flatMap {
            SecTaskCopyValueForEntitlement($0, "com.apple.developer.icloud-container-environment" as CFString, nil)
        } as? String
        return signed == production.rawValue ? .production : .development
        #else
        // An app cannot read its own entitlements here, so the embedded profile stands in for them.
        // App Store and TestFlight builds carry none. A development-signed build that names
        // Production in its entitlements still reads as Development: never run one on a device with
        // real data.
        let profile = Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard FileManager.default.fileExists(atPath: profile.path) else { return .production }
        let environment = (try? Data(contentsOf: profile)).map(environment(profile:)) ?? .unknown
        if environment == .unknown {
            EnsembleCloudLogger.error("iCloud environment: the provisioning profile could not be read; using separate sync files")
        }
        return environment
        #endif
    }()

    /// A provisioning profile is a signed property list. Only a development profile lets a debugger
    /// attach (`get-task-allow`), which is what marks a development-signed build.
    static func environment(profile: Data) -> CloudEnvironment {
        guard let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.upperBound..<profile.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: profile[start.lowerBound..<end.upperBound], format: nil
              ) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return .unknown }
        return entitlements["get-task-allow"] as? Bool == true ? .development : .production
    }
}
