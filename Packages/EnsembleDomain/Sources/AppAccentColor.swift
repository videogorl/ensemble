#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public enum AppAccentColor: String, CaseIterable, Identifiable, Sendable {
    case purple
    case blue
    case pink
    case red
    case orange
    case yellow
    case green

    public var id: String { rawValue }

    public var rgb: (red: Double, green: Double, blue: Double) {
        let hex: UInt32 =
            switch self {
            case .purple: 0xAA43B8
            case .blue: 0x0478E2
            case .pink: 0xEE2F5D
            case .red: 0xDC3E3D
            case .orange: 0xEC6922
            case .yellow: 0xEABB02
            case .green: 0x20B54B
            }
        return (
            Double((hex >> 16) & 0xFF) / 255,
            Double((hex >> 8) & 0xFF) / 255,
            Double(hex & 0xFF) / 255
        )
    }
}
