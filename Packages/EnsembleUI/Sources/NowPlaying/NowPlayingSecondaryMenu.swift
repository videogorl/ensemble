import EnsembleCore

/// Overflow order is independent of the configured visible slots.
enum NowPlayingSecondaryMenu {
    static let sections: [[NowPlayingSecondaryAction]] = [
        [.airPlay, .favorite, .addToPlaylist, .addToLibrary],
        [.goToAlbum, .goToArtist, .info],
        [.shareEnsembleLink, .shareLink, .shareAudioFile],
        [.addToRecentPlaylist],
        [.visualizer]
    ]
}
