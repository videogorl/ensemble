import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

enum NowPlayingPanelPage: Int, CaseIterable {
    case queue = 0
    case controls = 1
    case lyrics = 2
    case info = 3

    init(_ card: NowPlayingDetailCard) {
        switch card {
        case .queue: self = .queue
        case .lyrics: self = .lyrics
        case .info: self = .info
        }
    }

    var card: NowPlayingDetailCard? {
        switch self {
        case .queue: return .queue
        case .controls: return nil
        case .lyrics: return .lyrics
        case .info: return .info
        }
    }

    func presence(currentPage: Int) -> NowPlayingCardPresence {
        switch abs(currentPage - rawValue) {
        case 0: return .active
        case 1: return .adjacent
        default: return .distant
        }
    }
}

extension NowPlayingViewModel {
    var compactNavigation: NowPlayingCardNavigation {
        NowPlayingCardNavigation(
            active: NowPlayingPanelPage(rawValue: currentPage)?.card,
            show: { [self] card in show(NowPlayingPanelPage(card)) },
            dismiss: { [self] in show(.controls) }
        )
    }

    private func show(_ page: NowPlayingPanelPage) {
        withAnimation(.easeInOut(duration: EnsembleDesign.Animation.standardDuration)) {
            currentPage = page.rawValue
        }
    }

    var wideNavigation: NowPlayingCardNavigation {
        NowPlayingCardNavigation(
            active: isDetailVisible ? detailCard : nil,
            show: { [self] card in
                detailCard = card
                isDetailVisible = true
            },
            dismiss: { [self] in isDetailVisible = false }
        )
    }
}
