import Charts
import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Home's "Your week": this week's minutes, the change since last week, the top artist and a
/// bar for each day. Opens Stats; hidden until there is something to show.
struct YourWeekCard: View {
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @State private var viewModel: StatsViewModel?

    var body: some View {
        Group {
            if let snapshot = viewModel?.snapshot, !snapshot.isEmpty {
                card(snapshot)
            }
        }
        .task {
            let model = viewModel ?? StatsViewModel(
                service: deps.statsService,
                libraryRepository: deps.libraryRepository
            )
            viewModel = model
            await model.reload()
        }
    }

    private func card(_ snapshot: StatsSnapshot) -> some View {
        navigationCoordinator.routeLink(to: .view(.stats)) {
            HStack(alignment: .bottom, spacing: EnsembleDesign.Spacing.lg) {
                VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                    Text("Your Week")
                        .font(EnsembleDesign.Typography.cardSubtitle.weight(.semibold))
                        .foregroundColor(EnsembleDesign.Color.accent)
                    Text(StatsFormat.minutes(snapshot.totalSeconds))
                        .font(.title.weight(.bold))
                        .foregroundColor(EnsembleDesign.Color.primaryText)
                    if let comparison = StatsFormat.comparison(for: snapshot) {
                        Text(comparison)
                            .font(EnsembleDesign.Typography.cardSubtitle)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                    if let artist = snapshot.topArtists(by: .minutes, limit: 1).first {
                        Text("Top artist: \(artist.title)")
                            .font(EnsembleDesign.Typography.cardSubtitle)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Chart(snapshot.buckets) { bucket in
                    BarMark(
                        x: .value("Day", bucket.start, unit: .day),
                        y: .value("Minutes", bucket.minutes)
                    )
                    .foregroundStyle(EnsembleDesign.Color.accent)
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
                EnsembleDesign.Color.groupedSurface,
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
