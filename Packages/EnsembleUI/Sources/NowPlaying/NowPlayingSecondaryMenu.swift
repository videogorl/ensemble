import EnsembleCore

enum NowPlayingSecondaryMenuSection: CaseIterable, Identifiable {
    case customize, folded, playlistsAndQueue, primary, navigation, share, recentPlaylist, visualizer

    var id: Self { self }

    func actions(folded: [NowPlayingSecondaryAction], pinned: [NowPlayingSecondaryAction])
        -> [NowPlayingSecondaryAction]
    {
        let actions: [NowPlayingSecondaryAction]
        switch self {
        case .customize: actions = [.customize]
        case .folded:
            return folded.filter {
                ![.customize, .addToPlaylist, .shareEnsembleLink, .shareLink, .shareAudioFile].contains($0)
            }
        case .playlistsAndQueue: actions = [.addToPlaylist]
        case .primary: actions = [.airPlay, .favorite, .addToLibrary]
        case .navigation: actions = [.goToAlbum, .goToArtist, .info]
        case .share: actions = [.shareEnsembleLink, .shareLink, .shareAudioFile]
        case .recentPlaylist: actions = [.addToRecentPlaylist]
        case .visualizer: actions = [.visualizer]
        }
        return actions.filter { action in
            !pinned.contains(action)
                && (self == .customize || self == .share || self == .playlistsAndQueue || !folded.contains(action))
        }
    }
}
