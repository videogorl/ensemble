import Foundation

public struct PlaylistDetailsCapabilities: Equatable, Sendable {
    public let canEditSummary: Bool
    public let canEditCover: Bool

    public static let nameOnly = PlaylistDetailsCapabilities(canEditSummary: false, canEditCover: false)
    public static let all = PlaylistDetailsCapabilities(canEditSummary: true, canEditCover: true)

    public init(canEditSummary: Bool, canEditCover: Bool) {
        self.canEditSummary = canEditSummary
        self.canEditCover = canEditCover
    }
}

extension Playlist {
    public var detailsCapabilities: PlaylistDetailsCapabilities {
        cloudPlaylistID != nil ? .all : sourceType?.capabilities.playlistDetails ?? .nameOnly
    }
}
