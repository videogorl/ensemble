import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Loads Apple's own top songs of the latest year into `replay`, apart from the Stats snapshot. The
/// value stays nil unless Apple Music is connected, selected (or All Sources) and Apple answered with
/// songs. It hangs off the screen, not the shelf: an absent shelf is no view, so its tasks never start.
struct AppleMusicReplayLoading: ViewModifier {
    let viewModel: StatsViewModel
    /// What is left of Apple's ranking after hidden media is removed.
    @Binding var replay: AppleMusicReplay?
    @Environment(DependencyContainer.self) private var deps
    @State private var loaded: AppleMusicReplay?

    private var appleKey: String? {
        deps.statsSources().first { $0.type == .appleMusic }?.compositeKey
    }

    private var isShown: Bool {
        guard let appleKey else { return false }
        return viewModel.sourceCompositeKey == nil || viewModel.sourceCompositeKey == appleKey
    }

    func body(content: Content) -> some View {
        content
            .task(id: appleKey) {
                loaded = appleKey == nil ? nil : await deps.appleMusicReplay.replay()
            }
            .task(id: ReplayKey(loaded: loaded?.tracks.map(\.id), hidden: viewModel.hiddenSnapshot, isShown: isShown)) {
                guard isShown, let loaded else { replay = nil; return }
                let visible = await loaded.visible(hidden: viewModel.hiddenSnapshot, library: deps.libraryRepository)
                if !Task.isCancelled { replay = visible.tracks.isEmpty ? nil : visible }
            }
    }

    private struct ReplayKey: Equatable {
        let loaded: [String]?
        let hidden: HiddenMediaSnapshot
        let isShown: Bool
    }
}

extension AppleMusicReplay {
    /// Replay is Apple's ranking of one calendar year, so its shelf shows on that year and on All Time, never under
    /// a week or month it says nothing about.
    func belongs(to snapshot: StatsSnapshot) -> Bool {
        switch snapshot.period.range {
        case .allTime: return true
        case .year: return year != nil && snapshot.interval.map { Calendar.current.component(.year, from: $0.start) } == year
        case .week, .month, .sixMonths: return false
        }
    }
}

/// The Stats shelf for Apple Music Replay: the first few songs of Apple's ranking and a link to all.
struct AppleMusicReplayShelf: View {
    let replay: AppleMusicReplay
    let nowPlayingVM: NowPlayingViewModel
    @Environment(NavigationCoordinator.self) private var navigationCoordinator

    private static let previewCount = 4

    var body: some View {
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
                navigationCoordinator.routeLink(to: .stats(.appleMusicReplay(replay))) {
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
struct AppleMusicReplayPage: View {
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
            replay.tracks.enumerated().map { ($1.playbackIdentity, TrackRowAnnotation(rank: $0 + 1)) },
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
