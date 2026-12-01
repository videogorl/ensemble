import Charts
import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// What you have been listening to: a range, a headline number with a chart, and your top
/// artists, songs and albums. One scroll; playback lives on the ranked list pages.
public struct StatsView: View {
    let nowPlayingVM: NowPlayingViewModel
    let viewModel: StatsViewModel
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(DependencyContainer.self) private var deps
    @State private var items = StatsLibraryItems()
    #if !os(tvOS)
    @State private var highlights: HighlightsSession?
    #endif

    private static let overviewSongCount = 4
    private static let overviewCardCount = 10

    public init(nowPlayingVM: NowPlayingViewModel, viewModel: StatsViewModel) {
        self.nowPlayingVM = nowPlayingVM
        self.viewModel = viewModel
    }

    private var snapshot: StatsSnapshot? { viewModel.snapshot }
    private func shown(_ kind: StatsEntry.Kind, limit: Int) -> [StatsEntry] {
        guard items.key == itemsKey else { return [] }
        return Array(items.visible(viewModel.overviewCandidates.filter { $0.kind == kind }).prefix(limit))
    }

    private var topSongs: [StatsEntry] { shown(.song, limit: Self.overviewSongCount) }
    private var topArtists: [StatsEntry] { shown(.artist, limit: Self.overviewCardCount) }
    private var topAlbums: [StatsEntry] { shown(.album, limit: Self.overviewCardCount) }

    /// The library rows resolved for the snapshot now on screen; rows for an earlier one are ignored.
    private var itemsKey: String { "\(viewModel.revision)" }
    private var currentItems: StatsLibraryItems { items.key == itemsKey ? items : StatsLibraryItems() }

    #if !os(tvOS)
    /// The reel for what is on screen, once its artwork rows are resolved (so hidden media is known).
    private var highlightReel: HighlightReel? {
        guard let snapshot, items.key == itemsKey else { return nil }
        return HighlightReel.make(
            snapshot: snapshot,
            candidates: viewModel.overviewCandidates,
            items: items,
            insights: deps.settingsManager.insightsLayout.arranged(viewModel.insights)
        )
    }
    #endif

    public var body: some View {
        ZStack(alignment: .top) {
            StatsHeroBackdrop()
                .allowsHitTesting(false)
                .ignoresSafeArea()

            Group {
                if viewModel.hasListens == false {
                    EnsembleStateScaffold(
                        kind: .empty,
                        title: "Nothing to Show Yet",
                        message: "Stats fills in as you listen.",
                        iconSystemName: EnsembleDesign.Icon.stats
                    )
                    .accessibilityIdentifier(StatsIdentifiers.empty)
                } else {
                    content
                }
            }
        }
        .navigationTitle("Stats")
        .accessibilityIdentifier(StatsIdentifiers.screen)
        #if !os(tvOS)
        .toolbar {
            ToolbarItem { StatsSourceMenu(viewModel: viewModel) }
            if let reel = highlightReel {
                ToolbarItem {
                    ShareLink(
                        item: HighlightsShareImage(reel: reel, deps: deps),
                        preview: SharePreview("My Ensemble Highlights")
                    )
                    .accessibilityIdentifier(StatsIdentifiers.share)
                }
            }
        }
        .modifier(HighlightsPresentation(session: $highlights))
        #endif
        .task {
            viewModel.sourceLabels = Dictionary(uniqueKeysWithValues: StatsSourceMenu.sources(in: deps).map { ($0.key, $0.label) })
            await viewModel.reloadIfNeeded(includingInsights: true)
        }
        .onChange(of: viewModel.hiddenSnapshot) {
            Task { await viewModel.reload() }
        }
        .task(id: itemsKey) {
            let key = itemsKey
            let resolved = await viewModel.libraryItems(for: viewModel.overviewCandidates, key: key)
            if !Task.isCancelled { items = resolved }
        }
        // The previous period's ranking arrives after the lists, which never wait for it.
        .task(id: viewModel.revision) { await viewModel.loadMovements() }
    }

    /// How an entry on these lists (ranked by minutes) moved against the previous period.
    private func movement(_ entry: StatsEntry, _ rank: Int) -> RankMovement {
        viewModel.movement(of: entry, rank: rank, by: .minutes)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.sectionSpacing) {
                StatsRangeControls(viewModel: viewModel)
                    .padding(.horizontal)

                if let snapshot {
                    hero(snapshot)
                        .padding(.horizontal)
                    if !topArtists.isEmpty { artistsSection }
                    if !topSongs.isEmpty { songsSection }
                    if !topAlbums.isEmpty { albumsSection }
                    AppleMusicReplayShelf(viewModel: viewModel, nowPlayingVM: nowPlayingVM)
                    InsightsTeaser(viewModel: viewModel, nowPlayingVM: nowPlayingVM)
                }
            }
            .padding(.vertical)
        }
        .statsPeriodBar(viewModel)
        .foregroundScrollActivity()
        .miniPlayerBottomSpacing()
    }

    // MARK: - Hero

    private func hero(_ snapshot: StatsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.lg) {
            (Text("You listened for ")
                + Text(StatsFormat.counted(StatsFormat.minuteCount(snapshot.totalSeconds), "minute", "minutes"))
                .foregroundColor(EnsembleDesign.Color.accent)
                + Text(" \(StatsFormat.phrase(for: snapshot.period))."))
                .font(EnsembleDesign.Typography.screenTitle)
                .accessibilityIdentifier(StatsIdentifiers.heroTitle)

            if let comparison = StatsFormat.comparison(for: snapshot) {
                StatsTrendLabel(comparison)
                    .font(EnsembleDesign.Typography.stateMessage)
            }

            if snapshot.songCount > 0 {
                Text("\(StatsFormat.counted(snapshot.songCount, "different song", "different songs")) · \(StatsFormat.counted(snapshot.artistCount, "artist", "artists"))")
                    .font(EnsembleDesign.Typography.stateMessage)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }

            #if !os(tvOS)
            if let reel = highlightReel {
                Button {
                    highlights = HighlightsSession(reel: reel, backdrop: StatsProfilePhoto.load(in: deps))
                } label: {
                    Label("Play Highlights", systemImage: EnsembleDesign.Icon.playCircleFilled)
                        .font(EnsembleDesign.Typography.chipLabel)
                }
                .buttonStyle(.borderedProminent)
                .tint(EnsembleDesign.Color.accent)
                .accessibilityIdentifier(StatsIdentifiers.highlightsOpen)
            }
            #endif

            StatsBarChart(snapshot: snapshot)
                .frame(height: 170)
        }
    }

    // MARK: - Sections

    private func sectionHeader(_ kind: StatsRankingKind) -> some View {
        HStack {
            EnsembleContentSectionHeader(kind.title)
            Spacer()
            NavigationLink {
                StatsRankingView(kind: kind, viewModel: viewModel, nowPlayingVM: nowPlayingVM)
            } label: {
                Text("See All")
                    .font(EnsembleDesign.Typography.chipLabel)
            }
            .accessibilityIdentifier(StatsIdentifiers.seeAll(kind))
        }
        .padding(.horizontal)
    }

    private var artistsSection: some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            sectionHeader(.artists)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: EnsembleScaffold.Discovery.gridSpacing) {
                    ForEach(Array(topArtists.enumerated()), id: \.element.id) { index, entry in
                        artistCard(rank: index + 1, entry: entry)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    @ViewBuilder
    private func artistCard(rank: Int, entry: StatsEntry) -> some View {
        let card = VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
            HStack(spacing: EnsembleDesign.Spacing.xs) {
                Text("\(rank)")
                    .font(.system(size: 44, weight: .heavy, design: .rounded))
                    .foregroundColor(EnsembleDesign.Color.accent)
                RankMovementMarker(movement: movement(entry, rank), period: viewModel.period, width: 18)
            }
            StatsEntryArtwork(kind: .artists, entry: entry, items: currentItems, size: .card, dimension: 124)
            Text(entry.title)
                .font(EnsembleDesign.Typography.cardTitle)
                .foregroundColor(EnsembleDesign.Color.primaryText)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
            Text(StatsFormat.minutes(entry.seconds))
                .font(EnsembleDesign.Typography.cardSubtitle)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
        }
        .padding(EnsembleDesign.Spacing.md)
        .frame(width: 148, alignment: .leading)
        .background(
            EnsembleDesign.Color.groupedSurface,
            in: RoundedRectangle(cornerRadius: EnsembleDesign.Radius.card, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(StatsIdentifiers.row(.artists, rank: rank))

        if let artist = currentItems.artists[entry.id] {
            navigationCoordinator.routeLink(to: .artistDetail(artist)) { card }
                .buttonStyle(.plain)
        } else {
            card
        }
    }

    private var songsSection: some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            sectionHeader(.songs)
            VStack(spacing: EnsembleDesign.Spacing.md) {
                ForEach(Array(topSongs.enumerated()), id: \.element.id) { index, entry in
                    songRow(rank: index + 1, entry: entry)
                }
            }
            .padding(.horizontal)
        }
    }

    private func songRow(rank: Int, entry: StatsEntry) -> some View {
        let track = currentItems.tracks[entry.id]
        return Button {
            guard let track else { return }
            nowPlayingVM.play(tracks: [track])
        } label: {
            HStack(spacing: EnsembleDesign.Spacing.md) {
                HStack(spacing: 0) {
                    Text("\(rank)")
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundColor(EnsembleDesign.Color.accent)
                        .frame(width: 28)
                    RankMovementMarker(movement: movement(entry, rank), period: viewModel.period)
                }
                StatsEntryArtwork(kind: .songs, entry: entry, items: currentItems, size: .tiny, dimension: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(EnsembleDesign.Typography.rowPrimary)
                        .foregroundColor(EnsembleDesign.Color.primaryText)
                        .lineLimit(1)
                    Text("\(entry.subtitle ?? StatsService.unknownArtistName) · \(StatsFormat.minutes(entry.seconds))")
                        .font(EnsembleDesign.Typography.rowSecondary)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(track == nil ? 0.5 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(StatsIdentifiers.row(.songs, rank: rank))
    }

    private var albumsSection: some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            sectionHeader(.albums)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: EnsembleScaffold.Discovery.gridSpacing) {
                    ForEach(Array(topAlbums.enumerated()), id: \.element.id) { index, entry in
                        albumTile(rank: index + 1, entry: entry)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    @ViewBuilder
    private func albumTile(rank: Int, entry: StatsEntry) -> some View {
        let tile = VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
            StatsEntryArtwork(
                kind: .albums, entry: entry, items: currentItems, size: .card,
                dimension: EnsembleScaffold.MediaCard.hubArtworkDimension
            )
            .overlay(alignment: .topLeading) {
                HStack(spacing: 2) {
                    Text("\(rank)")
                        .font(.headline.weight(.heavy).monospacedDigit())
                    RankMovementMarker(movement: movement(entry, rank), period: viewModel.period, width: 12)
                }
                    .foregroundColor(EnsembleDesign.Color.onAccent)
                    .padding(.horizontal, EnsembleDesign.Spacing.sm)
                    .padding(.vertical, EnsembleDesign.Spacing.xxs)
                    .background(EnsembleDesign.Color.accent, in: Capsule())
                    .padding(EnsembleDesign.Spacing.sm)
            }
            Text(entry.title)
                .font(EnsembleDesign.Typography.cardTitle)
                .foregroundColor(EnsembleDesign.Color.primaryText)
                .lineLimit(1)
            Text(entry.subtitle ?? StatsService.unknownArtistName)
                .font(EnsembleDesign.Typography.cardSubtitle)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
                .lineLimit(1)
            Text(StatsFormat.minutes(entry.seconds))
                .font(EnsembleDesign.Typography.cardMetadata)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
        }
        .frame(width: EnsembleScaffold.MediaCard.hubArtworkDimension, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(StatsIdentifiers.row(.albums, rank: rank))

        if let track = currentItems.tracks[entry.id], let destination = NavigationCoordinator.Destination.album(for: track) {
            navigationCoordinator.routeLink(to: destination) { tile }
                .buttonStyle(.plain)
        } else {
            tile
        }
    }
}

// MARK: - Controls

/// The W M 6M Y All control.
struct StatsRangeControls: View {
    let viewModel: StatsViewModel

    private var rangeBinding: Binding<StatsRange> {
        Binding(
            get: { viewModel.period.range },
            set: { range in Task { await viewModel.select(range: range) } }
        )
    }

    var body: some View {
        Picker("Range", selection: rangeBinding) {
            ForEach(StatsRange.allCases) { range in
                Text(range.shortTitle)
                    .accessibilityLabel(range.accessibilityName)
                    .tag(range)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier(StatsIdentifiers.range)
    }
}

extension View {
    /// Pins the period stepper under the navigation bar while the content scrolls beneath it.
    func statsPeriodBar(_ viewModel: StatsViewModel) -> some View {
        safeAreaInset(edge: .top, spacing: 0) { StatsPeriodBar(viewModel: viewModel) }
    }
}

/// Previous and next arrows around the period's dates, accent-coloured while it is the current period.
/// All time has no stepping, so it has no bar.
struct StatsPeriodBar: View {
    let viewModel: StatsViewModel

    var body: some View {
        if viewModel.period.range.isSteppable {
            HStack(spacing: EnsembleDesign.Spacing.sm) {
                stepButton(direction: -1, systemImage: EnsembleDesign.Icon.back, identifier: StatsIdentifiers.periodPrevious, label: "Previous period")
                Text(StatsFormat.periodTitle(for: viewModel.snapshot, period: viewModel.period))
                    .font(EnsembleDesign.Typography.cardTitle)
                    .foregroundColor(viewModel.period.offset == 0 ? EnsembleDesign.Color.accent : EnsembleDesign.Color.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier(StatsIdentifiers.periodTitle)
                stepButton(direction: 1, systemImage: EnsembleDesign.Icon.chevronRight, identifier: StatsIdentifiers.periodNext, label: "Next period")
                Spacer(minLength: 0)
            }
            .padding(.horizontal)
            .padding(.vertical, EnsembleDesign.Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(tvOS)
            .background(.regularMaterial)
            #else
            .background(.bar)
            #endif
            // Its own accessibility container, so a parent screen's identifier cannot replace the
            // stepper's: SwiftUI hands an ancestor's identifier to children that are not in a container
            // of their own, and the inset is not scroll content.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(StatsIdentifiers.periodBar)
        }
    }

    private func stepButton(direction: Int, systemImage: String, identifier: String, label: String) -> some View {
        Button {
            Task { await viewModel.step(direction) }
        } label: {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(viewModel.canStep(direction) ? EnsembleDesign.Color.accent : EnsembleDesign.Color.secondaryText.opacity(0.4))
        .disabled(!viewModel.canStep(direction))
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Chart

private struct StatsBarChart: View {
    let snapshot: StatsSnapshot

    var body: some View {
        let range = snapshot.period.range
        let labels = range.axisLabels
        Chart(snapshot.buckets) { bucket in
            BarMark(
                x: .value("Period", bucket.start, unit: range.barUnit),
                y: .value("Minutes", bucket.minutes)
            )
            .foregroundStyle(EnsembleDesign.Color.accent)
            .cornerRadius(3)
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: labels.component, count: labels.count)) { _ in
                AxisValueLabel(format: labels.format, centered: range == .week || range == .month)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .accessibilityIdentifier(StatsIdentifiers.heroChart)
        .accessibilityLabel("Minutes listened")
    }
}

// MARK: - Backdrop

/// A soft wash over the top of the screen: a heavy blur of the profile photo when one is set,
/// otherwise the accent color.
private struct StatsHeroBackdrop: View {
    @Environment(DependencyContainer.self) private var deps
    @State private var image: PlatformImage?
    @State private var blurred: PlatformImage?
    private var profileStore: UserProfileStore { deps.userProfileStore }

    private let height: CGFloat = 340

    private var cacheKey: String? {
        profileStore.profileImageURL.map {
            "profile|\($0.path)|\(profileStore.profile.lastModified.timeIntervalSinceReferenceDate)"
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            if let image {
                ArtworkDetailBackground(
                    image: image,
                    preBlurredImage: blurred,
                    preBlurredCacheKey: cacheKey,
                    height: height
                )
            } else {
                LinearGradient(
                    colors: [EnsembleDesign.Color.accent.opacity(0.28), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: cacheKey) { await load() }
    }

    private func load() async {
        guard let url = profileStore.profileImageURL, let cacheKey else {
            image = nil
            blurred = nil
            return
        }
        #if canImport(UIKit)
        let loaded = UIImage(contentsOfFile: url.path)
        #elseif canImport(AppKit)
        let loaded = NSImage(contentsOf: url)
        #endif
        image = loaded
        blurred = ArtworkBlurRenderer.cachedBlurredImage(forStableKey: cacheKey)
        guard let loaded, blurred == nil else { return }
        blurred = await deps.artworkLoader.blurredImage(
            for: loaded,
            cacheKey: cacheKey,
            scheduler: deps.foregroundWorkScheduler
        )
    }
}
