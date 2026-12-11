import EnsembleCore

enum NowPlayingSecondaryMenuSection: CaseIterable, Identifiable {
    case customize, folded, playlistsAndQueue, share, primary, navigation, favorite

    var id: Self { self }

    func actions(folded: [NowPlayingSecondaryAction])
        -> [NowPlayingSecondaryAction]
    {
        let actions: [NowPlayingSecondaryAction]
        switch self {
        case .customize: actions = [.customize]
        case .folded:
            return folded.filter {
                ![
                    .customize, .addToLibrary, .addToPlaylist, .addToRecentPlaylist,
                    .shareEnsembleLink, .shareLink, .shareAudioFile, .favorite, .visualizer,
                ]
                .contains($0)
            }
        case .playlistsAndQueue: actions = [.addToLibrary, .addToPlaylist, .addToRecentPlaylist]
        case .primary: actions = [.airPlay]
        case .navigation: actions = [.goToAlbum, .goToArtist, .info]
        case .share: actions = [.shareEnsembleLink, .shareLink, .shareAudioFile]
        case .favorite: actions = [.favorite]
        }
        if self == .customize || self == .share || self == .playlistsAndQueue || self == .favorite { return actions }
        return actions.filter { !folded.contains($0) }
    }
}
