import Charts
import EnsembleDesignTokens
import EnsembleCore
import EnsemblePersistence
import SwiftUI

/// Home's "Your Stats": a card each for this week, this month and this year (the year first in December), with
/// the minutes, the change since the period before, the top artist and a bar chart. The cards page sideways where
/// only one fits and sit side by side where all three do. Each opens Stats on its range. Hidden until some range
/// has listening.
struct YourStatsSection: View {
    /// The Stats screen's model, moved to a card's range when that card opens it.
    let stats: StatsViewModel?
    @Environment(DependencyContainer.self) private var deps
    /// One model per range, so each card loads, filters and reloads exactly as Stats does for that range.
    @State private var models: [StatsRange: StatsViewModel] = [:]
    /// Narrowest a card gets before the section pages; grows with Dynamic Type.
    @ScaledMetric(relativeTo: .title) private var minimumCardWidth: CGFloat = 300

    private var ranges: [StatsRange] { deps.statsService.feedRanges() }

    var body: some View {
        Group {
            if models.values.contains(where: { $0.snapshot?.isEmpty == false }) {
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
    }

    /// Loads the cards one after another in Feed order, so the first one on screen is ready first.
    private func reloadAll(force: Bool) async {
        for range in ranges {
            guard let model = models[range] else { continue }
            if force { await model.reload() } else { await model.reloadIfNeeded() }
        }
    }

    private var section: some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            EnsembleContentSectionHeader("Your Stats")
                .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: EnsembleScaffold.Discovery.gridSpacing) {
                    ForEach(ranges) { range in
                        if let model = models[range] {
                            YourStatsCard(model: model, stats: stats)
                                .containerRelativeFrame(.horizontal) { width, _ in cardWidth(in: width) }
                        }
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

/// One range's card: the period's name, the minutes, the change, the top artist and a bar per day or month.
private struct YourStatsCard: View {
    let model: StatsViewModel
    let stats: StatsViewModel?
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @State private var topArtist: StatsEntry?

    private var range: StatsRange { model.period.range }

    var body: some View {
        Button {
            Task { await stats?.show(StatsPeriod(range: range)) }
            navigationCoordinator.route(to: .view(.stats))
        } label: {
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                // Wraps rather than truncates at large text sizes.
                Text(StatsFormat.periodTitle(for: model.snapshot, period: model.period))
                    .font(EnsembleDesign.Typography.cardTitle)
                    .foregroundColor(EnsembleDesign.Color.accent)
                    .fixedSize(horizontal: false, vertical: true)
                content
            }
            .padding(EnsembleDesign.Spacing.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                EnsembleDesign.Color.statsCardSurface,
                in: RoundedRectangle(cornerRadius: EnsembleDesign.Radius.card, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(StatsIdentifiers.yourStatsCard(range))
        .task(id: model.revision) {
            guard model.snapshot != nil else { topArtist = nil; return }
            let artists = Array(model.ranked(.artist, by: .minutes).prefix(20))
            let resolved = await model.libraryItems(for: artists, key: "")
            if !Task.isCancelled { topArtist = resolved.visible(artists).first }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let snapshot = model.snapshot, !snapshot.isEmpty {
            HStack(alignment: .bottom, spacing: EnsembleDesign.Spacing.lg) {
                VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                    let minutes = StatsFormat.minuteCount(snapshot.totalSeconds)
                    Text("\(Text(minutes.formatted()).font(.title.weight(.bold))) \(Text(minutes == 1 ? "minute" : "minutes").font(.title3.weight(.semibold)))")
                        .foregroundColor(EnsembleDesign.Color.primaryText)
                    if let comparison = StatsFormat.comparison(for: snapshot) {
                        StatsTrendLabel(comparison)
                            .font(EnsembleDesign.Typography.cardSubtitle)
                    }
                    if let artist = topArtist {
                        Text("Top artist: \(artist.title)")
                            .font(EnsembleDesign.Typography.cardSubtitle)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                chart(snapshot)
            }
        } else if model.snapshot == nil, model.phase == .loading {
            ProgressView()
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // A quiet card, not a missing one, so the three ranges keep their places.
            Text(model.phase == .failed && model.snapshot == nil
                 ? "Couldn't load"
                 : "No listening \(StatsFormat.phrase(for: model.period))")
                .font(EnsembleDesign.Typography.cardSubtitle)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
        }
    }

    private func chart(_ snapshot: StatsSnapshot) -> some View {
        // The bar still going (today, this month) is drawn lighter, as on Stats.
        let current = snapshot.inProgressBucket()?.start
        return Chart(snapshot.buckets) { bucket in
            BarMark(
                x: .value("Period", bucket.start, unit: range.barUnit),
                y: .value("Minutes", bucket.minutes)
            )
            .foregroundStyle(EnsembleDesign.Color.accent.opacity(bucket.start == current ? 0.4 : 1))
            .cornerRadius(2)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(width: 110, height: 64)
        .accessibilityHidden(true)
    }
}
