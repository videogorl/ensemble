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

    private var entryKind: StatsEntry.Kind {
        switch kind {
        case .songs: return .song
        case .artists: return .artist
        case .albums: return .album
        }
    }

    private var rankedEntries: [StatsEntry] { viewModel.ranked(entryKind, by: metric) }

    /// The rows resolved for exactly this snapshot; rows for another are ignored, so a source or range
    /// switch never leaves Play and Shuffle on the old copies. They cover both measures' lists, so
    /// switching Minutes and Plays only reorders what is already on screen.
    private var itemsKey: String { "\(viewModel.revision)" }
    private var resolvedEntries: [StatsEntry] {
        var seen = Set<String>()
        return (viewModel.ranked(entryKind, by: .minutes) + viewModel.ranked(entryKind, by: .plays)).filter { seen.insert($0.id).inserted }
    }
    private var isResolved: Bool { items.key == itemsKey }
    private var currentItems: StatsLibraryItems { isResolved ? items : StatsLibraryItems() }
    private var entries: [StatsEntry] { isResolved ? items.visible(rankedEntries) : [] }

    var body: some View {
        Group {
            switch kind {
            case .songs:
                StatsSongsList(entries: entries, items: currentItems, metric: $metric, viewModel: viewModel, nowPlayingVM: nowPlayingVM)
            case .artists, .albums:
                StatsEntryList(kind: kind, entries: entries, items: currentItems, metric: $metric, viewModel: viewModel)
            }
        }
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
            let resolved = await viewModel.libraryItems(for: resolvedEntries, key: key)
            if !Task.isCancelled { items = resolved }
        }
        // The previous period's ranking arrives after the list, which never waits for it.
        .task(id: viewModel.revision) { await viewModel.loadMovements() }
    }
}

/// The Minutes / Plays switch and the line saying what the page covers.
private struct StatsRankingHeader: View {
    let viewModel: StatsViewModel
    @Binding var metric: StatsMetric
    let summary: String

    var body: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
            Text("\(StatsFormat.periodTitle(for: viewModel.snapshot, period: viewModel.period)) · \(summary)")
                .font(EnsembleDesign.Typography.stateMessage)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
            Picker("Rank by", selection: $metric) {
                Text("Minutes").tag(StatsMetric.minutes)
                Text("Plays").tag(StatsMetric.plays)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(StatsIdentifiers.metricPicker)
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
                StatsRankingHeader(viewModel: viewModel, metric: $metric, summary: "\(entries.count) ranked")
                    #if !os(tvOS)
                    .listRowSeparator(.hidden)
                    #endif
            }
            Section {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    row(rank: index + 1, entry: entry)
                }
            }
        }
        .listStyle(.plain)
        .animation(.default, value: metric)
        .toolbar { ToolbarItem { StatsSourceMenu(viewModel: viewModel) } }
        .miniPlayerBottomSpacing()
    }

    @ViewBuilder
    private func row(rank: Int, entry: StatsEntry) -> some View {
        let label = HStack(spacing: EnsembleDesign.Spacing.md) {
            HStack(spacing: 0) {
                Text("\(rank)")
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundColor(EnsembleDesign.Color.accent)
                    .frame(minWidth: 28)
                RankMovementMarker(movement: viewModel.movement(of: entry, rank: rank, by: metric), period: viewModel.period)
            }
            StatsEntryArtwork(kind: kind, entry: entry, items: items, size: .tiny, dimension: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(EnsembleDesign.Typography.rowPrimary)
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                    .lineLimit(1)
                Text(detail(entry))
                    .font(EnsembleDesign.Typography.rowSecondary)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(StatsIdentifiers.row(kind, rank: rank))

        if let destination = destination(for: entry) {
            navigationCoordinator.routeLink(to: destination) { label }
                .buttonStyle(.plain)
        } else {
            label.opacity(0.5)
        }
    }

    private func detail(_ entry: StatsEntry) -> String {
        let plays = StatsFormat.songPlays(entry.plays)
        let measure = metric == .plays ? plays : StatsFormat.minutes(entry.seconds)
        let other = metric == .plays ? StatsFormat.minutes(entry.seconds) : plays
        let lead = kind == .albums ? entry.subtitle.map { "\($0) · " } ?? "" : ""
        return "\(lead)\(measure) · \(other)"
    }

    private func destination(for entry: StatsEntry) -> NavigationCoordinator.Destination? {
        switch kind {
        case .artists:
            return items.artists[entry.id].map { .artistDetail($0) }
        case .albums:
            return items.tracks[entry.id].flatMap { NavigationCoordinator.Destination.album(for: $0) }
        case .songs:
            return nil
        }
    }
}

// MARK: - Songs

/// Top songs as a library track list: the shared header gives Play, Shuffle and Radio, and each
/// row taps to play and carries the usual context menu. Songs no longer in the library follow
/// the list, shown but not playable.
private struct StatsSongsList: View {
    let entries: [StatsEntry]
    let items: StatsLibraryItems
    @Binding var metric: StatsMetric
    let viewModel: StatsViewModel
    let nowPlayingVM: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(MediaSourceActionPresenter.self) private var sourceActionPresenter
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var libraryItemInfoRequest: LibraryItemInfoRequest?
    @State private var currentTrackId: String?
    @State private var nvmRecentPlaylistTitle: String?
    @State private var trackListSupplementalMetadataWidth: CGFloat = 0

    private var playableTracks: [Track] { entries.compactMap { items.tracks[$0.id] } }
    /// Each row's rank in the whole ranking and what it is ranked by.
    private var rowAnnotations: [String: TrackRowAnnotation] {
        var annotations: [String: TrackRowAnnotation] = [:]
        for (index, entry) in entries.enumerated() {
            guard let track = items.tracks[entry.id] else { continue }
            // The native table's number column is a fixed label, so movement rides with the measure.
            let measure = metric == .plays ? StatsFormat.plays(entry.plays) : StatsFormat.minutes(entry.seconds)
            let moved = viewModel.movement(of: entry, rank: index + 1, by: metric).shortText
            annotations[track.playbackIdentity] = TrackRowAnnotation(
                rank: index + 1,
                measure: [measure, moved].compactMap { $0 }.joined(separator: " · ")
            )
        }
        return annotations
    }

    private var missingEntries: [StatsEntry] { entries.filter { items.tracks[$0.id] == nil } }

    var body: some View {
        TrackListHost(
            tracks: playableTracks,
            configuration: NativeTrackListConfiguration(
                showTrackNumbers: true,
                bottomContentInset: TrackListLayoutMetrics.miniPlayerBottomSpacing,
                supplementalMetadataWidth: trackListSupplementalMetadataWidth,
                rowAnnotations: rowAnnotations,
                currentTrackId: currentTrackId,
                availabilityGeneration: deps.trackAvailabilityResolver.availabilityGeneration,
                activeDownloadTrackIdentities: deps.offlineDownloadService.activeDownloadTrackIdentities,
                interactionModel: interactionModel
            ),
            tableHeaderContent: AnyView(header),
            tableHeaderRevision: "\(metric.rawValue)|\(entries.count)|\(viewModel.period.offset)|\(viewModel.period.range.rawValue)",
            tableFooterContent: missingEntries.isEmpty ? nil : AnyView(missingFooter)
        ) { _, index in
            nowPlayingVM.play(tracks: playableTracks, startingAt: index)
        }
        .measuredWidth(onChange: { width in
            if abs(trackListSupplementalMetadataWidth - width) > 1 { trackListSupplementalMetadataWidth = width }
        })
        .toolbar {
            ToolbarItem { StatsSourceMenu(viewModel: viewModel) }
            ToolbarItem {
                Menu {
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
                } label: {
                    Label("More", systemImage: EnsembleDesign.Icon.moreCircle)
                }
            }
        }
        .nowPlayingTrackListObservation(
            nowPlayingVM: nowPlayingVM,
            currentTrackId: $currentTrackId,
            recentPlaylistTitle: $nvmRecentPlaylistTitle
        )
        .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: nowPlayingVM)
        .libraryItemInfoPresentation(request: $libraryItemInfoRequest)
    }

    private var interactionModel: TrackRowInteractionModel {
        .nowPlayingActions(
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
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.md) {
            MediaDetailSurface<EmptyView>.VirtualCollectionHeader(
                title: "Top Songs",
                subtitle: StatsFormat.periodTitle(for: viewModel.snapshot, period: viewModel.period),
                tertiary: "\(entries.count) songs",
                isDisabled: playableTracks.isEmpty,
                artwork: {
                    MediaDetailSurface<EmptyView>.SymbolArtwork(
                        systemImage: EnsembleDesign.Icon.stats,
                        foregroundColor: EnsembleDesign.Color.accent,
                        backgroundColor: EnsembleDesign.Color.accent.opacity(0.16)
                    )
                },
                play: { nowPlayingVM.play(tracks: playableTracks) },
                shuffle: { nowPlayingVM.shufflePlay(tracks: playableTracks) },
                radio: { nowPlayingVM.enableRadio(tracks: playableTracks) }
            )
            Picker("Rank by", selection: $metric) {
                Text("Minutes").tag(StatsMetric.minutes)
                Text("Plays").tag(StatsMetric.plays)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)
            .accessibilityIdentifier(StatsIdentifiers.metricPicker)
        }
    }

    private var missingFooter: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
            EnsembleContentSectionHeader("Not in Your Library")
            ForEach(missingEntries) { entry in
                HStack(spacing: EnsembleDesign.Spacing.md) {
                    StatsEntryArtwork(kind: .songs, entry: entry, items: items, size: .tiny, dimension: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(EnsembleDesign.Typography.rowPrimary)
                            .lineLimit(1)
                        Text("\(entry.subtitle ?? StatsService.unknownArtistName) · \(StatsFormat.plays(entry.plays)) · \(StatsFormat.minutes(entry.seconds))")
                            .font(EnsembleDesign.Typography.rowSecondary)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .opacity(0.5)
            }
        }
        .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)
        .padding(.vertical, EnsembleDesign.Spacing.lg)
    }
}
