import EnsembleCore

struct NowPlayingCardNavigation {
    let active: NowPlayingDetailCard?
    let show: (NowPlayingDetailCard) -> Void
    let dismiss: () -> Void

    func toggle(_ card: NowPlayingDetailCard) {
        if active == card { dismiss() } else { show(card) }
    }
}
