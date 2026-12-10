import EnsembleCore

enum NowPlayingSecondaryMenuSection: CaseIterable, Identifiable {
    case playlistsAndQueue, folded, primary, navigation, share, recentPlaylist, visualizer, customize

    var id: Self { self }

    func actions(folded: [NowPlayingSecondaryAction]) -> [NowPlayingSecondaryAction] {
        let actions: [NowPlayingSecondaryAction]
        switch self {
        case .folded: return folded.filter { $0 != .addToPlaylist && $0 != .customize }
        case .primary: actions = [.airPlay, .favorite, .addToLibrary]
        case .playlistsAndQueue: return [.addToPlaylist]
        case .navigation: actions = [.goToAlbum, .goToArtist, .info]
        case .share: actions = [.shareEnsembleLink, .shareLink, .shareAudioFile]
        case .recentPlaylist: actions = [.addToRecentPlaylist]
        case .visualizer: actions = [.visualizer]
        case .customize: return [.customize]
        }
        return actions.filter { !folded.contains($0) }
    }
}
