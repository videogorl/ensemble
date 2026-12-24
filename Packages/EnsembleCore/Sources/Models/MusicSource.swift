import Foundation

/// Source-routing failures that are independent of any provider API.
public enum MusicSourceRoutingError: LocalizedError, Equatable, Sendable {
    case invalidSourceKey(String?)
    case providerUnavailable(sourceKey: String)
    case capabilityUnavailable(sourceKey: String, capability: String)

    public var errorDescription: String? {
        switch self {
        case .invalidSourceKey:
            return "The music source is invalid."
        case .providerUnavailable:
            return "The music source is unavailable."
        case .capabilityUnavailable(_, let capability):
            return "This music source doesn’t support \(capability)."
        }
    }
}

/// Resolved names and capabilities for one configured source.
public struct MusicSourcePresentation: Sendable, Equatable {
    public let capabilities: MusicSourceCapabilities
    public let serverName: String
    public let libraryName: String
    public let accountName: String

    public init(capabilities: MusicSourceCapabilities, serverName: String, libraryName: String, accountName: String) {
        self.capabilities = capabilities
        self.serverName = serverName
        self.libraryName = libraryName
        self.accountName = accountName
    }
}

// MARK: - Music Source Status

/// Combined sync and connection status for a music source
public struct MusicSourceStatus: Sendable, Equatable {
    public let syncStatus: SyncStatus
    public let connectionState: ServerConnectionState

    public init(syncStatus: SyncStatus = .idle, connectionState: ServerConnectionState = .unknown) {
        self.syncStatus = syncStatus
        self.connectionState = connectionState
    }

    /// Sync operation status (independent of connection state)
    public enum SyncStatus: Equatable, Sendable {
        case idle
        case syncing(progress: Double)
        case error(String)
        case lastSynced(Date)
    }

    /// Overall availability - true if both connected and not in error state
    public var isAvailable: Bool {
        connectionState.isAvailable && !syncStatus.isError
    }
}

extension MusicSourceStatus.SyncStatus {
    public var isError: Bool {
        if case .error = self {
            return true
        }
        return false
    }
}

// MARK: - Music Source

public struct MusicSource: Identifiable, Sendable {
    public let id: MusicSourceIdentifier
    public let displayName: String
    public let accountName: String
    public let sourceType: MusicSourceType
    public var status: MusicSourceStatus

    public init(
        id: MusicSourceIdentifier,
        displayName: String,
        accountName: String,
        sourceType: MusicSourceType,
        status: MusicSourceStatus = MusicSourceStatus()
    ) {
        self.id = id
        self.displayName = displayName
        self.accountName = accountName
        self.sourceType = sourceType
        self.status = status
    }
}

extension Track {
    internal var appleMusicPlaybackIdentifier: AppleMusicPlaybackIdentifier? {
        if let catalogID = appleMusicCatalogID { return .catalog(catalogID) }
        if let libraryID = appleMusicLibraryID { return .library(libraryID) }
        return nil
    }
}

enum AppleMusicPlaybackIdentifier: Equatable {
    case catalog(String)
    case library(String)
}
