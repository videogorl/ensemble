import EnsembleCore

enum NowPlayingSecondaryMenuSection: CaseIterable, Identifiable {
    case customize, folded, playlistsAndQueue, share, primary, navigation, visualizer

    var id: Self { self }

    func actions(folded: [NowPlayingSecondaryAction])
        -> [NowPlayingSecondaryAction]
    {
        let actions: [NowPlayingSecondaryAction]
        switch self {
        case .customize: actions = [.customize]
        case .folded:
            return folded.filter {
                ![.customize, .addToPlaylist, .addToRecentPlaylist, .shareEnsembleLink, .shareLink, .shareAudioFile]
                    .contains($0)
            }
        case .playlistsAndQueue: actions = [.addToPlaylist, .addToRecentPlaylist]
        case .primary: actions = [.airPlay, .favorite, .addToLibrary]
        case .navigation: actions = [.goToAlbum, .goToArtist, .info]
        case .share: actions = [.shareEnsembleLink, .shareLink, .shareAudioFile]
        case .visualizer: actions = [.visualizer]
        }
        if self == .customize || self == .share || self == .playlistsAndQueue { return actions }
        return actions.filter { !folded.contains($0) }
    }
}
