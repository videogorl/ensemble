#if !os(tvOS)
import Combine
import EnsembleCore
import SwiftUI

public struct ExternalDisplayNowPlayingView: View {
    @State private var viewModel: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var dependencies
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    @State private var sourceActionPresenter = MediaSourceActionPresenter()

    private static let reference = CGSize(width: 1024, height: 768)

    public init(viewModel: NowPlayingViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    public var body: some View {
        GeometryReader { geometry in
            let scale = min(
                geometry.size.width / Self.reference.width, geometry.size.height / Self.reference.height)

            ZStack {
                NowPlayingBackdrop(
                    viewModel: viewModel,
                    consumer: .externalDisplay,
                    activeContentMaxWidth: nil,
                    forceDarkPresentation: true
                )

                NowPlayingWideLayout(viewModel: viewModel)
                    .frame(width: Self.reference.width, height: Self.reference.height)
                    .scaleEffect(scale)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .ignoresSafeArea()
        .environment(dependencies.navigationCoordinator)
        .environment(sourceActionPresenter)
        .accentColor(settingsManager.accentColor.color)
        .preferredColorScheme(.dark)
        .onReceive(dependencies.$activeNowPlayingViewModel.compactMap { $0 }) { viewModel = $0 }
    }
}
#endif
