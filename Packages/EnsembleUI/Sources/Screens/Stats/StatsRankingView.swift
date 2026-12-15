import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Songs, artists or albums of the range chosen on Stats, ranked and capped at 100.
struct StatsRankingView: View {
    let kind: StatsRankingKind
    let viewModel: StatsViewModel
    let nowPlayingVM: NowPlayingViewModel
    @State private var metric: StatsMetric = .minutes
    @State private var items = StatsLibraryItems()
    /// The lists `items` were resolved for, so a period or source switch keeps the old rows until the new ones land.
    @State private var resolvedLists: [StatsMetric: [StatsEntry]] = [:]

    /// The rows resolved for exactly this snapshot; rows for another are ignored, so a source or range
    /// switch never leaves Play and Shuffle on the old copies. They cover both measures' lists, so
    /// switching Minutes and Plays only reorders what is already on screen.
    private var itemsKey: String { "\(viewModel.revision)" }
    private var resolvedEntries: [StatsEntry] {
        var seen = Set<String>()
        return (viewModel.ranked(kind.entryKind, by: .minutes) + viewModel.ranked(kind.entryKind, by: .plays)).filter { seen.insert($0.id).inserted }
    }
    private var entries: [StatsEntry] { items.visible(resolvedLists[metric] ?? []) }

    var body: some View {
        Group {
            if viewModel.snapshot == nil || resolvedLists.isEmpty {
                // Nothing resolved yet: loading, the failure with Try Again, or no listening at all.
                StatsLoadStateView(phase: viewModel.snapshot == nil ? viewModel.unloadedPhase : .loading) {
                    Task { await viewModel.reload() }
                }
            } else {
                switch kind {
                case .songs:
                    StatsSongsList(entries: entries, items: items, metric: $metric, viewModel: viewModel, nowPlayingVM: nowPlayingVM)
                case .artists, .albums:
                    StatsEntryList(kind: kind, entries: entries, items: items, metric: $metric, viewModel: viewModel)
                }
            }
        }
        .statsPeriodBar(viewModel, indicatesSourceFilter: true)
        .navigationTitle(kind.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await viewModel.reloadIfNeeded() }
        .onChange(of: viewModel.hiddenSnapshot) {
            Task { await viewModel.reload() }
        }
        .task(id: itemsKey) {
            let key = itemsKey
            let lists = Dictionary(uniqueKeysWithValues: StatsMetric.allCases.map { ($0, viewModel.ranked(kind.entryKind, by: $0)) })
            let resolved = await viewModel.libraryItems(for: resolvedEntries, key: key)
            if !Task.isCancelled {
                items = resolved
                resolvedLists = lists
            }
        }
        // The previous period's ranking arrives after the list, which never waits for it.
        .task(id: viewModel.revision) { await viewModel.loadMovements() }
    }
}

/// The list's one row when the period has nothing ranked.
private struct StatsRankingEmptyRow: View {
    var body: some View {
        StatsLoadStateView(phase: .loaded, emptyTitle: "Nothing Ranked", emptyMessage: "No listening in this period.", isCompact: true) {}
            #if !os(tvOS)
            .listRowSeparator(.hidden)
            #endif
    }
}

/// Play, Shuffle and Radio for a page of songs.
private struct StatsRankingPlayback {
    let isDisabled: Bool
    let play: () -> Void
    let shuffle: () -> Void
    let radio: () -> Void
}

/// The one header every ranking page has (the pinned bar above it names the period): Play, Shuffle and Radio on
/// the songs page, the Minutes / Plays switch, how many are ranked, and what the marks beside the ranks mean.
private struct StatsRankingHeader: View {
    let kind: StatsRankingKind
    let viewModel: StatsViewModel
    @Binding var metric: StatsMetric
    let count: Int
    var playback: StatsRankingPlayback?

    var body: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.md) {
            if let playback {
                MediaDetailSurface<EmptyView>.PlaybackActionRow(
                    isDisabled: playback.isDisabled, play: playback.play, shuffle: playback.shuffle
                ) {
                    Button(action: playback.radio) {
                        MediaDetailSurface<EmptyView>.IconActionLabel(systemImage: EnsembleDesign.Icon.radio)
                    }
                    .mediaDetailActionButtonStyle(role: .secondary)
                    .accessibilityLabel("Radio")
                }
            }
            Picker("Rank by", selection: $metric) {
                Text("Minutes").tag(StatsMetric.minutes)
                Text("Plays").tag(StatsMetric.plays)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(StatsIdentifiers.metricPicker)
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                Text("\(count.formatted()) ranked")
                    .font(EnsembleDesign.Typography.cardSubtitle)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
                RankMovementFootnote(viewModel: viewModel, kind: kind.entryKind, metric: metric)
            }
        }
    }
}

// MARK: - Artists and albums

private struct StatsEntryList: View {
    let kind: StatsRankingKind
    let entries: [StatsEntry]
    let items: StatsLibraryItems
    @Binding var metric: StatsMetric
    let viewModel: StatsViewModel
    @Environment(NavigationCoordinator.self) private var navigationCoordinator

    var body: some View {
        List {
            Section {
                StatsRankingHeader(kind: kind, viewModel: viewModel, metric: $metric, count: entries.count)
                    #if !os(tvOS)
                    .listRowSeparator(.hidden)
                    #endif
            }
            Section {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    row(rank: index + 1, entry: entry)
                }
                if entries.isEmpty { StatsRankingEmptyRow() }
            }
        }
        .listStyle(.plain)
        .animation(.default, value: metric)
        .miniPlayerBottomSpacing()
    }

    @ViewBuilder
    private func row(rank: Int, entry: StatsEntry) -> some View {
        let label = StatsRankedRowLabel(
            kind: kind, rank: rank, entry: entry, items: items,
            movement: viewModel.movement(of: entry, rank: rank, by: metric), period: viewModel.period,
            subtitle: kind == .albums ? entry.subtitle ?? StatsService.unknownArtistName : nil,
            // For an artist or album the count is plays of its songs.
            trailing: metric == .plays ? StatsFormat.songPlays(entry.plays) : StatsFormat.minutes(entry.seconds)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(StatsIdentifiers.row(kind, rank: rank))

        if let destination = destination(for: entry) {
            navigationCoordinator.routeLink(to: destination) { label }
                .buttonStyle(.plain)
        } else {
            label.opacity(0.5)
        }
    }

    private func destination(for entry: StatsEntry) -> NavigationCoordinator.Destination? {
        switch kind {
        case .artists:
            return items.artists[entry.id].map { .artistDetail($0) }
        case .albums:
            return items.tracks[entry.id].flatMap { NavigationCoordinator.Destination.albumPage(of: $0) }
        case .songs:
            return nil
        }
    }
}

// MARK: - Songs

/// Top songs as ranked rows (the same row as Stats' overview, plus the figure ranked by): the page's header
/// gives Play, Shuffle and Radio, a row taps to play and carries the usual context menu. Songs no longer in
/// the library stay in the list, dimmed. The native track table has no column for a rank movement marker or
/// a ranking figure (and the Mac table shows no rank), so the page is a SwiftUI list of at most 100 rows.
private struct StatsSongsList: View {
    let entries: [StatsEntry]
    let items: StatsLibraryItems
    @Binding var metric: StatsMetric
    let viewModel: StatsViewModel
    let nowPlayingVM: NowPlayingViewModel
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var libraryItemInfoRequest: LibraryItemInfoRequest?

    private var playableTracks: [Track] { entries.compactMap { items.tracks[$0.id] } }

    var body: some View {
        List {
            Section {
                StatsRankingHeader(
                    kind: .songs, viewModel: viewModel, metric: $metric, count: entries.count,
                    playback: StatsRankingPlayback(
                        isDisabled: playableTracks.isEmpty,
                        play: { nowPlayingVM.play(tracks: playableTracks) },
                        shuffle: { nowPlayingVM.shufflePlay(tracks: playableTracks) },
                        radio: { nowPlayingVM.enableRadio(tracks: playableTracks) }
                    )
                )
                #if !os(tvOS)
                .listRowSeparator(.hidden)
                #endif
            }
            Section {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    row(rank: index + 1, entry: entry)
                }
                if entries.isEmpty { StatsRankingEmptyRow() }
            }
        }
        .listStyle(.plain)
        .animation(.default, value: metric)
        .miniPlayerBottomSpacing()
        .toolbar {
            EnsembleBrowseToolbar {
                Button {
                    playlistActionRequest = PlaylistActionPresentationHost.request(
                        for: playableTracks,
                        title: "Save as Playlist",
                        createsPlaylistAcrossSources: true
                    )
                } label: {
                    Label("Save as Playlist", systemImage: EnsembleDesign.Icon.addToPlaylist)
                }
                .disabled(playableTracks.isEmpty)
                .accessibilityIdentifier(StatsIdentifiers.saveAsPlaylist)
            }
        }
        .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: nowPlayingVM)
        .libraryItemInfoPresentation(request: $libraryItemInfoRequest)
    }

    @ViewBuilder
    private func row(rank: Int, entry: StatsEntry) -> some View {
        let plays = StatsFormat.plays(entry.plays)
        let minutes = StatsFormat.minutes(entry.seconds)
        let label = StatsRankedRowLabel(
            rank: rank, entry: entry, items: items,
            movement: viewModel.movement(of: entry, rank: rank, by: metric), period: viewModel.period,
            subtitle: entry.subtitle ?? StatsService.unknownArtistName,
            trailing: metric == .plays ? plays : minutes
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(StatsIdentifiers.row(.songs, rank: rank))

        if let track = items.tracks[entry.id], let index = playableTracks.firstIndex(where: { $0.id == track.id }) {
            Button { nowPlayingVM.play(tracks: playableTracks, startingAt: index) } label: { label }
                .buttonStyle(.plain)
                .contextMenu { menu(for: track) }
        } else {
            label.opacity(0.5)
        }
    }

    private func menu(for track: Track) -> some View {
        TrackActionsContextMenu(
            track: track,
            nowPlayingVM: nowPlayingVM,
            context: .library,
            onAddToPlaylist: { selected in playlistActionRequest = PlaylistActionPresentationHost.request(for: [selected]) },
            onGoToAlbum: {
                if let destination = NavigationCoordinator.Destination.album(for: track) {
                    navigationCoordinator.routeFromMenu(to: destination, in: navigationCoordinator.selectedTab)
                }
            },
            onGoToArtist: {
                if let artistId = track.artistRatingKey {
                    navigationCoordinator.routeFromMenu(
                        to: .artist(id: artistId, sourceKey: track.sourceCompositeKey),
                        in: navigationCoordinator.selectedTab
                    )
                }
            },
            onGetInfo: { libraryItemInfoRequest = .track(track) }
        )
    }
}
