import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public enum EnsemblePlatformFamily: Equatable {
    case iPhone
    case iPad
    case macOS
    case other
}

public enum EnsembleRootNavigationShell: Equatable {
    case tabs
    case nativeBrowse
}

public struct EnsembleCommandFeaturePolicy: Equatable {
    public let providesSettingsShortcut: Bool
    public let providesRefreshCommand: Bool
    public let providesPlaybackCommandMenu: Bool
}

/// Centralized platform feature policy for places where behavior should stay identical
/// while rendering remains native to each platform family.
public struct EnsemblePlatformFeaturePolicy: Equatable {
    public let rootNavigationShell: EnsembleRootNavigationShell
    public let commandPolicy: EnsembleCommandFeaturePolicy

    public var usesNativeBrowse: Bool {
        rootNavigationShell == .nativeBrowse
    }

    public static func resolve(family: EnsemblePlatformFamily) -> EnsemblePlatformFeaturePolicy {
        let rootNavigationShell: EnsembleRootNavigationShell
        let commandPolicy: EnsembleCommandFeaturePolicy

        switch family {
        case .iPhone:
            rootNavigationShell = .tabs
            commandPolicy = EnsembleCommandFeaturePolicy(
                providesSettingsShortcut: true,
                providesRefreshCommand: true,
                providesPlaybackCommandMenu: false
            )
        case .iPad:
            rootNavigationShell = .nativeBrowse
            commandPolicy = EnsembleCommandFeaturePolicy(
                providesSettingsShortcut: true,
                providesRefreshCommand: true,
                providesPlaybackCommandMenu: false
            )
        case .macOS:
            rootNavigationShell = .nativeBrowse
            commandPolicy = EnsembleCommandFeaturePolicy(
                providesSettingsShortcut: true,
                providesRefreshCommand: true,
                providesPlaybackCommandMenu: true
            )
        case .other:
            rootNavigationShell = .tabs
            commandPolicy = EnsembleCommandFeaturePolicy(
                providesSettingsShortcut: false,
                providesRefreshCommand: false,
                providesPlaybackCommandMenu: false
            )
        }

        return EnsemblePlatformFeaturePolicy(
            rootNavigationShell: rootNavigationShell,
            commandPolicy: commandPolicy
        )
    }

    public static var current: EnsemblePlatformFeaturePolicy {
        #if os(iOS)
        let family: EnsemblePlatformFamily = UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        return resolve(family: family)
        #elseif os(macOS)
        return resolve(family: .macOS)
        #else
        return resolve(family: .other)
        #endif
    }

    public static var currentCommandPolicy: EnsembleCommandFeaturePolicy {
        current.commandPolicy
    }
}
