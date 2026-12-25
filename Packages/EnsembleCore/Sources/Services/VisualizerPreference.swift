import Foundation

/// Classic full-screen Now Playing visualizer styles.
public enum VisualizerStyle: String, CaseIterable, Identifiable, Sendable {
    case battery
    case bars
    case waves

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .battery: return "Battery"
        case .bars: return "Bars"
        case .waves: return "Waves"
        }
    }

}

public enum VisualizerPreference {
    public static let enabledKey = "nowPlayingVisualizerEnabled"
    public static let styleKey = "nowPlayingVisualizerStyle"
    public static let defaultStyle = VisualizerStyle.battery
}
