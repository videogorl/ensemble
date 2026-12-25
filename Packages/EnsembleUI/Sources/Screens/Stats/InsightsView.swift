import Charts
import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

extension StatsIdentifiers {
    static let insightsSection = "stats.insights"
    static let insightsSeeAll = "stats.insights.seeAll"
    static let insightsScreen = "insights.screen"
    static let insightsEdit = "insights.edit"
    static let insightsEmpty = "insights.empty"
    static let insightsThin = "insights.thin"
    static func insightCard(_ kind: InsightKind) -> String { "insights.card.\(kind.rawValue)" }
    static let insightDetail = "insights.detail"
    static let insightDetailNumber = "insights.detail.number"
    static let insightDetailChart = "insights.detail.chart"
    static let insightBreakdown = "insights.detail.breakdown"
    static let insightCalendar = "insights.detail.calendar"
    static let orbitReset = "insights.detail.orbitReset"
    static func insightVisibility(_ kind: InsightKind) -> String { "insights.edit.visible.\(kind.rawValue)" }
}

/// Every insight card for the range and source chosen on Stats, arranged by the user's layout.
struct InsightsView: View {
    let viewModel: StatsViewModel
    let nowPlayingVM: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @State private var isEditing = false
    @State private var orbitArtwork: OrbitArtwork?

    private var cards: [InsightCard] {
        deps.settingsManager.insightsLayout.arranged(viewModel.insights)
    }

    private var isThin: Bool { viewModel.snapshot.map(StatsInsightMinimums.isThin) == true }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.lg) {
                if cards.isEmpty {
                    // Loading, a failure and no cards are three different states; the cards of the period before
                    // stay on screen while new ones load.
                    StatsLoadStateView(
                        phase: viewModel.snapshot == nil ? viewModel.unloadedPhase : viewModel.insightsPhase,
                        failedTitle: "Couldn't Load Insights",
                        emptyTitle: viewModel.insights.isEmpty ? "No Insights for This Range" : "All Cards Are Hidden",
                        emptyMessage: viewModel.insights.isEmpty
                            ? (isThin ? StatsInsightMinimums.moreListeningNote : "Try another range, or listen a little more.")
                            : "Choose Edit Cards to bring some back.",
                        emptyIdentifier: StatsIdentifiers.insightsEmpty,
                        isCompact: true
                    ) {
                        Task { await viewModel.reload(includingInsights: true) }
                    }
                }
                ForEach(cards) { card in
                    navigationCoordinator.routeLink(to: .stats(.insight(card.kind))) {
                        InsightCardView(card: card, isCompact: true, orbitArtwork: card.kind == .artistOrbit ? orbitArtwork : nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(StatsIdentifiers.insightCard(card.kind))
                }
                if !cards.isEmpty, isThin, viewModel.insightsPhase == .loaded {
                    // Pattern cards were left out for lack of listening; say so rather than look broken.
                    Text(StatsInsightMinimums.moreListeningNote)
                        .font(EnsembleDesign.Typography.stateMessage)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier(StatsIdentifiers.insightsThin)
                }
            }
            .padding([.horizontal, .top])
        }
        .statsPeriodBar(viewModel, indicatesSourceFilter: true)
        .navigationTitle("Insights")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .accessibilityIdentifier(StatsIdentifiers.insightsScreen)
        .toolbar {
            EnsembleBrowseToolbar {
                Button("Edit Cards") { isEditing = true }
                    .accessibilityIdentifier(StatsIdentifiers.insightsEdit)
            }
        }
        .sheet(isPresented: $isEditing) { InsightsEditSheet() }
        .task { await viewModel.reloadIfNeeded(includingInsights: true) }
        .task(id: "\(viewModel.revision)|\(viewModel.insightsRevision)") {
            let resolved = await OrbitArtwork.resolve(for: viewModel.insights.first { $0.kind == .artistOrbit }, viewModel: viewModel)
            if !Task.isCancelled { orbitArtwork = resolved }
        }
    }
}

/// The two-card preview at the bottom of Stats.
struct InsightsTeaser: View {
    let viewModel: StatsViewModel
    let nowPlayingVM: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @State private var orbitArtwork: OrbitArtwork?

    /// Listening Time is left out: its bars are the hero chart's, just above. The next card in the user's order shows instead.
    private var cards: [InsightCard] {
        Array(deps.settingsManager.insightsLayout.arranged(viewModel.insights).filter { $0.kind != .listeningTime }.prefix(2))
    }

    var body: some View {
        // Cards the user hid still leave the header, so Edit Cards stays one tap away.
        if !viewModel.insights.isEmpty {
            VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
                HStack {
                    EnsembleContentSectionHeader("Insights")
                    Spacer()
                    navigationCoordinator.routeLink(to: .stats(.insights)) {
                        Text("See All").font(EnsembleDesign.Typography.chipLabel)
                    }
                    .accessibilityIdentifier(StatsIdentifiers.insightsSeeAll)
                }
                ForEach(cards) { card in
                    navigationCoordinator.routeLink(to: .stats(.insight(card.kind))) {
                        InsightCardView(card: card, isCompact: true, orbitArtwork: card.kind == .artistOrbit ? orbitArtwork : nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(StatsIdentifiers.insightCard(card.kind))
                }
            }
            .padding(.horizontal)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(StatsIdentifiers.insightsSection)
            .task(id: "\(viewModel.revision)|\(viewModel.insightsRevision)") {
                let resolved = await OrbitArtwork.resolve(for: viewModel.insights.first { $0.kind == .artistOrbit }, viewModel: viewModel)
                if !Task.isCancelled { orbitArtwork = resolved }
            }
        } else if viewModel.insightsPhase == .failed {
            StatsLoadStateView(phase: .failed, failedTitle: "Couldn't Load Insights", isCompact: true) {
                Task { await viewModel.reload(includingInsights: true) }
            }
        }
    }
}

// MARK: - Card

/// The headline sentence, with a trend arrow when it compares with an earlier stretch.
private struct InsightHeadline: View {
    let card: InsightCard
    let font: Font

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: EnsembleDesign.Spacing.xs) {
            if let trend = card.trend {
                Image(systemName: trend.symbolName)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
            Text(card.headline)
                .font(font)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.headline)
    }
}

/// A rounded card: a small accent label, one sentence saying what was found, then a small chart.
struct InsightCardView: View {
    let card: InsightCard
    let isCompact: Bool
    /// The artists' library rows, so a compact Artist Orbit can draw artwork.
    var orbitArtwork: OrbitArtwork?

    var body: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
            Text(card.kind.label)
                .font(EnsembleDesign.Typography.cardSubtitle.weight(.semibold))
                .foregroundColor(EnsembleDesign.Color.accent)
            InsightHeadline(card: card, font: EnsembleDesign.Typography.rowPrimary.weight(.semibold))
                .foregroundColor(EnsembleDesign.Color.primaryText)
            if isCompact, card.compactRowCount > 0 {
                InsightRowsList(rows: Array(card.rows.prefix(card.compactRowCount)), openPlaylists: false)
            } else {
                InsightChart(data: card.chart, isCompact: isCompact, orbitArtwork: orbitArtwork)
                    .modifier(CompactChartSize(chart: card.chart, isCompact: isCompact))
                    .allowsHitTesting(false)
                if case .trend = card.chart { InsightTrendLegend() }
            }
        }
        .padding(EnsembleDesign.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            EnsembleDesign.Color.statsCardSurface,
            in: RoundedRectangle(cornerRadius: EnsembleDesign.Radius.card, style: .continuous)
        )
        .contentShape(Rectangle())
    }
}

// MARK: - Detail

/// One card at full size, in one order: the number when it adds to the sentence, the sentence, one chart, then what
/// made the number up. The breakdown is loaded when the page opens, so the card list stays as quick as it was.
struct InsightDetailView: View {
    private struct LoadID: Equatable {
        let revision: Int
        let card: InsightCard?
        let orbitArtistID: String?
        let attempt: Int
    }

    let kind: InsightKind
    let viewModel: StatsViewModel
    let nowPlayingVM: NowPlayingViewModel

    @State private var breakdown: InsightBreakdown?
    @State private var breakdownFailed = false
    /// Bumped by Try Again, to load the breakdown once more.
    @State private var attempt = 0
    @State private var artwork: OrbitArtwork?
    /// The orbit artist the user tapped into the middle; nil keeps the period's top artist there.
    @State private var centreID: String?
    /// The group (a kind of device, genre, decade or source) whose artists the list shows; nil is the largest.
    @State private var selectedGroup: String?
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 56

    /// Cards whose bars share the listening out between groups. Their number only counts the groups, so it goes in
    /// the note under the bars, and the bars choose which group's artists the list below shows.
    private static let groupKinds: Set<InsightKind> = [.devices, .genres, .decades, .sources]

    private var baseCard: InsightCard? { viewModel.insights.first { $0.kind == kind } }
    private var card: InsightCard? { centreID.flatMap { id in baseCard?.recentred(on: id) } ?? baseCard }

    /// The artist whose songs the orbit's list shows: the one tapped, else the top one.
    private var orbitArtistID: String? {
        guard kind == .artistOrbit else { return nil }
        if let centreID { return centreID }
        if case let .orbit(shares)? = baseCard?.chart { return shares.first?.entryID }
        return nil
    }

    private var groupShares: [InsightShare]? {
        guard Self.groupKinds.contains(kind), case let .shares(_, shares)? = card?.chart else { return nil }
        return shares
    }

    /// The group the list shows: the one picked, else the largest (the one the sentence names).
    private var shownGroup: String? {
        guard let shares = groupShares else { return nil }
        if let selectedGroup, shares.contains(where: { $0.label == selectedGroup }) { return selectedGroup }
        return shares.max { $0.fraction < $1.fraction }?.label
    }

    private var groupSelection: Binding<String?> {
        Binding(get: { shownGroup }, set: { selectedGroup = $0 })
    }

    /// Cards that list their contents themselves have no breakdown to wait for.
    private var loadsBreakdown: Bool { ![.milestones, .playlists, .deepCuts, .charts].contains(kind) }

    /// The large number, unless it only counts the groups or the sentence already says it.
    private func showsNumber(_ card: InsightCard) -> Bool {
        !Self.groupKinds.contains(kind) && !StatsFormat.mentions(card.number, in: card.headline)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.lg) {
                if let card {
                    let showsNumber = showsNumber(card)
                    if showsNumber {
                        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                            Text(card.number)
                                .font(.system(size: numberSize, weight: .bold, design: .rounded))
                                .foregroundColor(EnsembleDesign.Color.accent)
                                .accessibilityIdentifier(StatsIdentifiers.insightDetailNumber)
                            Text(card.numberCaption)
                                .font(EnsembleDesign.Typography.stateMessage)
                                .foregroundColor(EnsembleDesign.Color.secondaryText)
                        }
                    }
                    // The one headline: under the number when there is one, otherwise leading the page.
                    InsightHeadline(
                        card: card,
                        font: showsNumber ? EnsembleDesign.Typography.detailSubtitle.weight(.semibold) : .title2.weight(.bold)
                    )
                    InsightChart(
                        data: card.chart, isCompact: false, orbitArtwork: artwork,
                        onSelectOrbitArtist: kind == .artistOrbit ? { centreID = $0 } : nil,
                        shareSelection: groupShares == nil ? nil : groupSelection
                    )
                    .frame(height: card.chart.isShares ? nil : kind == .artistOrbit ? 360 : 260)
                    .accessibilityIdentifier(StatsIdentifiers.insightDetailChart)
                    if centreID != nil, case let .orbit(shares)? = baseCard?.chart, let top = shares.first {
                        Button("Back to \(top.label)") { centreID = nil }
                            .font(EnsembleDesign.Typography.chipLabel)
                            .accessibilityIdentifier(StatsIdentifiers.orbitReset)
                    }
                    if case .trend = card.chart { InsightTrendLegend() }
                    if let note = barsNote(card) {
                        Text(note)
                            .font(EnsembleDesign.Typography.cardMetadata)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                    breakdownSection(card)
                    VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
                        ForEach(card.facts.filter { !($0.contains("streak") && kind == .listeningTime) }, id: \.self) { fact in
                            Text(fact)
                                .font(EnsembleDesign.Typography.stateMessage)
                                .foregroundColor(EnsembleDesign.Color.secondaryText)
                        }
                    }
                } else {
                    StatsLoadStateView(
                        phase: viewModel.snapshot == nil ? viewModel.unloadedPhase : viewModel.insightsPhase,
                        failedTitle: "Couldn't Load Insights",
                        emptyTitle: "No Data for This Range",
                        emptyMessage: "Try another range.",
                        emptyIdentifier: StatsIdentifiers.insightsEmpty,
                        isCompact: true
                    ) {
                        Task { await viewModel.reload(includingInsights: true) }
                    }
                }
            }
            .padding([.horizontal, .top])
        }
        .statsPeriodBar(viewModel, indicatesSourceFilter: true)
        .navigationTitle(kind.label)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .accessibilityIdentifier(StatsIdentifiers.insightDetail)
        .task(id: LoadID(revision: viewModel.revision, card: card, orbitArtistID: orbitArtistID, attempt: attempt)) {
            await load()
        }
        // A new load (another period or source) puts the orbit's own top artist back in the middle, and the largest group
        // back in the list.
        .onChange(of: viewModel.revision) {
            centreID = nil
            selectedGroup = nil
        }
        // Another artist in the middle: the songs listed were the last one's, so they go until the new ones arrive.
        .onChange(of: orbitArtistID) { breakdown = nil }
    }

    /// Under share bars: how many groups there are, and that the bars show only the largest when they do.
    private func barsNote(_ card: InsightCard) -> String? {
        // The Sources number is the largest share, not a count of sources.
        guard kind != .sources, case let .shares(_, shares) = card.chart, let total = Int(card.number.filter(\.isNumber)) else { return nil }
        if Self.groupKinds.contains(kind) {
            return total > shares.count
                ? "The bars show the top \(shares.count) of \(card.number) \(card.numberCaption)."
                : "\(card.number) \(card.numberCaption) in all."
        }
        guard total > shares.count, ![.mostSkipped, .topAlbum, .deepCuts, .charts].contains(kind) else { return nil }
        return "The bars show the top \(shares.count) of \(total)."
    }

    @ViewBuilder
    private func breakdownSection(_ card: InsightCard) -> some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.lg) {
            if let calendar = breakdown?.calendar {
                InsightCalendarView(calendar: calendar)
            }
            // The orbit's own rows only repeat its circles; below it go the centre artist's songs. A card with groups
            // lists the chosen group only.
            let all = kind == .artistOrbit ? (breakdown?.rows ?? []) : card.rows.isEmpty ? (breakdown?.rows ?? []) : card.rows
            let rows = shownGroup.map { group in all.filter { $0.group == group } } ?? all
            if !rows.isEmpty {
                InsightRowsList(rows: rows, openPlaylists: true, artwork: artwork, nowPlayingVM: nowPlayingVM)
            } else if loadsBreakdown, breakdown == nil {
                if breakdownFailed {
                    StatsLoadStateView(phase: .failed, failedTitle: "Couldn't Load the Details", isCompact: true) { attempt += 1 }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, EnsembleDesign.Spacing.lg)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(StatsIdentifiers.insightBreakdown)
    }

    /// The breakdown, then the library rows behind every entry the page names, for artwork and taps. A failure leaves
    /// no breakdown and offers Try Again; the one from before is not kept, since it described another period.
    private func load() async {
        breakdownFailed = false
        let loaded: InsightBreakdown?
        do {
            loaded = loadsBreakdown ? try await viewModel.breakdown(for: kind, artistID: orbitArtistID) : nil
        } catch {
            if !Task.isCancelled {
                breakdown = nil
                breakdownFailed = true
            }
            return
        }
        guard !Task.isCancelled else { return }
        breakdown = loaded
        let resolved = await OrbitArtwork.resolve(for: card, extra: loaded?.entries ?? [], viewModel: viewModel)
        if !Task.isCancelled { artwork = resolved }
    }
}

extension OrbitArtwork {
    /// The library rows behind the artists and entries a card names (its orbit, its rows and `extra`).
    @MainActor
    static func resolve(for card: InsightCard?, extra: [StatsEntry] = [], viewModel: StatsViewModel) async -> OrbitArtwork {
        var wanted = Set((card?.rows ?? []).compactMap(\.entryID))
        if case let .orbit(shares)? = card?.chart { wanted.formUnion(shares.compactMap(\.entryID)) }
        let ranked = [StatsEntry.Kind.artist, .song, .album].flatMap { viewModel.ranked($0, by: .minutes) }
        var entries: [String: StatsEntry] = [:]
        for entry in ranked where wanted.contains(entry.id) { entries[entry.id] = entry }
        for entry in (card?.entries ?? []) + extra { entries[entry.id] = entry }
        let items = await viewModel.libraryItems(for: Array(entries.values), key: "")
        return OrbitArtwork(entries: entries, items: items)
    }
}

/// What the dashed and solid lines on the Listening Time chart are.
struct InsightTrendLegend: View {
    var body: some View {
        HStack(spacing: EnsembleDesign.Spacing.lg) {
            item(Color.secondary, dash: [4, 3], "Earlier average")
            item(EnsembleDesign.Color.accent, dash: [], "Recent average")
        }
        .font(EnsembleDesign.Typography.cardMetadata)
        .foregroundColor(EnsembleDesign.Color.secondaryText)
        .accessibilityHidden(true)
    }

    private func item(_ color: Color, dash: [CGFloat], _ title: String) -> some View {
        HStack(spacing: EnsembleDesign.Spacing.xs) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 1))
                path.addLine(to: CGPoint(x: 18, y: 1))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 2, dash: dash))
            .frame(width: 18, height: 2)
            Text(title)
        }
    }
}

// MARK: - Rows

/// A card's list of facts: artwork where the row stands for an artist, album or song, a title and
/// subtitle, and the value trailing. A row opens its artist, album or playlist, or plays its song.
struct InsightRowsList: View {
    let rows: [InsightRow]
    let openPlaylists: Bool
    var artwork: OrbitArtwork?
    var nowPlayingVM: NowPlayingViewModel?
    @Environment(NavigationCoordinator.self) private var navigationCoordinator

    private static let artworkSize: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if let section = row.section {
                    EnsembleContentSectionHeader(section)
                        .padding(.top, index == 0 ? 0 : EnsembleDesign.Spacing.md)
                }
                if openPlaylists, let playlist = row.playlist {
                    navigationCoordinator.routeLink(to: .playlist(id: playlist.id, sourceKey: playlist.sourceCompositeKey)) {
                        label(row, opensPage: true)
                    }
                    .buttonStyle(.plain)
                } else if openPlaylists, let action = action(for: row) {
                    switch action {
                    case .open(let destination):
                        navigationCoordinator.routeLink(to: destination) { label(row, opensPage: true) }
                            .buttonStyle(.plain)
                    case .play(let track):
                        Button { nowPlayingVM?.play(tracks: [track]) } label: { label(row, opensPage: false) }
                            .buttonStyle(.plain)
                    }
                } else {
                    label(row, opensPage: false)
                }
            }
        }
    }

    private enum RowAction {
        case open(NavigationCoordinator.Destination)
        case play(Track)
    }

    private func action(for row: InsightRow) -> RowAction? {
        guard let id = row.entryID, let entry = artwork?.entries[id] else { return nil }
        let items = artwork?.items
        switch entry.kind {
        case .artist: return items?.artists[id].map { .open(.artistDetail($0)) }
        case .album: return items?.tracks[id].flatMap(NavigationCoordinator.Destination.albumPage(of:)).map { .open($0) }
        case .song: return items?.tracks[id].map { .play($0) }
        }
    }

    @ViewBuilder
    private func thumbnail(_ row: InsightRow) -> some View {
        if let id = row.entryID {
            Group {
                if let entry = artwork?.entries[id], let items = artwork?.items {
                    StatsEntryArtwork(kind: entry.kind.rankingKind, entry: entry, items: items, size: .tiny, dimension: Self.artworkSize)
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(EnsembleDesign.Color.placeholderArtwork)
                }
            }
            .frame(width: Self.artworkSize, height: Self.artworkSize)
        }
    }

    private func label(_ row: InsightRow, opensPage: Bool) -> some View {
        HStack(alignment: .center, spacing: EnsembleDesign.Spacing.md) {
            thumbnail(row)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(EnsembleDesign.Typography.rowPrimary)
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                    .lineLimit(1)
                if let subtitle = row.subtitle {
                    Text(subtitle)
                        .font(EnsembleDesign.Typography.rowSecondary)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: EnsembleDesign.Spacing.sm)
            Text(row.detail)
                .font(EnsembleDesign.Typography.cardSubtitle)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
                .multilineTextAlignment(.trailing)
            if opensPage {
                Image(systemName: EnsembleDesign.Icon.chevronRight)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private extension StatsEntry.Kind {
    var rankingKind: StatsRankingKind {
        switch self {
        case .song: return .songs
        case .artist: return .artists
        case .album: return .albums
        }
    }
}

// MARK: - Calendar

/// The days of the period as a grid of weeks by weekdays, a cell's colour deepening with the minutes
/// heard that day, under the current and longest streaks. Long spans scroll sideways, ending on today.
struct InsightCalendarView: View {
    let calendar: InsightCalendar

    private static let cell: CGFloat = 14
    private static let gap: CGFloat = 3

    private var gridCalendar: Calendar {
        var gridCalendar = Calendar.current
        gridCalendar.firstWeekday = calendar.firstWeekday
        return gridCalendar
    }

    /// The start of each week the span touches.
    private var weeks: [Date] {
        let gridCalendar = gridCalendar
        guard var week = gridCalendar.dateInterval(of: .weekOfYear, for: calendar.span.start)?.start else { return [] }
        var starts: [Date] = []
        while week < calendar.span.end {
            starts.append(week)
            guard let next = gridCalendar.date(byAdding: .weekOfYear, value: 1, to: week) else { break }
            week = next
        }
        return starts
    }

    var body: some View {
        let gridCalendar = gridCalendar
        let peak = max(calendar.minutes.values.max() ?? 1, 1)
        let monthLabels = monthLabels
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.md) {
            Text(streakLine)
                .font(EnsembleDesign.Typography.cardTitle)
                .foregroundColor(EnsembleDesign.Color.primaryText)
            HStack(alignment: .top, spacing: Self.gap) {
                // Weekday letters stay put at the leading edge while the weeks scroll.
                VStack(spacing: Self.gap) {
                    // A fixed width: a bare clear colour would take half the row.
                    Color.clear.frame(width: Self.cell, height: Self.cell)
                    ForEach(0..<7, id: \.self) { offset in
                        Text(gridCalendar.veryShortWeekdaySymbols[(gridCalendar.firstWeekday - 1 + offset) % 7])
                            .accessibilityHidden(true)
                            .font(EnsembleDesign.Typography.cardMetadata)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                            .frame(width: Self.cell, height: Self.cell)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: Self.gap) {
                            ForEach(Array(weeks.enumerated()), id: \.element) { index, week in
                                VStack(spacing: Self.gap) {
                                    Text(monthLabels[index])
                                        .accessibilityHidden(true)
                                        .font(EnsembleDesign.Typography.cardMetadata)
                                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                                        .lineLimit(1)
                                        .fixedSize()
                                        .frame(width: Self.cell, height: Self.cell, alignment: .leading)
                                    ForEach(0..<7, id: \.self) { offset in
                                        cell(on: gridCalendar.date(byAdding: .day, value: offset, to: week), peak: peak)
                                    }
                                }
                            }
                        }
                        // Room for a month label that starts in the last column.
                        .padding(.trailing, Self.cell * 2)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                // Opens on the most recent weeks.
                .defaultScrollAnchor(.trailing)
            }
            if let note = calendar.note {
                Text(note)
                    .font(EnsembleDesign.Typography.cardMetadata)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The summary, then each day with its minutes.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Listening calendar. \(streakLine). Listened on \(calendar.minutes.count) days.")
        .accessibilityIdentifier(StatsIdentifiers.insightCalendar)
    }

    /// The month's name over the first week that holds its 1st (and over the first column), skipping a
    /// label that would run into the one before it.
    private var monthLabels: [String] {
        let gridCalendar = gridCalendar
        var lastLabelled = -3
        return weeks.enumerated().map { index, week in
            let firstOfMonth = (0..<7).compactMap { gridCalendar.date(byAdding: .day, value: $0, to: week) }
                .first { gridCalendar.component(.day, from: $0) == 1 }
            guard let day = index == 0 ? week : firstOfMonth, index - lastLabelled >= 3 else { return "" }
            lastLabelled = index
            return day.formatted(Date.FormatStyle(calendar: gridCalendar).month(.abbreviated))
        }
    }

    private func days(_ count: Int) -> String { count == 1 ? "1 day" : "\(count.formatted()) days" }

    /// The heading above the grid: the streak still going, and the longest in the period.
    private var streakLine: String {
        calendar.currentStreak > 0
            ? "Current streak \(days(calendar.currentStreak)) · longest \(days(calendar.longestStreak))"
            : "Longest streak \(days(calendar.longestStreak)) · no current streak"
    }

    @ViewBuilder
    private func cell(on day: Date?, peak: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        if let day, day >= calendar.span.start, day < calendar.span.end {
            let minutes = calendar.minutes[Calendar.current.startOfDay(for: day)] ?? 0
            shape
                .fill(minutes > 0
                      ? EnsembleDesign.Color.accent.opacity(0.2 + 0.8 * min(minutes / peak, 1))
                      : EnsembleDesign.Color.secondaryText.opacity(0.12))
                .frame(width: Self.cell, height: Self.cell)
                .accessibilityElement()
                .accessibilityLabel(StatsFormat.barName(day, unit: .day))
                .accessibilityValue(InsightChart.spokenMinutes(minutes))
        } else {
            Color.clear.frame(width: Self.cell, height: Self.cell)
                .accessibilityHidden(true)
        }
    }
}

/// Share rows size themselves; an orbit is a square as wide as the card (up to 300 pt); the rest take a set height.
private struct CompactChartSize: ViewModifier {
    let chart: InsightChartData
    let isCompact: Bool

    func body(content: Content) -> some View {
        if chart.isShares {
            content
        } else if isCompact, case .orbit = chart {
            content.aspectRatio(1, contentMode: .fit).frame(maxWidth: .infinity, maxHeight: 300)
        } else {
            content.frame(height: isCompact ? chart.compactHeight : 240)
        }
    }
}

private extension InsightChartData {
    /// The height of a compact card's chart: the clock needs room for seven weekday rows, the orbit for rings.
    var compactHeight: CGFloat {
        switch self {
        case .clock: return 150
        default: return 96
        }
    }

    /// Share rows size themselves from their row count instead of filling a fixed frame.
    var isShares: Bool {
        if case .shares = self { return true }
        return false
    }
}

/// Share rows drawn the same way on every card: the name and percentage on one line, a bar of one
/// fixed thickness under it. Height follows the row count, so nothing is squeezed or overlaps.
struct InsightShareRows: View {
    let shares: [InsightShare]
    let limit: Int?
    /// Makes each row a button that picks its group; the picked row is marked.
    var selection: Binding<String?>?

    /// All rows, or the `limit` largest by share, kept in their own order (decades stay chronological).
    private var shown: [InsightShare] {
        guard let limit else { return shares }
        let keep = Set(shares.sorted { $0.fraction > $1.fraction }.prefix(limit).map(\.id))
        let kept = shares.filter { keep.contains($0.id) }
        // A bar that rounds to 0% says nothing; leave it off a compact card unless nothing else would show.
        let visible = kept.filter { Int(($0.fraction * 100).rounded()) > 0 }
        return visible.isEmpty ? kept : visible
    }

    private static let barHeight: CGFloat = 8
    private static let minimumBarWidth: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.md) {
            ForEach(shown) { share in
                if let selection {
                    let isSelected = selection.wrappedValue == share.label
                    Button { selection.wrappedValue = share.label } label: {
                        row(share, isSelected: isSelected)
                            .padding(.vertical, EnsembleDesign.Spacing.xs)
                            .padding(.horizontal, EnsembleDesign.Spacing.sm)
                            .background(
                                EnsembleDesign.Color.accent.opacity(isSelected ? 0.12 : 0),
                                in: RoundedRectangle(cornerRadius: EnsembleDesign.Spacing.sm, style: .continuous)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, -EnsembleDesign.Spacing.sm)
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    .accessibilityHint("Shows its artists below")
                } else {
                    row(share, isSelected: false)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ share: InsightShare, isSelected: Bool) -> some View {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: EnsembleDesign.Spacing.sm) {
                        Text(share.label)
                            .font(EnsembleDesign.Typography.rowSecondary.weight(isSelected ? .semibold : .regular))
                            .foregroundColor(EnsembleDesign.Color.primaryText)
                            .lineLimit(1)
                        Spacer(minLength: EnsembleDesign.Spacing.sm)
                        Text(StatsFormat.percent(share.fraction))
                            .font(EnsembleDesign.Typography.cardMetadata.monospacedDigit())
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                    Capsule()
                        .fill(EnsembleDesign.Color.accent.opacity(0.15))
                        .frame(height: Self.barHeight)
                        .overlay(alignment: .leading) {
                            GeometryReader { proxy in
                                Capsule()
                                    .fill(EnsembleDesign.Color.accent)
                                    .frame(width: max(proxy.size.width * min(max(share.fraction, 0), 1), Self.minimumBarWidth))
                            }
                        }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(share.label), \(StatsFormat.spokenPercent(share.fraction))")
    }
}

/// The one chart view every card uses; the card's data picks the form.
struct InsightChart: View {
    let data: InsightChartData
    let isCompact: Bool
    var orbitArtwork: OrbitArtwork?
    /// Makes an Artist Orbit's ring circles tappable.
    var onSelectOrbitArtist: ((String) -> Void)?
    /// Makes share rows pick a group.
    var shareSelection: Binding<String?>?
    /// The bar the reader is touching on a full-size chart, whose minutes it then shows.
    @State private var selectedDate: Date?

    var body: some View {
        switch data {
        case let .trend(points, split, earlier, recent, unit):
            trend(points, split: split, earlier: earlier, recent: recent, unit: unit)
        case let .series(points, unit, valueName):
            Chart {
                ForEach(points) { point in
                    BarMark(x: .value("Period", point.date, unit: unit), y: .value(valueName, point.value))
                        .foregroundStyle(EnsembleDesign.Color.accent.opacity(point.isPartial ? 0.4 : 1))
                        .cornerRadius(2)
                        .accessibilityLabel(StatsFormat.barName(point.date, unit: unit))
                        .accessibilityValue(Self.spokenValue(point, unit: valueName))
                }
                selectionMark(points, unit: unit, valueName: valueName)
            }
            .chartYAxis(isCompact ? .hidden : .automatic)
            .modifier(BarSelection(isOn: !isCompact, selection: $selectedDate))
        case let .clock(minutes, firstWeekday):
            clock(minutes, firstWeekday: firstWeekday)
        case let .cumulative(points, marks):
            Chart {
                ForEach(points) { point in
                    LineMark(x: .value("Day", point.date), y: .value("Minutes", point.value))
                        .foregroundStyle(EnsembleDesign.Color.accent)
                        .interpolationMethod(.stepEnd)
                }
                ForEach(marks) { mark in
                    PointMark(x: .value("Day", mark.date), y: .value("Minutes", mark.value))
                        .foregroundStyle(EnsembleDesign.Color.accent)
                        .symbolSize(isCompact ? 30 : 90)
                }
            }
            .chartYAxis(isCompact ? .hidden : .automatic)
        case let .orbit(shares):
            ArtistOrbitView(shares: shares, artwork: orbitArtwork, isCompact: isCompact, onSelect: onSelectOrbitArtist)
        case let .shares(_, shares):
            InsightShareRows(shares: shares, limit: isCompact ? 5 : nil, selection: shareSelection)
        }
    }

    private func trend(_ points: [InsightPoint], split: Int, earlier: Double, recent: Double, unit: Calendar.Component) -> some View {
        let calendar = Calendar.current
        func end(of index: Int) -> Date {
            calendar.date(byAdding: unit, value: 1, to: points[index].date) ?? points[index].date
        }
        // The averages cover finished bars only; the one still filling stands after the recent line.
        let lastAveraged = points.lastIndex { !$0.isPartial } ?? points.count - 1
        return Chart {
            ForEach(points) { point in
                BarMark(x: .value("Period", point.date, unit: unit), y: .value("Minutes", point.value))
                    .foregroundStyle(EnsembleDesign.Color.accent.opacity(point.isPartial ? 0.2 : 0.45))
                    .cornerRadius(2)
                    .accessibilityLabel(StatsFormat.barName(point.date, unit: unit))
                    .accessibilityValue(Self.spokenValue(point, unit: "Minutes"))
            }
            selectionMark(points, unit: unit, valueName: "Minutes")
            if split > 0, split <= lastAveraged {
                RuleMark(xStart: .value("Start", points[0].date), xEnd: .value("End", end(of: split - 1)), y: .value("Earlier average", earlier))
                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 3]))
                RuleMark(xStart: .value("Start", points[split].date), xEnd: .value("End", end(of: lastAveraged)), y: .value("Recent average", recent))
                    .foregroundStyle(EnsembleDesign.Color.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
        }
        .chartYAxis(isCompact ? .hidden : .automatic)
        .modifier(BarSelection(isOn: !isCompact, selection: $selectedDate))
    }

    /// A rule over the touched bar with its period and value, in place of a list repeating every bar.
    @ChartContentBuilder
    private func selectionMark(_ points: [InsightPoint], unit: Calendar.Component, valueName: String) -> some ChartContent {
        if let selectedDate, let point = points.last(where: { $0.date <= selectedDate }) {
            RuleMark(x: .value("Period", point.date, unit: unit))
                .foregroundStyle(EnsembleDesign.Color.secondaryText.opacity(0.35))
                .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                    VStack(spacing: 2) {
                        Text(StatsFormat.barName(point.date, unit: unit))
                            .font(EnsembleDesign.Typography.cardMetadata)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                        Text(Self.spokenValue(point, unit: valueName))
                            .font(EnsembleDesign.Typography.cardSubtitle.weight(.semibold))
                    }
                    .padding(EnsembleDesign.Spacing.xs)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: EnsembleDesign.Spacing.sm, style: .continuous))
                }
                .accessibilityHidden(true)
        }
    }

    /// "12 minutes", or "12 minutes so far" for the bar still filling.
    private static func spokenValue(_ point: InsightPoint, unit: String) -> String {
        let count = Int(point.value.rounded())
        let plural = unit.lowercased()
        let value = "\(count.formatted()) \(count == 1 ? String(plural.dropLast()) : plural)"
        return point.isPartial ? "\(value) so far" : value
    }

    /// "12 minutes", "no listening".
    static func spokenMinutes(_ minutes: Double) -> String {
        let count = Int(minutes.rounded())
        guard minutes > 0 else { return "no listening" }
        return count == 0 ? "less than a minute" : StatsFormat.counted(count, "minute", "minutes")
    }

    /// Weekday rows by hour columns, darker where more was heard.
    private func clock(_ minutes: [Double], firstWeekday: Int) -> some View {
        let symbols = Calendar.current.veryShortWeekdaySymbols
        let weekdays = (0..<7).map { (firstWeekday - 1 + $0) % 7 }
        let peak = max(minutes.max() ?? 1, 1)
        return Chart {
            ForEach(Array(weekdays.enumerated()), id: \.element) { row, weekday in
                ForEach(0..<24, id: \.self) { hour in
                    // Explicit bounds: `.ratio` sizes only against a categorical axis, so on these numeric
                    // scales it left every cell zero-sized.
                    RectangleMark(
                        xStart: .value("Hour start", Double(hour) - 0.46),
                        xEnd: .value("Hour end", Double(hour) + 0.46),
                        yStart: .value("Day start", Double(6 - row) - 0.45), // the first weekday on top
                        yEnd: .value("Day end", Double(6 - row) + 0.45)
                    )
                    .foregroundStyle(EnsembleDesign.Color.accent.opacity(0.08 + 0.92 * minutes[weekday * 24 + hour] / peak))
                    .accessibilityLabel("\(Calendar.current.weekdaySymbols[weekday]), \(StatsService.hourName(hour))")
                    .accessibilityValue(Self.spokenMinutes(minutes[weekday * 24 + hour]))
                }
            }
        }
        .chartXScale(domain: -0.5...23.5)
        .chartYScale(domain: -0.5...6.5)
        .chartXAxis {
            AxisMarks(values: [0, 6, 12, 18]) { value in
                AxisValueLabel {
                    if let hour = value.as(Int.self) { Text(StatsService.hourName(hour)) }
                }
            }
        }
        .chartYAxis {
            // Weekday letters on the leading edge, as on the days-listened calendar.
            AxisMarks(position: .leading, values: Array(0..<7)) { value in
                AxisValueLabel {
                    if let y = value.as(Int.self), (0..<7).contains(y) { Text(symbols[weekdays[6 - y]]) }
                }
            }
        }
    }
}

/// Touching or dragging over a full-size bar chart picks the bar under the finger; the chart shows its value.
private struct BarSelection: ViewModifier {
    let isOn: Bool
    @Binding var selection: Date?

    func body(content: Content) -> some View {
        if isOn {
            content.chartXSelection(value: $selection)
        } else {
            content
        }
    }
}

// MARK: - Editing

private struct InsightsEditSheet: View {
    @Environment(DependencyContainer.self) private var deps
    @Environment(\.dismiss) private var dismiss

    private var layout: InsightsLayout { deps.settingsManager.insightsLayout }

    var body: some View {
        NavigationStack {
            ReorderList(layout.fullOrder, onMove: moveCards) { kind in
                ReorderRow(title: kind.label) {
                    Toggle(kind.label, isOn: visibility(kind))
                        .labelsHidden()
                        #if os(macOS)
                    .toggleStyle(.switch)
                        #endif
                        .accessibilityIdentifier(StatsIdentifiers.insightVisibility(kind))
                }
            }
            .navigationTitle("Edit Cards")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 480)
        #endif
    }

    private func moveCards(from source: IndexSet, to destination: Int) {
        var order = layout.fullOrder
        order.move(fromOffsets: source, toOffset: destination)
        deps.settingsManager.insightsLayout.order = order
    }

    private func visibility(_ kind: InsightKind) -> Binding<Bool> {
        Binding(
            get: { !layout.hidden.contains(kind) },
            set: { isShown in
                if isShown {
                    deps.settingsManager.insightsLayout.hidden.remove(kind)
                } else {
                    deps.settingsManager.insightsLayout.hidden.insert(kind)
                }
            }
        )
    }
}
