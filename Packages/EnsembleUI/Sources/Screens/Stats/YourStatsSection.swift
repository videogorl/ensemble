import Charts
import EnsembleDesignTokens
import EnsembleCore
import EnsemblePersistence
import SwiftUI

/// Home's "Your Stats": a card each for this week, this month and this year (the year first in December), with
struct YourStatsSection: View {
    /// The Stats screen's model, moved to a card's range when that card opens it.
    let stats: StatsViewModel?
    @Environment(DependencyContainer.self) private var deps
    /// One model per range, so each card loads, filters and reloads exactly as Stats does for that range.
    @State private var models: [StatsRange: StatsViewModel] = [:]
    @State private var summaries: [StatsRange: YourStatsCardSummary]
    @State private var summarySources: Set<String>
    @State private var hasLoadedBefore: Bool
    /// Narrowest a card gets before the section pages; grows with Dynamic Type.
    @ScaledMetric(relativeTo: .title) private var minimumCardWidth: CGFloat = 300

    init(stats: StatsViewModel?) {
        self.stats = stats
        let cached = YourStatsCardCache.contents
        _summaries = State(
            initialValue: Dictionary(uniqueKeysWithValues: (cached?.summaries ?? []).map { ($0.range, $0) }))
        _summarySources = State(initialValue: cached?.sources ?? [])
        _hasLoadedBefore = State(initialValue: cached != nil)
    }

    private var ranges: [StatsRange] { deps.statsService.feedRanges() }

    private var hasFinishedLoading: Bool {
        models.count == ranges.count && models.values.allSatisfy { $0.phase != .loading }
    }

    private var currentSummaries: [StatsRange: YourStatsCardSummary] {
        deps.statsSourcesAreCurrent(summarySources) ? summaries : [:]
    }

    private var showsSection: Bool {
        !currentSummaries.isEmpty
            || models.values.contains { $0.snapshot?.isEmpty == false }
            || (!hasLoadedBefore && !hasFinishedLoading)
    }

    var body: some View {
        Group {
            if showsSection {
                section
            } else {
                // An empty Group has no view for `.task` to run on, so the cards would never load.
                // This placeholder takes no room: the padding cancels Home's section spacing.
                Color.clear
                    .frame(height: 0)
                    .padding(.bottom, -EnsembleScaffold.Discovery.sectionSpacing)
                    .accessibilityHidden(true)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: showsSection)
        .task {
            if models.isEmpty {
                models = Dictionary(uniqueKeysWithValues: ranges.map { range in
                    (range, StatsViewModel(
                        service: deps.statsService,
                        libraryRepository: deps.libraryRepository,
                        hiddenMediaStore: deps.hiddenMediaStore,
                        connectedSources: { deps.statsSourceKeys() },
                        range: range
                    ))
                })
            }
            await reloadAll(force: false)
        }
        .onChange(of: deps.hiddenMediaStore.snapshot) {
            Task { await reloadAll(force: true) }
        }
        .onChange(of: deps.statsSourceKeys()) {
            Task { await reloadAll(force: false) }
        }
        // Listens arrive while Home is on screen (a history import, a finished song), so the cards
        // cannot rely on appearing again to pick them up.
        .onReceive(
            NotificationCenter.default.publisher(for: .listeningHistoryDidChange)
                .debounce(for: .seconds(1), scheduler: RunLoop.main)
        ) { _ in
            Task { await reloadAll(force: false) }
        }
        .onChange(of: summaries) { saveSummaries() }
    }

    /// Loads the cards one after another in Feed order, so the first one on screen is ready first.
    private func reloadAll(force: Bool) async {
        for range in ranges {
            guard let model = models[range] else { continue }
            if force { await model.reload() } else { await model.reloadIfNeeded() }
        }
        if !hasLoadedBefore, models.values.allSatisfy({ $0.phase == .loaded }) {
            saveSummaries()
            hasLoadedBefore = true
        }
    }

    private func record(_ summary: YourStatsCardSummary?, for range: StatsRange) {
        if !deps.statsSourcesAreCurrent(summarySources) {
            summaries = [:]
            summarySources = []
        }
        summaries[range] = summary
        summarySources.formUnion(deps.statsSourceKeys())
    }

    private func saveSummaries() {
        YourStatsCardCache.save(.init(sources: summarySources, summaries: Array(summaries.values)))
    }

    private var section: some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            EnsembleContentSectionHeader("Your Stats")
                .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: EnsembleScaffold.Discovery.gridSpacing) {
                    ForEach(ranges) { range in
                        YourStatsCard(
                            range: range,
                            model: models[range],
                            cached: currentSummaries[range],
                            stats: stats,
                            report: { record($0, for: range) }
                        )
                        .containerRelativeFrame(.horizontal) { width, _ in cardWidth(in: width) }
                    }
                }
                // Every card as tall as the tallest, whichever lines each one has.
                .fixedSize(horizontal: false, vertical: true)
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, EnsembleDesign.Spacing.lg, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }

    /// All three side by side when they fit; otherwise as many as fit, leaving the next card's edge in view.
    private func cardWidth(in width: CGFloat) -> CGFloat {
        let spacing = EnsembleScaffold.Discovery.gridSpacing
        let count = ranges.count
        let fitting = min(count, max(1, Int((width + spacing) / (minimumCardWidth + spacing))))
        guard fitting < count else { return (width - spacing * CGFloat(count - 1)) / CGFloat(count) }
        return (width - EnsembleDesign.Spacing.xxxl - spacing * CGFloat(fitting)) / CGFloat(fitting)
    }
}

private struct YourStatsCard: View {
    let range: StatsRange
    let model: StatsViewModel?
    let cached: YourStatsCardSummary?
    let stats: StatsViewModel?
    let report: (YourStatsCardSummary?) -> Void
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @State private var topArtist: String?

    init(
        range: StatsRange,
        model: StatsViewModel?,
        cached: YourStatsCardSummary?,
        stats: StatsViewModel?,
        report: @escaping (YourStatsCardSummary?) -> Void
    ) {
        self.range = range
        self.model = model
        self.cached = cached
        self.stats = stats
        self.report = report
        _topArtist = State(initialValue: cached?.topArtist)
    }

    private var summary: YourStatsCardSummary? {
        guard let snapshot = model?.snapshot else { return model?.phase == .loaded ? nil : cached }
        return snapshot.isEmpty ? nil : YourStatsCardSummary(snapshot: snapshot, topArtist: topArtist)
    }

    var body: some View {
        Button {
            Task { await stats?.show(StatsPeriod(range: range)) }
            navigationCoordinator.route(to: .view(.stats))
        } label: {
            content
                .padding(EnsembleDesign.Spacing.lg)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(
                    EnsembleDesign.Color.statsCardSurface,
                    in: RoundedRectangle(cornerRadius: EnsembleDesign.Radius.card, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(StatsIdentifiers.yourStatsCard(range))
        .animation(.easeInOut(duration: 0.3), value: summary)
        .onChange(of: summary) {
            if summary != nil || model?.snapshot != nil || model?.phase == .loaded { report(summary) }
        }
        .task(id: model?.revision) {
            guard let model, let snapshot = model.snapshot, !snapshot.isEmpty else { return }
            let artists = Array(model.ranked(.artist, by: .minutes).prefix(20))
            let resolved = await model.libraryItems(for: artists, key: "")
            if !Task.isCancelled { topArtist = resolved.visible(artists).first?.title }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let summary {
            card(summary, isPlaceholder: false)
        } else if model?.snapshot == nil, model?.phase != .failed, model?.phase != .loaded {
            card(.placeholder(for: range), isPlaceholder: true)
                .redacted(reason: .placeholder)
        } else {
            // A quiet card, not a missing one, so the three ranges keep their places.
            Text(
                model?.snapshot == nil && model?.phase == .failed
                 ? "Couldn't load"
                    : "No listening \(model.map { StatsFormat.phrase(for: $0.period) } ?? "")"
            )
                .font(EnsembleDesign.Typography.cardSubtitle)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
        }
    }

    private func card(_ summary: YourStatsCardSummary, isPlaceholder: Bool) -> some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
            // Wraps rather than truncates at large text sizes.
            Text(summary.title)
                .font(EnsembleDesign.Typography.cardTitle)
                .foregroundColor(EnsembleDesign.Color.accent)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .bottom, spacing: EnsembleDesign.Spacing.lg) {
                VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                    let minutes = StatsFormat.minuteCount(summary.seconds)
                    Text(
                        "\(Text(minutes.formatted()).font(.title.weight(.bold))) \(Text(minutes == 1 ? "minute" : "minutes").font(.title3.weight(.semibold)))"
                    )
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                    Text(summary.topArtist.map { "Top artist: \($0)" } ?? " ")
                        .font(EnsembleDesign.Typography.cardSubtitle)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1)
                    if let comparison = summary.comparison {
                        StatsTrendLabel(comparison)
                            .font(EnsembleDesign.Typography.cardSubtitle)
                    }
                }
                Spacer(minLength: 0)
                chart(summary, isPlaceholder: isPlaceholder)
            }
        }
    }

    @ViewBuilder
    private func chart(_ summary: YourStatsCardSummary, isPlaceholder: Bool) -> some View {
        if isPlaceholder {
            RoundedRectangle(cornerRadius: EnsembleDesign.Radius.card, style: .continuous)
                .fill(EnsembleDesign.Color.secondaryText.opacity(0.2))
                .frame(width: 110, height: 64)
        } else {
            Chart(summary.bars) { bar in
                BarMark(
                    x: .value("Period", bar.start, unit: summary.range.barUnit),
                    y: .value("Minutes", bar.minutes)
                )
                // The bar still going (today, this month) is drawn lighter, as on Stats.
                .foregroundStyle(EnsembleDesign.Color.accent.opacity(bar.start == summary.inProgressStart ? 0.4 : 1))
                .cornerRadius(2)
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(width: 110, height: 64)
            .accessibilityHidden(true)
        }
    }
}
