import EnsembleCore
import SwiftUI

enum NowPlayingCardPresence: Equatable {
    case active, adjacent, distant

    var isActive: Bool { self == .active }
    var rendersContent: Bool { self != .distant }
}

public struct NowPlayingDetailPanel: View {
    private let viewModel: NowPlayingViewModel
    private let card: NowPlayingDetailCard
    private let isLowPowerMode: Bool
    private var presence = NowPlayingCardPresence.active

    public init(viewModel: NowPlayingViewModel, card: NowPlayingDetailCard, isLowPowerMode: Bool) {
        self.viewModel = viewModel
        self.card = card
        self.isLowPowerMode = isLowPowerMode
    }

    func presence(_ presence: NowPlayingCardPresence) -> Self {
        var copy = self
        copy.presence = presence
        return copy
    }

    public var body: some View {
        switch card {
        case .queue: QueueCard(viewModel: viewModel, presence: presence)
        case .lyrics: LyricsCard(viewModel: viewModel, presence: presence, isLowPowerMode: isLowPowerMode)
        case .info: InfoCard(viewModel: viewModel, presence: presence)
        }
    }
}
