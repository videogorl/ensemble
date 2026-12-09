import EnsembleCore
import EnsembleUI
import SwiftUI

/// Artwork, title, scrubber, transport and the secondary row. Every control is a focus target.
struct TVNowPlayingControls: View {
    @Environment(DependencyContainer.self) private var container
    let viewModel: NowPlayingViewModel
    let track: Track
    var focus: FocusState<TVNowPlayingFocus?>.Binding
    let startAmbient: () -> Void
    let onInteraction: () -> Void
    @State private var playlistRequest: PlaylistActionPresentationRequest?

    private var playback: NowPlayingPlaybackProjection { viewModel.playbackProjection }
    private var settings: SettingsManager { container.settingsManager }
    private var accent: Color { settings.accentColor.color }
    private var isFavorite: Bool { viewModel.ratingProjection.currentRating != .unrated }
    private var isLoading: Bool { playback.playbackState == .loading || playback.playbackState == .buffering }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            TVArtwork(image: viewModel.artworkProjection.artworkImage, size: 380)
                .frame(maxWidth: .infinity)
                .id(track.playbackIdentity)
                .transition(.opacity)

            VStack(alignment: .leading, spacing: 4) {
                Text(track.title).font(.title3.weight(.bold)).lineLimit(1)
                Text([track.artistName, track.albumName].compactMap { $0 }.joined(separator: " — "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                if case let .failed(message) = playback.playbackState {
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                }
            }

            TVScrubber(viewModel: viewModel, accent: accent, isFocused: focus.wrappedValue == .scrubber, onInteraction: onInteraction)
                .focusable()
                .focused(focus, equals: .scrubber)
                .accessibilityIdentifier("nowPlaying.scrubber")

            HStack(spacing: 32) {
                transport("shuffle", .shuffle, label: "Shuffle", active: playback.isShuffleEnabled, action: viewModel.toggleShuffle)
                transport("backward.fill", .previous, label: "Previous", action: viewModel.previous)
                playPause
                transport("forward.fill", .next, label: "Next", action: viewModel.next)
                transport(playback.repeatMode.icon, .repeatMode, label: "Repeat", active: playback.repeatMode.isActive, action: viewModel.cycleRepeatMode)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 40) {
                secondary(viewModel.ratingProjection.currentRating.nowPlayingIcon, .favorite, label: isFavorite ? "Unfavorite" : "Favorite", active: isFavorite) {
                    viewModel.toggleRating()
                }
                .disabled(!isFavorite && !track.actionAvailability(for: .favorite, isFavorited: false).isAvailable)
                Menu {
                    Picker(selection: Binding(get: { settings.tvVisualizerMode }, set: { settings.tvVisualizerMode = $0 })) {
                        Text("Aurora").tag(TVVisualizerMode.aurora)
                        Text("Spectrum").tag(TVVisualizerMode.spectrum)
                        Text("Off").tag(TVVisualizerMode.off)
                    } label: {
                        // Apple Music plays through MusicKit, which gives no samples to draw.
                        Label(track.sourceCapabilities.supportsWaveform == false ? "Visualizer Unavailable" : "Visualizer",
                              systemImage: "music.note.tv")
                    }
                    .pickerStyle(.menu)
                    .disabled(track.sourceCapabilities.supportsWaveform == false)
                    Button("Start Ambient Mode", systemImage: "sparkles.tv", action: startAmbient)
                    Section {
                        NowPlayingQueueMenuItems(viewModel: viewModel, playlistRequest: $playlistRequest)
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.title3).frame(width: 64, height: 64)
                }
                .buttonBorderShape(.circle)
                .focused(focus, equals: .more)
                .accessibilityIdentifier("nowPlaying.more")
            }
            .frame(maxWidth: .infinity)
        }
        .playlistActionPresentation(request: $playlistRequest, nowPlayingVM: viewModel)
    }

    private var playPause: some View {
        Button {
            viewModel.togglePlayPause()
            onInteraction()
        } label: {
            Group {
                if isLoading {
                    ProgressView()
                } else {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 52))
                }
            }
            .frame(width: 110, height: 110)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .disabled(!playback.isPlaying && !playback.isCurrentTrackPlayable)
        .focused(focus, equals: .playPause)
        .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
        .accessibilityIdentifier("nowPlaying.playPause")
    }

    private func transport(_ symbol: String, _ id: TVNowPlayingFocus, label: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            action()
            onInteraction()
        } label: {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(active ? accent : .primary)
                .frame(width: 76, height: 76)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .focused(focus, equals: id)
        .accessibilityLabel(label)
        .accessibilityIdentifier("nowPlaying.\(label)")
    }

    private func secondary(_ symbol: String, _ id: TVNowPlayingFocus, label: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            action()
            onInteraction()
        } label: {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(active ? accent : .secondary)
                .frame(width: 64, height: 64)
        }
        .buttonBorderShape(.circle)
        .focused(focus, equals: id)
        .accessibilityLabel(label)
        .accessibilityIdentifier("nowPlaying.\(label)")
    }
}

/// The two existing settings behind one choice: Spectrum is the classic visualizer, Aurora the backdrop one.
enum TVVisualizerMode: CaseIterable, Identifiable {
    case aurora, spectrum, off

    var id: Self { self }
    var title: String {
        switch self {
        case .aurora: "Aurora"
        case .spectrum: "Spectrum"
        case .off: "Off"
        }
    }
}

extension SettingsManager {
    var tvVisualizerMode: TVVisualizerMode {
        get { visualizerEnabled ? .spectrum : (auroraVisualizationEnabled ? .aurora : .off) }
        set {
            visualizerEnabled = newValue == .spectrum
            auroraVisualizationEnabled = newValue == .aurora
        }
    }
}
