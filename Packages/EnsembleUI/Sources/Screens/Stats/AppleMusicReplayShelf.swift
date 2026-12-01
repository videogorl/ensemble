import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Apple's own top songs of the latest year, from Apple Music. It loads apart from the Stats snapshot
/// and is absent unless Apple Music is connected, selected (or All Sources) and Apple answered with songs.
struct AppleMusicReplayShelf: View {
    let viewModel: StatsViewModel
    let nowPlayingVM: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var deps
    /// What Apple returned, and the part of it left after hidden media is removed.
    @State private var loaded: AppleMusicReplay?
    @State private var replay: AppleMusicReplay?

    private static let previewCount = 4

    private var appleKey: String? {
        deps.accountManager.enabledSources().first { $0.type == .appleMusic }?.compositeKey
    }

    private var isShown: Bool {
        guard let appleKey else { return false }
        return viewModel.sourceCompositeKey == nil || viewModel.sourceCompositeKey == appleKey
    }

    var body: some View {
        Group {
            if isShown, let replay, !replay.tracks.isEmpty {
                shelf(replay)
            }
        }
        .task(id: appleKey) {
            guard appleKey != nil else { return }
            loaded = await deps.appleMusicReplay.replay()
        }
        .task(id: ReplayKey(loaded: loaded?.tracks.map(\.id), hidden: viewModel.hiddenSnapshot)) {
            guard let loaded else { replay = nil; return }
            let visible = await loaded.visible(hidden: viewModel.hiddenSnapshot, library: deps.libraryRepository)
            if !Task.isCancelled { replay = visible }
        }
    }

    private struct ReplayKey: Equatable {
        let loaded: [String]?
        let hidden: HiddenMediaSnapshot
    }

    private func shelf(_ replay: AppleMusicReplay) -> some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    EnsembleContentSectionHeader("Apple Music Replay")
                    if let year = replay.year {
                        Text(String(year))
                            .font(EnsembleDesign.Typography.rowSecondary)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                }
                Spacer()
                NavigationLink {
                    AppleMusicReplayPage(replay: replay, nowPlayingVM: nowPlayingVM)
                } label: {
                    Text("See All")
                        .font(EnsembleDesign.Typography.chipLabel)
                }
                .accessibilityIdentifier(StatsIdentifiers.replaySeeAll)
            }
            .padding(.horizontal)

            VStack(spacing: EnsembleDesign.Spacing.md) {
                ForEach(Array(replay.tracks.prefix(Self.previewCount).enumerated()), id: \.element.id) { index, track in
                    Button {
                        nowPlayingVM.play(tracks: replay.tracks, startingAt: index)
                    } label: {
                        HStack(spacing: EnsembleDesign.Spacing.md) {
                            Text("\(index + 1)")
                                .font(.title3.weight(.bold).monospacedDigit())
                                .foregroundColor(EnsembleDesign.Color.accent)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(EnsembleDesign.Typography.rowPrimary)
                                    .foregroundColor(EnsembleDesign.Color.primaryText)
                                    .lineLimit(1)
                                Text(track.artistName ?? StatsService.unknownArtistName)
                                    .font(EnsembleDesign.Typography.rowSecondary)
                                    .foregroundColor(EnsembleDesign.Color.secondaryText)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(StatsIdentifiers.replayRow(rank: index + 1))
                }
            }
            .padding(.horizontal)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(StatsIdentifiers.replayShelf)
    }
}

/// Apple's ranking as a track list: rank, title and artist, with Play and Shuffle. Apple gives no
/// minutes or play counts, so none are shown.
private struct AppleMusicReplayPage: View {
    let replay: AppleMusicReplay
    let nowPlayingVM: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(MediaSourceActionPresenter.self) private var sourceActionPresenter
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var libraryItemInfoRequest: LibraryItemInfoRequest?
    @State private var currentTrackId: String?
    @State private var nvmRecentPlaylistTitle: String?
    @State private var trackListSupplementalMetadataWidth: CGFloat = 0

    private var rowAnnotations: [String: TrackRowAnnotation] {
        Dictionary(
            replay.tracks.enumerated().map { ($1.playbackIdentity, TrackRowAnnotation(rank: $0 + 1, measure: nil)) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    var body: some View {
        TrackListHost(
            tracks: replay.tracks,
            configuration: NativeTrackListConfiguration(
                showTrackNumbers: true,
                bottomContentInset: TrackListLayoutMetrics.miniPlayerBottomSpacing,
                supplementalMetadataWidth: trackListSupplementalMetadataWidth,
                rowAnnotations: rowAnnotations,
                currentTrackId: currentTrackId,
                availabilityGeneration: deps.trackAvailabilityResolver.availabilityGeneration,
                activeDownloadTrackIdentities: deps.offlineDownloadService.activeDownloadTrackIdentities,
                interactionModel: .nowPlayingActions(
                    nowPlayingVM: nowPlayingVM,
                    deps: deps,
                    navigationCoordinator: navigationCoordinator,
                    recentPlaylistTitle: nvmRecentPlaylistTitle,
                    sourceActionPresenter: sourceActionPresenter
                ) { tracks in
                    playlistActionRequest = PlaylistActionPresentationHost.request(for: tracks)
                } onGetInfo: { track in
                    libraryItemInfoRequest = .track(track)
                }
            ),
            tableHeaderContent: AnyView(header),
            tableHeaderRevision: "\(replay.year ?? 0)|\(replay.tracks.count)"
        ) { _, index in
            nowPlayingVM.play(tracks: replay.tracks, startingAt: index)
        }
        .measuredWidth(onChange: { width in
            if abs(trackListSupplementalMetadataWidth - width) > 1 { trackListSupplementalMetadataWidth = width }
        })
        .navigationTitle("Apple Music Replay")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .nowPlayingTrackListObservation(
            nowPlayingVM: nowPlayingVM,
            currentTrackId: $currentTrackId,
            recentPlaylistTitle: $nvmRecentPlaylistTitle
        )
        .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: nowPlayingVM)
        .libraryItemInfoPresentation(request: $libraryItemInfoRequest)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(StatsIdentifiers.replayPage)
    }

    private var header: some View {
        MediaDetailSurface<EmptyView>.VirtualCollectionHeader(
            title: "Apple Music Replay",
            subtitle: replay.year.map(String.init) ?? "Latest year",
            tertiary: "\(replay.tracks.count) songs",
            isDisabled: replay.tracks.isEmpty,
            artwork: {
                MediaDetailSurface<EmptyView>.SymbolArtwork(
                    systemImage: EnsembleDesign.Icon.stats,
                    foregroundColor: EnsembleDesign.Color.accent,
                    backgroundColor: EnsembleDesign.Color.accent.opacity(0.16)
                )
            },
            play: { nowPlayingVM.play(tracks: replay.tracks) },
            shuffle: { nowPlayingVM.shufflePlay(tracks: replay.tracks) },
            radio: { nowPlayingVM.enableRadio(tracks: replay.tracks) }
        )
    }
}
