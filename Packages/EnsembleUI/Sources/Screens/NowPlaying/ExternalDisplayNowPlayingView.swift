#if !os(tvOS)
import EnsembleCore
import SwiftUI

public struct ExternalDisplayNowPlayingView: View {
    @Bindable var viewModel: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var dependencies
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    @State private var sourceActionPresenter = MediaSourceActionPresenter()

    private static let reference = CGSize(width: 1024, height: 768)

    public init(viewModel: NowPlayingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        GeometryReader { geometry in
            let scale = max(
                1, min(geometry.size.width / Self.reference.width, geometry.size.height / Self.reference.height))

            ZStack {
                NowPlayingBackdrop(
                    viewModel: viewModel,
                    consumer: .externalDisplay,
                    activeContentMaxWidth: nil,
                    forceDarkPresentation: true
                )

                NowPlayingWideLayout(viewModel: viewModel)
                    .frame(width: geometry.size.width / scale, height: geometry.size.height / scale)
                    .scaleEffect(scale)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .ignoresSafeArea()
        .environment(dependencies.navigationCoordinator)
        .environment(sourceActionPresenter)
        .accentColor(settingsManager.accentColor.color)
        .preferredColorScheme(.dark)
    }
}
#endif
