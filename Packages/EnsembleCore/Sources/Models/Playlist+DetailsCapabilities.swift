extension Playlist {
    public var detailsCapabilities: PlaylistDetailsCapabilities {
        cloudPlaylistID != nil ? .all : sourceType?.capabilities.playlistDetails ?? .nameOnly
    }
}
