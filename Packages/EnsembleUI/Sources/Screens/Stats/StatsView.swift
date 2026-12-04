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
    /// The library rows, and the entries they were resolved for, kept as a pair: a period or source switch
    /// leaves them on screen until the next pair lands, so the sections never blank out between loads.
    @State private var items = StatsLibraryItems()
    @State private var shownCandidates: [StatsEntry] = []
    @State private var replay: AppleMusicReplay?
    @State private var showsAbout = false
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
        Array(items.visible(shownCandidates.filter { $0.kind == kind }).prefix(limit))
    }

    private var topSongs: [StatsEntry] { shown(.song, limit: Self.overviewSongCount) }
    private var topArtists: [StatsEntry] { shown(.artist, limit: Self.overviewCardCount) }
    private var topAlbums: [StatsEntry] { shown(.album, limit: Self.overviewCardCount) }

    private var itemsKey: String { "\(viewModel.revision)|\(viewModel.insightsRevision)" }
    private var currentItems: StatsLibraryItems { items }

    #if !os(tvOS)
    /// The reel for what is on screen, once its artwork rows are resolved (so hidden media is known).
    private var highlightReel: HighlightReel? {
        guard let snapshot, !items.key.isEmpty else { return nil }
        return HighlightReel.make(
            snapshot: snapshot,
            candidates: shownCandidates,
            items: items,
            // Cards still loading may be the previous period's, so the reel waits for this period's.
            insights: viewModel.insightsPhase == .loaded ? deps.settingsManager.insightsLayout.arranged(viewModel.insights) : [],
            parts: viewModel.periodParts
        )
    }
    #endif

    public var body: some View {
        ZStack(alignment: .top) {
            StatsHeroBackdrop()
                .allowsHitTesting(false)
                .ignoresSafeArea()

            Group {
                if snapshot != nil {
                    content
                } else {
                    StatsLoadStateView(phase: viewModel.unloadedPhase) {
                        Task { await viewModel.reload(includingInsights: true) }
                    }
                }
            }
        }
        .navigationTitle("Stats")
        // An inline title: a large one drew no title at rest under the pinned period bar and left a gap.
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .accessibilityIdentifier(StatsIdentifiers.screen)
        #if !os(tvOS)
        .toolbar {
            if StatsSourceMenu.sources(in: deps).count > 1 {
                ToolbarItem { StatsSourceMenu(viewModel: viewModel) }
            }
            ToolbarItem {
                Button { showsAbout = true } label: {
                    Label("How Stats Are Counted", systemImage: EnsembleDesign.Icon.info)
                }
                .accessibilityIdentifier(StatsIdentifiers.about)
            }
        }
        .sheet(isPresented: $showsAbout) { StatsAboutSheet() }
        .modifier(HighlightsPresentation(session: $highlights))
        #endif
        .task {
            viewModel.sourceLabels = Dictionary(uniqueKeysWithValues: StatsSourceMenu.sources(in: deps).map { ($0.key, $0.label) })
            await viewModel.reloadIfNeeded(includingInsights: true)
        }
        .onChange(of: viewModel.hiddenSnapshot) {
            Task { await viewModel.reload() }
        }
        // Enabling, disabling, adding, removing or hiding a source, by profile or Focus (on iPad or Mac, Settings can be beside this screen).
        .onChange(of: deps.statsSourceKeys()) {
            Task { await viewModel.reloadIfNeeded(includingInsights: true) }
        }
        .task(id: itemsKey) { await loadItems() }
        .modifier(AppleMusicReplayLoading(viewModel: viewModel, replay: $replay))
        // The previous period's ranking arrives after the lists, which never wait for it.
        .task(id: viewModel.revision) { await viewModel.loadMovements() }
    }

    private func loadItems() async {
        let key = itemsKey
        let candidates = viewModel.overviewCandidates
        // The songs and artists insight pages feature, and each part's leaders, are resolved too, so the reel can show
        // their covers and pass over hidden ones.
        let partLeaders = viewModel.periodParts?.parts.flatMap { $0.artists + $0.songs + $0.albums } ?? []
        let resolved = await viewModel.libraryItems(
            for: candidates + viewModel.insights.compactMap(\.featuredEntry) + partLeaders, key: key
        )
        if !Task.isCancelled {
            items = resolved
            shownCandidates = candidates
        }
    }

    /// How an entry on these lists (ranked by minutes) moved against the previous period.
    private func movement(_ entry: StatsEntry, _ rank: Int) -> RankMovement {
        viewModel.movement(of: entry, rank: rank, by: .minutes)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.exploreSectionSpacing) {
                if let snapshot, viewModel.chosenSourceIsEmpty, let key = viewModel.sourceCompositeKey {
                    chosenSourceEmpty(snapshot, source: viewModel.sourceLabels[key] ?? "This Source")
                } else if let snapshot {
                    hero(snapshot)
                        .padding(.horizontal)
                    if !topArtists.isEmpty { artistsSection }
                    if !topSongs.isEmpty { songsSection }
                    if !topAlbums.isEmpty { albumsSection }
                    if let replay, replay.belongs(to: snapshot) { AppleMusicReplayShelf(replay: replay, nowPlayingVM: nowPlayingVM) }
                    InsightsTeaser(viewModel: viewModel, nowPlayingVM: nowPlayingVM)
                }
            }
            .padding(.vertical)
        }
        // The Sources menu is an icon, so the bar names a chosen source here too.
        .statsPeriodBar(viewModel, indicatesSourceFilter: true)
        .foregroundScrollActivity()
        .miniPlayerBottomSpacing()
    }

    // MARK: - Hero

    /// The chosen source has nothing in the period: say so, with the way back to every source, and no chart.
    private func chosenSourceEmpty(_ snapshot: StatsSnapshot, source: String) -> some View {
        StatsLoadStateView(
            phase: .loaded,
            emptyTitle: "No Listening from \(source)",
            emptyMessage: "Nothing from \(source) \(StatsFormat.phrase(for: snapshot.period)).",
            emptyIdentifier: StatsIdentifiers.sourceEmpty,
            isCompact: true,
            emptyAction: ("Show All Sources", EnsembleDesign.Icon.filterCircle, {
                Task { await viewModel.select(sourceCompositeKey: nil) }
            })
        ) {}
    }

    private func hero(_ snapshot: StatsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.lg) {
            // Three lines: the lead-in and the period phrase small, the figure as large as before.
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                Text("You listened for")
                    .font(.title3.weight(.semibold))
                Text(StatsFormat.counted(StatsFormat.minuteCount(snapshot.totalSeconds), "minute", "minutes"))
                    .font(EnsembleDesign.Typography.screenTitle)
                    .foregroundColor(EnsembleDesign.Color.accent)
                Text(StatsFormat.phrase(for: snapshot.period))
                    .font(.title3.weight(.semibold))
            }
            .accessibilityElement(children: .combine)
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
                    highlights = HighlightsSession(reel: reel, backdrop: StatsProfilePhoto.load(in: deps), nowPlayingVM: nowPlayingVM)
                } label: {
                    // White on the tinted glass: the label otherwise took the tint and could not be read.
                    Label("Play Highlights", systemImage: EnsembleDesign.Icon.playCircleFilled)
                        .font(EnsembleDesign.Typography.chipLabel)
                        .foregroundStyle(.white)
                }
                .statsActionButtonStyle(prominent: true)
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
            // Once, under the first ranked section, to say what the marks beside the ranks mean.
            RankMovementFootnote(viewModel: viewModel, kind: .artist)
                .padding(.horizontal)
        }
    }

    @ViewBuilder
    private func artistCard(rank: Int, entry: StatsEntry) -> some View {
        let card = VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
            StatsEntryArtwork(kind: .artists, entry: entry, items: currentItems, size: .card, dimension: 124)
                .overlay(alignment: .topLeading) {
                    RankBadge(rank: rank, movement: movement(entry, rank), period: viewModel.period)
                }
            Text(entry.title)
                .font(EnsembleDesign.Typography.cardTitle)
                .foregroundColor(EnsembleDesign.Color.primaryText)
                .lineLimit(1)
            Text(StatsFormat.minutes(entry.seconds))
                .font(EnsembleDesign.Typography.cardSubtitle)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
        }
        .padding(EnsembleDesign.Spacing.md)
        .frame(width: 148, alignment: .leading)
        .background(
            EnsembleDesign.Color.statsCardSurface,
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

    /// The ranked songs this screen resolved, as the Top Songs page queues them: a tapped row plays the list from there.
    private var songQueue: [Track] {
        items.visible(shownCandidates.filter { $0.kind == .song }).compactMap { items.tracks[$0.id] }
    }

    private func songRow(rank: Int, entry: StatsEntry) -> some View {
        let track = currentItems.tracks[entry.id]
        return Button {
            let queue = songQueue
            guard let track, let index = queue.firstIndex(where: { $0.id == track.id }) else { return }
            nowPlayingVM.play(tracks: queue, startingAt: index)
        } label: {
            StatsRankedRowLabel(
                rank: rank, entry: entry, items: currentItems, movement: movement(entry, rank), period: viewModel.period,
                subtitle: "\(entry.subtitle ?? StatsService.unknownArtistName) · \(StatsFormat.minutes(entry.seconds))"
            )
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
                RankBadge(rank: rank, movement: movement(entry, rank), period: viewModel.period)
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

        if let track = currentItems.tracks[entry.id], let destination = NavigationCoordinator.Destination.albumPage(of: track) {
            navigationCoordinator.routeLink(to: destination) { tile }
                .buttonStyle(.plain)
        } else {
            tile
        }
    }
}

// MARK: - Controls

/// The W M 6M Y All control, or Week Month 6 Months Year All where it has room.
struct StatsRangeControls: View {
    let viewModel: StatsViewModel
    var spellsOut = false

    private var rangeBinding: Binding<StatsRange> {
        Binding(
            get: { viewModel.period.range },
            set: { range in Task { await viewModel.select(range: range) } }
        )
    }

    var body: some View {
        Picker("Range", selection: rangeBinding) {
            ForEach(StatsRange.allCases) { range in
                Text(spellsOut ? range.title : range.shortTitle)
                    .accessibilityLabel(range.accessibilityName)
                    .tag(range)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier(StatsIdentifiers.range)
    }
}

extension View {
    /// Pins the period stepper under the navigation bar while the content scrolls beneath it. `indicatesSourceFilter`
    /// has the bar say when one source is chosen.
    func statsPeriodBar(_ viewModel: StatsViewModel, indicatesSourceFilter: Bool = false) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            StatsPeriodBar(viewModel: viewModel, indicatesSourceFilter: indicatesSourceFilter)
        }
    }
}

/// The pinned bar under the navigation bar: the range picker, then the period stepper (previous and next arrows
/// around the period's dates, accent-coloured while it is the current period; tapping the dates returns to the
/// current period, as does the Today / This Month / This Year button shown away from it). All time has no
/// stepping, so it shows the picker alone.
///
/// Always two lines: the picker (spelled out when it has room), then the stepper with the return button beside
/// it where that fits.
struct StatsPeriodBar: View {
    let viewModel: StatsViewModel
    var indicatesSourceFilter = false

    var body: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
            // Always two lines: the range picker, then the stepper, so the bar does not change height
            // between ranges and the return-to-current button has room.
            ViewThatFits(in: .horizontal) {
                StatsRangeControls(viewModel: viewModel, spellsOut: true)
                StatsRangeControls(viewModel: viewModel)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: EnsembleDesign.Spacing.md) {
                    stepper
                    currentButton
                }
                stepper
            }
            if viewModel.phase == .failed, viewModel.snapshot != nil {
                // The numbers below are from the last load that worked, so say this one did not.
                HStack(spacing: EnsembleDesign.Spacing.sm) {
                    Label("Couldn't load this period", systemImage: EnsembleDesign.Icon.error)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1)
                    Button("Try Again") { Task { await viewModel.reload() } }
                }
                .font(EnsembleDesign.Typography.cardMetadata)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(StatsIdentifiers.refreshFailed)
            }
            if indicatesSourceFilter, let key = viewModel.sourceCompositeKey {
                Label("Filtered to \(viewModel.sourceLabels[key] ?? "one source")", systemImage: EnsembleDesign.Icon.filterCircle)
                    .font(EnsembleDesign.Typography.cardMetadata)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
                    .lineLimit(1)
                    .accessibilityIdentifier(StatsIdentifiers.sourceFilter)
            }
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

    @ViewBuilder
    private var stepper: some View {
        if viewModel.period.range.isSteppable {
            HStack(spacing: EnsembleDesign.Spacing.xs) {
                stepButton(direction: -1, systemImage: EnsembleDesign.Icon.back, identifier: StatsIdentifiers.periodPrevious, label: "Previous period")
                Button {
                    Task { await viewModel.showCurrentPeriod() }
                } label: {
                    Text(StatsFormat.periodTitle(for: viewModel.snapshot, period: viewModel.period))
                        .font(EnsembleDesign.Typography.cardTitle)
                        .foregroundColor(viewModel.period.offset == 0 ? EnsembleDesign.Color.accent : EnsembleDesign.Color.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        // Fills the space the arrows leave, so they stay put as the dates change length.
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(viewModel.period.offset == 0 ? "" : "Returns to the current period")
                .accessibilityIdentifier(StatsIdentifiers.periodTitle)
                stepButton(direction: 1, systemImage: EnsembleDesign.Icon.chevronRight, identifier: StatsIdentifiers.periodNext, label: "Next period")
            }
        }
    }

    /// Back to the current period, shown only away from it.
    @ViewBuilder
    private var currentButton: some View {
        if viewModel.period.range.isSteppable, viewModel.period.offset != 0 {
            Button(viewModel.period.range.currentTitle) {
                Task { await viewModel.showCurrentPeriod() }
            }
            .font(EnsembleDesign.Typography.chipLabel)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .fixedSize()
            .accessibilityHint("Returns to the current period")
            .accessibilityIdentifier(StatsIdentifiers.periodCurrent)
        }
    }

    private func stepButton(direction: Int, systemImage: String, identifier: String, label: String) -> some View {
        Button {
            Task { await viewModel.step(direction) }
        } label: {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                // A 44 pt target that lays out as 32 pt, as the arrows did before, so the bar does not get wider.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-6)
        // Above the dates, which the target overlaps by those 6 pt.
        .zIndex(1)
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
        // The bar still filling (today, this month) is drawn lighter and read as "so far", so it never looks like a drop.
        let current = snapshot.inProgressBucket()?.start
        Chart(snapshot.buckets) { bucket in
            let minutes = StatsFormat.counted(StatsFormat.minuteCount(bucket.seconds), "minute", "minutes")
            BarMark(
                x: .value("Period", bucket.start, unit: range.barUnit),
                y: .value("Minutes", bucket.minutes)
            )
            .foregroundStyle(EnsembleDesign.Color.accent.opacity(bucket.start == current ? 0.4 : 1))
            .cornerRadius(3)
            .accessibilityLabel(StatsFormat.barName(bucket.start, unit: range.barUnit))
            .accessibilityValue(bucket.start == current ? "\(minutes) so far" : minutes)
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: labels.component, count: labels.count)) { _ in
                AxisValueLabel(format: labels.format, centered: range.centersAxisLabels)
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
