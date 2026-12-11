import EnsembleCore
#if os(iOS)
import MediaPlayer
#endif
import SwiftUI

public struct NowPlayingActionsSettingsView: View {
    @Environment(DependencyContainer.self) private var dependencies
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    #if !os(tvOS)
    @State private var nowPlaying: NowPlayingViewModel?
    @State private var artistWithBackdrop: NowPlayingViewModel.ArtistBackdropReference?
    #endif

    public init() {}

    public var body: some View {
        SettingsScreen(title: "Now Playing") {
            #if !os(tvOS)
            backdropSettings
            #endif

            #if os(iOS)
            lockScreenArtworkSettings
            #endif

            SettingsSection(
                "Secondary Actions",
                footer: "Choose up to three buttons. Empty slots are hidden. All actions are always under More."
            ) {
                ForEach(0..<NowPlayingSecondaryLayout.slotCount, id: \.self) { index in
                    SettingsRow {
                        Picker("Button \(index + 1)", selection: slotBinding(index)) {
                            Text("None").tag(Optional<NowPlayingSecondaryAction>.none)
                            ForEach(NowPlayingSecondaryAction.allCases) { action in
                                Label(action.title, systemImage: action.systemImage).tag(Optional(action))
                            }
                        }
                        .accessibilityIdentifier("settings.nowPlayingActions.slot.\(index)")
                    }
                }
            }

            SettingsSection {
                SettingsButtonRow {
                    settingsManager.resetNowPlayingSecondaryLayoutToDefaults()
                } label: {
                    Text("Reset to Defaults")
                }
            }
        }
        #if !os(tvOS)
        .onReceive(dependencies.$activeNowPlayingViewModel) { nowPlaying = $0 }
        .task(id: nowPlaying?.artistBackdropReference) {
            artistWithBackdrop = nil
            guard let nowPlaying, let reference = nowPlaying.artistBackdropReference,
                await nowPlaying.artistBackdrop(for: reference) != nil,
                !Task.isCancelled
            else { return }
            artistWithBackdrop = reference
        }
        #endif
    }

    #if !os(tvOS)
    private var isArtistBackdropAvailable: Bool {
        artistWithBackdrop != nil && artistWithBackdrop == nowPlaying?.artistBackdropReference
    }

    private var backdropSettings: some View {
        @Bindable var settings = settingsManager
        return SettingsSection("Appearance", footer: backdropDescription) {
            SettingsRow {
                Picker("Backdrop", selection: $settings.nowPlayingBackdropMode) {
                    Text("Artwork").tag(NowPlayingBackdropMode.artwork)
                    Text("Color").tag(NowPlayingBackdropMode.color)
                    if isArtistBackdropAvailable {
                        Text("Artist").tag(NowPlayingBackdropMode.artist)
                    } else if settings.nowPlayingBackdropMode == .artist {
                        Text("Artist (Unavailable)").tag(NowPlayingBackdropMode.artist).disabled(true)
                    }
                }
                .accessibilityIdentifier("settings.nowPlaying.backdrop")
            }
        }
    }

    private var backdropDescription: String {
        switch settingsManager.nowPlayingBackdropMode {
        case .artwork:
            return "Blurs the current cover art."
        case .color:
            if #available(iOS 18, macOS 15, *) {
                return "Gently moves colors sampled from the current cover art."
            }
            return "Uses Artwork on this device."
        case .artist:
            return isArtistBackdropAvailable
                ? "Gently pans across the artist’s background image."
                : "Uses Artwork until the playing artist has a background image."
        }
    }
    #endif

    #if os(iOS)
    @ViewBuilder
    private var lockScreenArtworkSettings: some View {
        if #available(iOS 26.0, *), !MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.isEmpty {
            @Bindable var settings = settingsManager
            SettingsSection(
                "Lock Screen",
                footer:
                    "Generates a looping animated tile wall on demand for supported libraries and caches it locally. Pauses automatically in Low Power Mode."
            ) {
                SettingsRow {
                    Toggle("Animated Lock Screen Artwork", isOn: $settings.lockScreenAnimatedArtworkEnabled)
                        .accessibilityIdentifier("settings.nowPlaying.lockScreenAnimatedArtwork")
                }
            }
        }
    }
    #endif

    private func slotBinding(_ index: Int) -> Binding<NowPlayingSecondaryAction?> {
        Binding(
            get: { settingsManager.nowPlayingSecondaryLayout.visibleSlots[index] },
            set: { settingsManager.setNowPlayingSecondaryAction($0, index: index) }
        )
    }
}
