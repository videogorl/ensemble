import EnsembleCore
import EnsembleDesignTokens
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public extension EnsembleDesign {
    enum Performance {
        /// Legacy and 2 GB-class devices need simpler compositing during dense
        /// scroll/navigation/Now Playing transitions.
        public static var prefersReducedVisualEffects: Bool {
            let os = ProcessInfo.processInfo.operatingSystemVersion
            return os.majorVersion <= 15 || ProcessInfo.processInfo.physicalMemory <= 2_500_000_000
        }
    }

    enum Typography {
        public static let screenTitle: Font = .largeTitle.weight(.bold)
        public static let sectionTitle: Font = .title2.weight(.bold)
        public static let detailSubtitle: Font = .title3
        public static let detailDescription: Font = .subheadline
        public static let cardTitle: Font = .subheadline.weight(.medium)
        public static let cardSubtitle: Font = .caption
        public static let cardMetadata: Font = .caption2
        public static let chipLabel: Font = .subheadline
        public static let rowPrimary: Font = .body
        public static let rowSecondary: Font = .caption
        public static let toastTitle: Font = .subheadline.weight(.semibold)
        public static let toastMessage: Font = .caption
        public static let toastAction: Font = .caption.weight(.semibold)
        public static let profileName: Font = .title2.bold()
        public static let profilePlaceholderName: Font = .title2
        public static let stateTitle: Font = .title2.weight(.semibold)
        public static let stateMessage: Font = .subheadline
        public static let actionLabel: Font = .headline
        public static let actionIcon: Font = .headline
        public static let toolbarTitle: Font = .headline
        public static let browseSectionHeader: Font = .headline
        public static let popoverAction: Font = .body
        public static let overflowIcon: Font = .system(size: 11, weight: .semibold)
        public static let emptyStateIcon: Font = .system(size: 60)
        public static let mediaPlaceholderIcon: Font = .system(size: 40)
        public static let miniPlayerTitle: Font = .subheadline.weight(.bold)
        public static let miniPlayerSubtitle: Font = .caption
        public static let utilityIcon: Font = .title2
        public static let statusBadgeIcon: Font = .caption2
    }

    enum Breakpoint {
        public static let compactControlMinimumWidth: CGFloat = 430
        public static let detailWideHeader: CGFloat = 620
        public static let browseSplitMinimumWidth: CGFloat = 760
        public static let auxiliaryWindowMaxWidth: CGFloat = 420
    }

    enum Elevation: Equatable, Sendable {
        case resting
        case raised
        case lifted(tint: SwiftUI.Color)

        var ambientColor: SwiftUI.Color {
            switch self {
            case .resting:
                return SwiftUI.Color.black.opacity(0.10)
            case .raised:
                return SwiftUI.Color.black.opacity(0.18)
            case .lifted(let tint):
                return tint.opacity(0.35)
            }
        }

        var ambientRadius: CGFloat {
            switch self {
            case .resting: return 12
            case .raised: return 24
            case .lifted: return 40
            }
        }

        var ambientY: CGFloat {
            switch self {
            case .resting: return 4
            case .raised: return 10
            case .lifted: return 18
            }
        }

        var keyColor: SwiftUI.Color {
            switch self {
            case .resting: return SwiftUI.Color.black.opacity(0.12)
            case .raised: return SwiftUI.Color.black.opacity(0.14)
            case .lifted: return SwiftUI.Color.black.opacity(0.20)
            }
        }

        var keyRadius: CGFloat {
            switch self {
            case .resting: return 2
            case .raised: return 4
            case .lifted: return 6
            }
        }

        var keyY: CGFloat {
            switch self {
            case .resting: return 1
            case .raised: return 2
            case .lifted: return 3
            }
        }
    }

    enum Animation {
        public static let quickDuration = 0.25
        public static let standardDuration = 0.3
    }

    enum Material {
        public enum FloatingGlass {
            public static let fallbackMaterial = SwiftUI.Material.ultraThinMaterial
            public static let tintOpacity: Double = 0
            public static let strokeOpacity: Double = 0.10

            #if canImport(UIKit) && !os(tvOS)
            public static let chromeBlurStyle = UIBlurEffect.Style.systemUltraThinMaterial
            public static let chromeBackgroundAlpha: CGFloat = 0.85
            #endif
        }

        public enum Role {
            case miniPlayer
            case toolbarPill
            case floatingControl
            case sheet
            case detailSurface
            case sidebar
            case popover
            case selection

            var fallbackMaterial: SwiftUI.Material {
                switch self {
                case .miniPlayer, .toolbarPill, .floatingControl, .popover:
                    return EnsembleDesign.Material.FloatingGlass.fallbackMaterial
                case .sheet:
                    return .regularMaterial
                case .detailSurface, .sidebar, .selection:
                    return .thinMaterial
                }
            }

            var tintOpacity: Double {
                switch self {
                case .miniPlayer, .toolbarPill, .floatingControl, .popover:
                    return EnsembleDesign.Material.FloatingGlass.tintOpacity
                case .sheet, .detailSurface, .sidebar:
                    return 0.02
                case .selection:
                    return 0.12
                }
            }

            var strokeOpacity: Double {
                switch self {
                case .miniPlayer, .toolbarPill, .floatingControl, .popover:
                    return EnsembleDesign.Material.FloatingGlass.strokeOpacity
                case .sheet, .detailSurface, .sidebar:
                    return 0.06
                case .selection:
                    return 0
                }
            }

            var elevation: EnsembleDesign.Elevation? {
                switch self {
                case .miniPlayer, .toolbarPill, .floatingControl, .popover:
                    return .raised
                case .sheet, .detailSurface, .sidebar, .selection:
                    return nil
                }
            }

            var fallbackBackgroundColor: SwiftUI.Color {
                switch self {
                case .sheet:
                    return EnsembleDesign.Color.windowSurface
                case .detailSurface, .sidebar:
                    return EnsembleDesign.Color.groupedSurface
                case .selection:
                    return EnsembleDesign.Color.accentSelection
                case .miniPlayer, .toolbarPill, .floatingControl, .popover:
                    return SwiftUI.Color.clear
                }
            }

            #if canImport(UIKit) && !os(tvOS)
            var chromeBlurStyle: UIBlurEffect.Style {
                switch self {
                case .miniPlayer, .toolbarPill, .floatingControl, .popover:
                    return EnsembleDesign.Material.FloatingGlass.chromeBlurStyle
                case .sheet, .detailSurface, .sidebar, .selection:
                    return .systemChromeMaterial
                }
            }

            func chromeBackgroundAlpha(auroraEnabled: Bool) -> CGFloat {
                switch self {
                case .sidebar:
                    return auroraEnabled ? 0.3 : 0.85
                case .miniPlayer, .toolbarPill, .floatingControl, .sheet, .detailSurface, .popover, .selection:
                    return EnsembleDesign.Material.FloatingGlass.chromeBackgroundAlpha
                }
            }
            #endif

            var prefersLiquidGlass: Bool {
                switch self {
                case .miniPlayer, .toolbarPill, .floatingControl, .popover:
                    return true
                case .sheet, .detailSurface, .sidebar, .selection:
                    return false
                }
            }
        }
    }
}

public extension EnsembleDesign.Color {
    static var groupedSurface: SwiftUI.Color {
        #if os(tvOS)
        // tvOS has no system background colors and is dark only.
        SwiftUI.Color(white: 0.11)
        #elseif os(iOS)
        SwiftUI.Color(UIColor.secondarySystemGroupedBackground)
        #else
        SwiftUI.Color(NSColor.controlBackgroundColor)
        #endif
    }

    static var windowSurface: SwiftUI.Color {
        #if os(tvOS)
        SwiftUI.Color.black
        #elseif os(iOS)
        SwiftUI.Color(uiColor: .systemBackground)
        #else
        SwiftUI.Color(nsColor: .windowBackgroundColor)
        #endif
    }
}

public extension EnsembleDesign.Icon {
    static var smartMix: String {
        smartMixIconName(modernSymbolSetAvailable: isModernSmartMixSymbolAvailable)
    }

    static var chords: String {
        "apple.classical.pages"
    }
}

extension EnsembleDesign.Icon {
    static func smartMixIconName(modernSymbolSetAvailable: Bool) -> String {
        modernSymbolSetAvailable ? "circle.dotted.and.circle" : "sparkles"
    }

    private static var isModernSmartMixSymbolAvailable: Bool {
        #if canImport(UIKit)
        return UIImage(systemName: "circle.dotted.and.circle") != nil
        #elseif canImport(AppKit)
        return NSImage(systemSymbolName: "circle.dotted.and.circle", accessibilityDescription: nil) != nil
        #else
        return false
        #endif
    }
}

public extension TabItem {
    var designSystemImage: String {
        switch self {
        case .home:
            return EnsembleDesign.Icon.home
        case .songs:
            return EnsembleDesign.Icon.musicNote
        case .artists:
            return EnsembleDesign.Icon.artist
        case .albums:
            return EnsembleDesign.Icon.album
        case .genres:
            return EnsembleDesign.Icon.genreEmpty
        case .playlists:
            return EnsembleDesign.Icon.playlist
        case .favorites:
            return EnsembleDesign.Icon.favorite
        case .search:
            return EnsembleDesign.Icon.search
        case .downloads:
            return EnsembleDesign.Icon.download
        case .stats:
            return EnsembleDesign.Icon.stats
        case .settings:
            return EnsembleDesign.Icon.settings
        }
    }
}

/// Primary filled button style for scaffold-level actions such as empty states.
public struct EnsemblePrimaryActionButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(EnsembleDesign.Typography.actionLabel)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, EnsembleDesign.Spacing.xl)
            .padding(.vertical, EnsembleDesign.Spacing.md)
            .background(EnsembleDesign.Color.accent)
            .foregroundColor(EnsembleDesign.Color.onAccent)
            .clipShape(RoundedRectangle(cornerRadius: EnsembleDesign.Radius.card, style: .continuous))
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}

public extension View {
    func ensembleMaterial(
        _ role: EnsembleDesign.Material.Role,
        cornerRadius: CGFloat,
        strokeColor: Color = .primary
    ) -> some View {
        modifier(EnsembleMaterialModifier(role: role, cornerRadius: cornerRadius, strokeColor: strokeColor))
    }

    func ensembleCapsuleMaterial(
        _ role: EnsembleDesign.Material.Role,
        strokeColor: Color = .primary
    ) -> some View {
        modifier(EnsembleCapsuleMaterialModifier(role: role, strokeColor: strokeColor))
    }
}

private struct EnsembleMaterialModifier: ViewModifier {
    let role: EnsembleDesign.Material.Role
    let cornerRadius: CGFloat
    let strokeColor: Color

    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *), role.prefersLiquidGlass {
            content
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .glassEffect(in: .rect(cornerRadius: cornerRadius))
        } else {
            let surface =
                content
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(role.fallbackMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(EnsembleDesign.Color.accent.opacity(role.tintOpacity))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .stroke(strokeColor.opacity(role.strokeOpacity), lineWidth: 1)
                        )
                )
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            if let elevation = role.elevation {
                surface.elevation(elevation)
            } else {
                surface
            }
        }
    }
}

private struct EnsembleCapsuleMaterialModifier: ViewModifier {
    let role: EnsembleDesign.Material.Role
    let strokeColor: Color

    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *), role.prefersLiquidGlass {
            content
                .clipShape(Capsule())
                .glassEffect(in: .capsule)
        } else {
            let surface =
                content
                .background(
                    Capsule()
                        .fill(role.fallbackMaterial)
                        .overlay(
                            Capsule()
                                .fill(EnsembleDesign.Color.accent.opacity(role.tintOpacity))
                        )
                        .overlay(
                            Capsule()
                                .stroke(strokeColor.opacity(role.strokeOpacity), lineWidth: 1)
                        )
                )
                .clipShape(Capsule())
            if let elevation = role.elevation {
                surface.elevation(elevation)
            } else {
                surface
            }
        }
    }
}
