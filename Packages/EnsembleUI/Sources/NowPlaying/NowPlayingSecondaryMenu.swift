import EnsembleCore

enum NowPlayingSecondaryMenu {
    enum SectionKind: Equatable {
        case primary
        case playlistsAndQueue
        case navigation
        case share
        case recentPlaylist
        case visualizer
        case customize
    }

    struct MenuSection: Equatable {
        let kind: SectionKind
        let actions: [NowPlayingSecondaryAction]
    }

    static let menuSections: [MenuSection] = [
        MenuSection(kind: .primary, actions: [.airPlay, .favorite, .addToLibrary]),
        MenuSection(kind: .playlistsAndQueue, actions: [.addToPlaylist]),
        MenuSection(kind: .navigation, actions: [.goToAlbum, .goToArtist, .info]),
        MenuSection(kind: .share, actions: [.shareEnsembleLink, .shareLink, .shareAudioFile]),
        MenuSection(kind: .recentPlaylist, actions: [.addToRecentPlaylist]),
        MenuSection(kind: .visualizer, actions: [.visualizer]),
        MenuSection(kind: .customize, actions: [.customize])
    ]

    static var sections: [[NowPlayingSecondaryAction]] {
        menuSections.map(\.actions)
    }
}
