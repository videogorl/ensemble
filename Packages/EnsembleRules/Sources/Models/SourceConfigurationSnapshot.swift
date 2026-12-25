#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public struct SourceConfigurationSnapshot: Equatable, Sendable {
    public let configuredSources: [MusicSourceIdentifier]
    public let enabledSources: [MusicSourceIdentifier]
    public let enabledSourceKeys: Set<String>
    public let authoritativeSourceTypes: [MusicSourceType]
    public let hasAnySources: Bool
    public let isAuthoritative: Bool

    public init(
        configuredSources: [MusicSourceIdentifier],
        enabledSources: [MusicSourceIdentifier],
        authoritativeSourceTypes: [MusicSourceType],
        hasAnySources: Bool,
        isAuthoritative: Bool
    ) {
        self.configuredSources = configuredSources
        self.enabledSources = enabledSources
        self.enabledSourceKeys = Set(enabledSources.map(\.compositeKey))
        self.authoritativeSourceTypes = authoritativeSourceTypes.sorted { $0.rawValue < $1.rawValue }
        self.hasAnySources = hasAnySources
        self.isAuthoritative = isAuthoritative
    }

    public func isAuthoritative(for sourceKey: String?) -> Bool {
        guard let sourceType = MediaSourceIdentity.sourceType(from: sourceKey) else {
            return isAuthoritative
        }
        return authoritativeSourceTypes.contains(sourceType)
    }

    public func shouldPreserveSourceKey(_ sourceKey: String?) -> Bool {
        guard MediaSourceIdentity.parse(sourceKey) != nil else { return false }
        guard isAuthoritative(for: sourceKey) else { return true }
        return MediaSourceIdentity.isEnabledSourceKey(sourceKey, within: enabledSourceKeys)
    }
}
