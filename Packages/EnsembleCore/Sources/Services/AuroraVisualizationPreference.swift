import Foundation

public enum AuroraVisualizationPreference {
    public static let enabledKey = "auroraVisualizationEnabled"
    public static let defaultEnabled = true

    public static func storedEnabled(in defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: enabledKey) != nil else {
            return defaultEnabled
        }
        return defaults.bool(forKey: enabledKey)
    }
}

/// How Aurora draws. Only Debug builds can choose; Release always draws `standard`.
public enum AuroraStyle: String, CaseIterable, Sendable {
    /// The shaped curtain (Metal, with a Canvas fallback).
    case standard
    /// The stereo spectrum glow, after the Zune desktop software.
    case stereoGlow = "stereo-glow"

    /// The Debug `UserDefaults` key. A launch argument `-debugAuroraStyle stereo-glow` overrides it for one run.
    public static let storageKey = "debugAuroraStyle"
}
