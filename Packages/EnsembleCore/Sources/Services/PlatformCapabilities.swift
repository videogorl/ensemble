/// Features a platform cannot run. Shared services consult these instead of scattering
/// `#if os(tvOS)`; every value is true on iOS, macOS and watchOS.
enum PlatformCapabilities {
    /// tvOS may purge anything outside the bundle, so downloads would vanish unpredictably.
    static let supportsOfflineDownloads: Bool = {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }()

    /// iCloud Keychain and the iCloud key-value store do not sync to tvOS.
    static let syncsViaICloudKeychainAndKVS: Bool = supportsOfflineDownloads
}
