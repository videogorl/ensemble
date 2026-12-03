import Charts
import EnsembleDesignTokens
import EnsembleCore
import EnsemblePersistence
import SwiftUI

/// Home's "Your week": this week's minutes, the change since last week, the top artist and a
/// bar for each day. Opens Stats on this week; hidden until there is something to show.
struct YourWeekCard: View {
    /// The Stats screen's model, moved to this week when the card opens it.
    let stats: StatsViewModel?
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @State private var viewModel: StatsViewModel?
    @State private var topArtist: StatsEntry?

    var body: some View {
        Group {
            if let snapshot = viewModel?.snapshot, !snapshot.isEmpty {
                card(snapshot)
            } else {
                // An empty Group has no view for `.task` to run on, so the card would never load.
                // This placeholder takes no room: the padding cancels Home's section spacing.
                Color.clear
                    .frame(height: 0)
                    .padding(.bottom, -EnsembleScaffold.Discovery.sectionSpacing)
                    .accessibilityHidden(true)
            }
        }
        .task {
            let model = viewModel ?? StatsViewModel(
                service: deps.statsService,
                libraryRepository: deps.libraryRepository,
                hiddenMediaStore: deps.hiddenMediaStore,
                connectedSources: { Set(deps.accountManager.enabledSources().map(\.compositeKey)) }
            )
            viewModel = model
            await model.reloadIfNeeded()
        }
        .onChange(of: viewModel?.hiddenSnapshot) {
            Task { await viewModel?.reload() }
        }
        .onChange(of: Set(deps.accountManager.enabledSources().map(\.compositeKey))) {
            Task { await viewModel?.reloadIfNeeded() }
        }
        // Listens arrive while Home is on screen (a history import, a finished song), so the card
        // cannot rely on appearing again to pick them up.
        .onReceive(
            NotificationCenter.default.publisher(for: .listeningHistoryDidChange)
                .debounce(for: .seconds(1), scheduler: RunLoop.main)
        ) { _ in
            Task { await viewModel?.reloadIfNeeded() }
        }
        .task(id: viewModel?.revision) {
            guard let model = viewModel, model.snapshot != nil else { return }
            let artists = Array(model.ranked(.artist, by: .minutes).prefix(20))
            let resolved = await model.libraryItems(for: artists, key: "")
            if !Task.isCancelled { topArtist = resolved.visible(artists).first }
        }
    }

    private func card(_ snapshot: StatsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            // The heading every hub on Home has; the card itself no longer repeats the title.
            EnsembleContentSectionHeader("Your Week")
                .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)
            cardLink(snapshot)
        }
    }

    private func cardLink(_ snapshot: StatsSnapshot) -> some View {
        Button {
            Task { await stats?.show(StatsPeriod(range: .week)) }
            navigationCoordinator.route(to: .view(.stats))
        } label: {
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
                // Today is still going: drawn lighter, as on Stats.
                let today = snapshot.inProgressBucket()?.start
                Chart(snapshot.buckets) { bucket in
                    BarMark(
                        x: .value("Day", bucket.start, unit: .day),
                        y: .value("Minutes", bucket.minutes)
                    )
                    .foregroundStyle(EnsembleDesign.Color.accent.opacity(bucket.start == today ? 0.4 : 1))
                    .cornerRadius(2)
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(width: 110, height: 64)
                .accessibilityHidden(true)
            }
            .padding(EnsembleDesign.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                EnsembleDesign.Color.statsCardSurface,
                in: RoundedRectangle(cornerRadius: EnsembleDesign.Radius.card, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(StatsIdentifiers.yourWeekCard)
    }
}
