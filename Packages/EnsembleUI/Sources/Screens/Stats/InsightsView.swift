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
    static func insightCard(_ kind: InsightKind) -> String { "insights.card.\(kind.rawValue)" }
    static let insightDetail = "insights.detail"
    static let insightDetailNumber = "insights.detail.number"
    static let insightDetailChart = "insights.detail.chart"
    static func insightVisibility(_ kind: InsightKind) -> String { "insights.edit.visible.\(kind.rawValue)" }
}

/// Every insight card for the range and source chosen on Stats, arranged by the user's layout.
struct InsightsView: View {
    let viewModel: StatsViewModel
    @Environment(DependencyContainer.self) private var deps
    @State private var isEditing = false

    private var cards: [InsightCard] {
        deps.settingsManager.insightsLayout.arranged(viewModel.insights)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.lg) {
                StatsRangeControls(viewModel: viewModel)
                if cards.isEmpty {
                    EnsembleStateScaffold(
                        kind: .empty,
                        title: viewModel.insights.isEmpty ? "No Insights for This Range" : "All Cards Are Hidden",
                        message: viewModel.insights.isEmpty
                            ? "Try another range, or listen a little more."
                            : "Choose Edit Cards to bring some back.",
                        iconSystemName: EnsembleDesign.Icon.stats,
                        presentation: .compactFooter
                    )
                    .accessibilityIdentifier(StatsIdentifiers.insightsEmpty)
                }
                ForEach(cards) { card in
                    NavigationLink {
                        InsightDetailView(kind: card.kind, viewModel: viewModel)
                    } label: {
                        InsightCardView(card: card, isCompact: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(StatsIdentifiers.insightCard(card.kind))
                }
            }
            .padding()
        }
        .miniPlayerBottomSpacing()
        .navigationTitle("Insights")
        .accessibilityIdentifier(StatsIdentifiers.insightsScreen)
        .toolbar {
            ToolbarItem {
                Button("Edit Cards") { isEditing = true }
                    .accessibilityIdentifier(StatsIdentifiers.insightsEdit)
            }
        }
        .sheet(isPresented: $isEditing) { InsightsEditSheet() }
        .task { await viewModel.reloadIfNeeded(includingInsights: true) }
    }
}

/// The two-card preview at the bottom of Stats.
struct InsightsTeaser: View {
    let viewModel: StatsViewModel
    @Environment(DependencyContainer.self) private var deps

    private var cards: [InsightCard] {
        Array(deps.settingsManager.insightsLayout.arranged(viewModel.insights).prefix(2))
    }

    var body: some View {
        // Cards the user hid still leave the header, so Edit Cards stays one tap away.
        if !viewModel.insights.isEmpty {
            VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
                HStack {
                    EnsembleContentSectionHeader("Insights")
                    Spacer()
                    NavigationLink {
                        InsightsView(viewModel: viewModel)
                    } label: {
                        Text("See All").font(EnsembleDesign.Typography.chipLabel)
                    }
                    .accessibilityIdentifier(StatsIdentifiers.insightsSeeAll)
                }
                ForEach(cards) { card in
                    NavigationLink {
                        InsightDetailView(kind: card.kind, viewModel: viewModel)
                    } label: {
                        InsightCardView(card: card, isCompact: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(StatsIdentifiers.insightCard(card.kind))
                }
            }
            .padding(.horizontal)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(StatsIdentifiers.insightsSection)
        }
    }
}

// MARK: - Card

/// A rounded card: a small accent label, one sentence saying what was found, then a small chart.
struct InsightCardView: View {
    let card: InsightCard
    let isCompact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
            Text(card.kind.label)
                .font(EnsembleDesign.Typography.cardSubtitle.weight(.semibold))
                .foregroundColor(EnsembleDesign.Color.accent)
            Text(card.headline)
                .font(EnsembleDesign.Typography.rowPrimary.weight(.semibold))
                .foregroundColor(EnsembleDesign.Color.primaryText)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if isCompact, card.compactRowCount > 0 {
                InsightRowsList(rows: Array(card.rows.prefix(card.compactRowCount)), openPlaylists: false)
            } else {
                InsightChart(data: card.chart, isCompact: isCompact)
                    .frame(height: card.chart.isShares ? nil : isCompact ? 96 : 240)
                    .allowsHitTesting(false)
            }
        }
        .padding(EnsembleDesign.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            EnsembleDesign.Color.groupedSurface,
            in: RoundedRectangle(cornerRadius: EnsembleDesign.Radius.card, style: .continuous)
        )
        .contentShape(Rectangle())
    }
}

// MARK: - Detail

/// One card at full size: the range control, a large number, one chart and a few plain facts.
/// Every card kind uses this page.
struct InsightDetailView: View {
    let kind: InsightKind
    let viewModel: StatsViewModel

    @State private var orbitArtwork: OrbitArtwork?

    private var card: InsightCard? { viewModel.insights.first { $0.kind == kind } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.lg) {
                StatsRangeControls(viewModel: viewModel)
                if let card {
                    VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                        Text(card.number)
                            .font(.system(size: 56, weight: .bold, design: .rounded))
                            .foregroundColor(EnsembleDesign.Color.accent)
                            .accessibilityIdentifier(StatsIdentifiers.insightDetailNumber)
                        Text(card.numberCaption)
                            .font(EnsembleDesign.Typography.stateMessage)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                    Text(card.headline)
                        .font(EnsembleDesign.Typography.detailSubtitle.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    InsightChart(data: card.chart, isCompact: false, orbitArtwork: orbitArtwork)
                        .frame(height: card.chart.isShares ? nil : kind == .artistOrbit ? 360 : 260)
                        .accessibilityIdentifier(StatsIdentifiers.insightDetailChart)
                    if !card.rows.isEmpty {
                        InsightRowsList(rows: card.rows, openPlaylists: true)
                    }
                    VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
                        ForEach(card.facts, id: \.self) { fact in
                            Text(fact)
                                .font(EnsembleDesign.Typography.stateMessage)
                                .foregroundColor(EnsembleDesign.Color.secondaryText)
                        }
                    }
                } else {
                    EnsembleStateScaffold(
                        kind: .empty,
                        title: "No Data for This Range",
                        message: "Try another range.",
                        iconSystemName: EnsembleDesign.Icon.stats,
                        presentation: .compactFooter
                    )
                }
            }
            .padding()
        }
        .miniPlayerBottomSpacing()
        .navigationTitle(kind.label)
        .accessibilityIdentifier(StatsIdentifiers.insightDetail)
        .task(id: card?.chart) { await loadOrbitArtwork() }
    }

    /// The artists' library rows, for the artwork in the orbit.
    private func loadOrbitArtwork() async {
        guard kind == .artistOrbit, case let .orbit(shares)? = card?.chart else { return }
        let ids = Set(shares.compactMap(\.entryID))
        let entries = viewModel.ranked(.artist, by: .minutes).filter { ids.contains($0.id) }
        let items = await viewModel.libraryItems(for: entries, key: "")
        orbitArtwork = OrbitArtwork(entries: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) }), items: items)
    }
}

// MARK: - Rows

/// A card's list of facts. On the detail page a playlist still in the library opens its page.
struct InsightRowsList: View {
    let rows: [InsightRow]
    let openPlaylists: Bool
    @Environment(NavigationCoordinator.self) private var navigationCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
            ForEach(rows) { row in
                if openPlaylists, let playlist = row.playlist {
                    navigationCoordinator.routeLink(to: .playlist(id: playlist.id, sourceKey: playlist.sourceCompositeKey)) {
                        label(row, opensPage: true)
                    }
                    .buttonStyle(.plain)
                } else {
                    label(row, opensPage: false)
                }
            }
        }
    }

    private func label(_ row: InsightRow, opensPage: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: EnsembleDesign.Spacing.md) {
            Text(row.title)
                .font(EnsembleDesign.Typography.rowPrimary)
                .foregroundColor(EnsembleDesign.Color.primaryText)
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
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Chart

private extension InsightChartData {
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

    private static let barHeight: CGFloat = 8
    private static let minimumBarWidth: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.md) {
            ForEach(limit.map { Array(shares.prefix($0)) } ?? shares) { share in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: EnsembleDesign.Spacing.sm) {
                        Text(share.label)
                            .font(EnsembleDesign.Typography.rowSecondary)
                            .foregroundColor(EnsembleDesign.Color.primaryText)
                            .lineLimit(1)
                        Spacer(minLength: EnsembleDesign.Spacing.sm)
                        Text("\(Int((share.fraction * 100).rounded()))%")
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
                .accessibilityLabel("\(share.label), \(Int((share.fraction * 100).rounded())) percent")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The one chart view every card uses; the card's data picks the form.
struct InsightChart: View {
    let data: InsightChartData
    let isCompact: Bool
    var orbitArtwork: OrbitArtwork?

    var body: some View {
        switch data {
        case let .trend(points, split, earlier, recent, unit):
            trend(points, split: split, earlier: earlier, recent: recent, unit: unit)
        case let .series(points, unit, valueName):
            Chart(points) { point in
                BarMark(x: .value("Period", point.date, unit: unit), y: .value(valueName, point.value))
                    .foregroundStyle(EnsembleDesign.Color.accent)
                    .cornerRadius(2)
            }
            .chartYAxis(isCompact ? .hidden : .automatic)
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
            ArtistOrbitView(shares: shares, artwork: orbitArtwork, isCompact: isCompact)
        case let .shares(_, shares):
            InsightShareRows(shares: shares, limit: isCompact ? 5 : nil)
        }
    }

    private func trend(_ points: [InsightPoint], split: Int, earlier: Double, recent: Double, unit: Calendar.Component) -> some View {
        let calendar = Calendar.current
        func end(of index: Int) -> Date {
            calendar.date(byAdding: unit, value: 1, to: points[index].date) ?? points[index].date
        }
        return Chart {
            ForEach(points) { point in
                BarMark(x: .value("Period", point.date, unit: unit), y: .value("Minutes", point.value))
                    .foregroundStyle(EnsembleDesign.Color.accent.opacity(0.45))
                    .cornerRadius(2)
            }
            if split > 0, split < points.count {
                RuleMark(xStart: .value("Start", points[0].date), xEnd: .value("End", end(of: split - 1)), y: .value("Earlier average", earlier))
                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 3]))
                RuleMark(xStart: .value("Start", points[split].date), xEnd: .value("End", end(of: points.count - 1)), y: .value("Recent average", recent))
                    .foregroundStyle(EnsembleDesign.Color.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
        }
        .chartYAxis(isCompact ? .hidden : .automatic)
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
                }
            }
        }
        .chartXScale(domain: -0.5...23.5)
        .chartYScale(domain: -0.5...6.5)
        .chartXAxis {
            AxisMarks(values: [0, 6, 12, 18]) { value in
                AxisValueLabel {
                    if let hour = value.as(Int.self) { Text(hour == 0 ? "12a" : hour == 12 ? "12p" : hour < 12 ? "\(hour)a" : "\(hour - 12)p") }
                }
            }
        }
        .chartYAxis {
            if !isCompact {
                AxisMarks(values: Array(0..<7)) { value in
                    AxisValueLabel {
                        if let y = value.as(Int.self), (0..<7).contains(y) { Text(symbols[weekdays[6 - y]]) }
                    }
                }
            }
        }
    }
}

// MARK: - Editing

/// Reorder and hide the Insights cards; the choice is saved on this device.
private struct InsightsEditSheet: View {
    @Environment(DependencyContainer.self) private var deps
    @Environment(\.dismiss) private var dismiss

    private var layout: InsightsLayout { deps.settingsManager.insightsLayout }

    var body: some View {
        NavigationStack {
            List {
                ForEach(layout.fullOrder) { kind in
                    Toggle(kind.label, isOn: visibility(kind))
                        .accessibilityIdentifier(StatsIdentifiers.insightVisibility(kind))
                }
                .onMove { source, destination in
                    var order = layout.fullOrder
                    order.move(fromOffsets: source, toOffset: destination)
                    deps.settingsManager.insightsLayout.order = order
                }
            }
            .navigationTitle("Edit Cards")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.editMode, .constant(.active))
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
