import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Stable accessibility identifiers for scripted UI tests.
enum StatsIdentifiers {
    static let screen = "stats.screen"
    static let range = "stats.range"
    static let periodPrevious = "stats.period.previous"
    static let periodNext = "stats.period.next"
    static let periodTitle = "stats.period.title"
    static let periodBar = "stats.period.bar"
    static let periodCurrent = "stats.period.current"
    static let sourceFilter = "stats.source.filter"
    static let movementFootnote = "stats.movement.footnote"
    static let sourceMenu = "stats.source"
    static let heroTitle = "stats.hero.title"
    static let heroChart = "stats.hero.chart"
    static let empty = "stats.empty"
    static let sourceEmpty = "stats.source.empty"
    static let loading = "stats.loading"
    static let failed = "stats.failed"
    static let refreshFailed = "stats.refreshFailed"
    static let about = "stats.about"
    static func seeAll(_ kind: StatsRankingKind) -> String { "stats.\(kind.rawValue).seeAll" }
    static func row(_ kind: StatsRankingKind, rank: Int) -> String { "stats.\(kind.rawValue).row.\(rank)" }
    static let metricPicker = "stats.ranking.metric"
    static let saveAsPlaylist = "stats.ranking.saveAsPlaylist"
    static let replayShelf = "stats.replay"
    static let replaySeeAll = "stats.replay.seeAll"
    static let replayPage = "stats.replay.page"
    static func replayRow(rank: Int) -> String { "stats.replay.row.\(rank)" }
    static let yourWeekCard = "home.yourWeek"
}

enum StatsRankingKind: String {
    case songs
    case artists
    case albums

    var title: String {
        switch self {
        case .songs: return "Top Songs"
        case .artists: return "Top Artists"
        case .albums: return "Top Albums"
        }
    }

    var entryKind: StatsEntry.Kind {
        switch self {
        case .songs: return .song
        case .artists: return .artist
        case .albums: return .album
        }
    }
}

extension StatsRange {
    var shortTitle: String {
        switch self {
        case .week: return "W"
        case .month: return "M"
        case .sixMonths: return "6M"
        case .year: return "Y"
        case .allTime: return "All"
        }
    }

    var accessibilityName: String {
        switch self {
        case .week: return "Week"
        case .month: return "Month"
        case .sixMonths: return "6 Months"
        case .year: return "Year"
        case .allTime: return "All Time"
        }
    }

    /// The segment label where the range control has room for words.
    var title: String { self == .allTime ? "All" : accessibilityName }

    /// The button that returns to the current period. A week and six months end today; a month and a year are the calendar's.
    var currentTitle: String {
        switch self {
        case .week, .sixMonths, .allTime: return "Today"
        case .month: return "This Month"
        case .year: return "This Year"
        }
    }

    /// Where the chart labels its time axis, and how.
    var axisLabels: (component: Calendar.Component, count: Int, format: Date.FormatStyle) {
        switch self {
        case .week: return (.day, 1, .dateTime.weekday(.abbreviated))
        case .month: return (.day, 7, .dateTime.day())
        case .sixMonths: return (.month, 1, .dateTime.month(.abbreviated))
        case .year: return (.month, 1, .dateTime.month(.narrow))
        case .allTime: return (.year, 1, .dateTime.year())
        }
    }

    /// A label centres under its bar only when it names exactly one bar (a weekday, a month of a year, a year);
    /// a label that marks the start of a longer stride (Month's weekly day numbers) sits at the day it names.
    var centersAxisLabels: Bool {
        axisLabels.component == barUnit && axisLabels.count == 1
    }
}

enum StatsFormat {
    /// "1,234 min", never "0 min" for time that was heard.
    static func minutes(_ seconds: TimeInterval) -> String {
        "\(minuteCount(seconds).formatted()) min"
    }

    static func minuteCount(_ seconds: TimeInterval) -> Int {
        seconds > 0 ? max(1, Int((seconds / 60).rounded())) : 0
    }

    static func plays(_ count: Int) -> String {
        counted(count, "play", "plays")
    }

    /// "45%"; a share that exists but rounds to nothing is "<1%".
    static func percent(_ fraction: Double) -> String {
        let rounded = Int((fraction * 100).rounded())
        return rounded == 0 && fraction > 0 ? "<1%" : "\(rounded)%"
    }

    static func spokenPercent(_ fraction: Double) -> String {
        let rounded = Int((fraction * 100).rounded())
        return rounded == 0 && fraction > 0 ? "less than 1 percent" : "\(rounded) percent"
    }

    /// "1 minute", "1,234 minutes".
    static func counted(_ count: Int, _ singular: String, _ plural: String) -> String {
        "\(count.formatted()) \(count == 1 ? singular : plural)"
    }

    /// For an artist or album, whose count is plays of its songs, not listens of the whole thing.
    static func songPlays(_ count: Int) -> String {
        counted(count, "song play", "song plays")
    }

    /// "Nov 24 – 30, 2026", "November 2026", "Jun – Nov 2026", "2026" or "All Time".
    static func periodTitle(for snapshot: StatsSnapshot?, period: StatsPeriod) -> String {
        guard period.range != .allTime else { return "All Time" }
        guard let interval = snapshot?.interval else { return period.range.accessibilityName }
        return periodTitle(of: interval, range: period.range)
    }

    /// The name of one period of `range` that spans `interval`.
    static func periodTitle(of interval: DateInterval, range: StatsRange) -> String {
        let last = interval.end.addingTimeInterval(-1)
        switch range {
        case .week:
            // A week is the seven days ending with its last day, not a calendar week.
            return (interval.start..<last).formatted(.interval.month(.abbreviated).day())
        case .month:
            return interval.start.formatted(.dateTime.month(.wide).year())
        case .sixMonths:
            return (interval.start..<last).formatted(.interval.month(.abbreviated).year())
        case .year:
            return interval.start.formatted(.dateTime.year())
        case .allTime:
            return "All Time"
        }
    }

    /// The tail of "You listened for N minutes …".
    static func phrase(for period: StatsPeriod) -> String {
        let current = period.offset == 0
        switch period.range {
        case .week: return current ? "this week" : "that week"
        case .month: return current ? "this month" : "that month"
        case .sixMonths: return current ? "in the last 6 months" : "in those 6 months"
        case .year: return current ? "this year" : "that year"
        case .allTime: return "in all"
        }
    }

    static func previousName(for period: StatsPeriod) -> String {
        let current = period.offset == 0
        switch period.range {
        case .week: return current ? "last week" : "the week before"
        case .month: return current ? "last month" : "the month before"
        case .sixMonths: return "the 6 months before"
        case .year: return current ? "last year" : "the year before"
        case .allTime: return ""
        }
    }

    /// "12% more than at this point last month" (or "about 9 times as much as last week", worded by
    /// `StatsInsightMinimums.comparisonWords`) with its direction, or nil unless the change is worth saying: a week
    /// or more compared, like for like, and at least 10% apart (`StatsSnapshot.notableChange`).
    static func comparison(for snapshot: StatsSnapshot) -> StatsComparison? {
        guard let change = snapshot.notableChange, let compared = snapshot.comparison else { return nil }
        let range = snapshot.period.range
        // A week ends today on both sides; a month or year still going is compared with the same point in the last.
        let point = compared.isPartial && range != .week ? (range == .sixMonths ? "at this point in " : "at this point ") : ""
        let words = StatsInsightMinimums.comparisonWords(change: change)
        return StatsComparison(
            // Its own line, so it starts with a capital: "Twice as much as last week".
            text: "\(words.prefix(1).uppercased())\(words.dropFirst()) \(point)\(previousName(for: snapshot.period))",
            trend: change > 0 ? .up : .down
        )
    }
}

extension StatsFormat {
    /// What VoiceOver calls one chart bar or calendar cell starting at `date`: "2024", "November 2026", "Week of
    /// Nov 3", "Monday, November 3". A bar's own date range ("Jan 1, 2024 to Jan 1, 2025") is not a name.
    static func barName(_ date: Date, unit: Calendar.Component) -> String {
        switch unit {
        case .year: return date.formatted(.dateTime.year())
        case .month: return date.formatted(.dateTime.month(.wide).year())
        case .weekOfYear: return "Week of \(date.formatted(.dateTime.month(.wide).day()))"
        default: return date.formatted(.dateTime.weekday(.wide).month(.wide).day())
        }
    }

    /// Whether `number` appears in `text` on its own, not as part of a longer number.
    static func mentions(_ number: String, in text: String) -> Bool {
        var rest = text.startIndex..<text.endIndex
        while !number.isEmpty, let found = text.range(of: number, range: rest) {
            let before = found.lowerBound > text.startIndex ? text[text.index(before: found.lowerBound)] : " "
            let after = found.upperBound < text.endIndex ? text[found.upperBound] : " "
            if !before.isNumber && !after.isNumber { return true }
            rest = found.upperBound..<text.endIndex
        }
        return false
    }
}

/// A comparison sentence and which way it points; views draw the arrow, so none parses the text.
struct StatsComparison {
    let text: String
    let trend: StatsTrend
}

extension StatsTrend {
    var symbolName: String {
        switch self {
        case .up: return "arrow.up.right"
        case .down: return "arrow.down.right"
        }
    }
}

/// A sentence that compares with an earlier period, with a trend arrow in the sentence's own colour.
struct StatsTrendLabel: View {
    let text: String
    let trend: StatsTrend
    var color: Color = EnsembleDesign.Color.secondaryText

    init(_ comparison: StatsComparison, color: Color = EnsembleDesign.Color.secondaryText) {
        text = comparison.text
        trend = comparison.trend
        self.color = color
    }

    init(text: String, trend: StatsTrend, color: Color = EnsembleDesign.Color.secondaryText) {
        self.text = text
        self.trend = trend
        self.color = color
    }

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: trend.symbolName).font(.footnote.weight(.semibold))
        }
        .foregroundColor(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

extension RankMovement {
    /// "up 2 from 5", "down 1 from 3" or "new this week"; nil when there is nothing to say.
    func accessibilityText(for period: StatsPeriod) -> String? {
        switch self {
        case .up(let places, let from): return "up \(places) from \(from)"
        case .down(let places, let from): return "down \(places) from \(from)"
        case .new: return "new \(StatsFormat.phrase(for: period))"
        case .same: return nil
        }
    }

    /// A short mark for lists that are plain text: an arrow and the place it came from, or "New".
    var shortText: String? {
        switch self {
        case .up(_, let from): return "↑ from \(from)"
        case .down(_, let from): return "↓ from \(from)"
        case .new: return "New"
        case .same: return nil
        }
    }
}

/// An arrow or a "new" sparkle beside a rank number. It always takes the same room, so rank numbers
/// stay in line whether or not a row moved.
struct RankMovementMarker: View {
    let movement: RankMovement
    let period: StatsPeriod
    var width: CGFloat = 14

    private var symbol: String? {
        switch movement {
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        case .new: return "sparkle"
        case .same: return nil
        }
    }

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol)
                    .font(.caption2.weight(.bold))
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            } else {
                Color.clear
            }
        }
        .frame(width: width, height: 12)
        .accessibilityHidden(symbol == nil)
        .accessibilityLabel(movement.accessibilityText(for: period) ?? "")
    }
}

/// A rank and its movement mark stacked on a material chip, for laying over artwork. The mark is left out
/// for an entry that did not move, so the chip hugs the numeral.
struct RankBadge: View {
    let rank: Int
    let movement: RankMovement
    let period: StatsPeriod

    var body: some View {
        VStack(spacing: 0) {
            Text("\(rank)")
                .font(.footnote.weight(.heavy).monospacedDigit())
                .foregroundColor(EnsembleDesign.Color.primaryText)
            if movement != .same {
                RankMovementMarker(movement: movement, period: period, width: 14)
            }
        }
        .padding(.horizontal, EnsembleDesign.Spacing.xs + 2)
        .padding(.vertical, EnsembleDesign.Spacing.xs)
        .frame(minWidth: 26)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: EnsembleDesign.Radius.card / 2, style: .continuous))
        .padding(EnsembleDesign.Spacing.sm)
    }
}

/// One ranked row, shared by the Stats overview and the three See All pages so they cannot drift apart: rank
/// and movement marker (a column of its own), artwork, name and an optional subtitle, and optionally the
/// figure it is ranked by.
struct StatsRankedRowLabel: View {
    var kind: StatsRankingKind = .songs
    let rank: Int
    let entry: StatsEntry
    let items: StatsLibraryItems
    let movement: RankMovement
    let period: StatsPeriod
    var subtitle: String?
    var trailing: String?

    var body: some View {
        HStack(spacing: EnsembleDesign.Spacing.md) {
            // One column: the rank numeral with its movement mark stacked beneath, both centred.
            VStack(spacing: 0) {
                Text("\(rank)")
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundColor(EnsembleDesign.Color.accent)
                RankMovementMarker(movement: movement, period: period)
            }
            .frame(width: 32)
            StatsEntryArtwork(kind: kind, entry: entry, items: items, size: .tiny, dimension: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(EnsembleDesign.Typography.rowPrimary)
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(EnsembleDesign.Typography.rowSecondary)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: EnsembleDesign.Spacing.sm)
            if let trailing {
                Text(trailing)
                    .font(EnsembleDesign.Typography.cardSubtitle.monospacedDigit())
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Artwork for a ranked entry from its library row, or a placeholder when the song left the library.
struct StatsEntryArtwork: View {
    let kind: StatsRankingKind
    let entry: StatsEntry
    let items: StatsLibraryItems
    let size: ArtworkSize
    let dimension: CGFloat

    var body: some View {
        content
            .frame(width: dimension, height: dimension)
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .songs:
            if let track = items.tracks[entry.id] {
                ArtworkView(track: track, size: size, isResponsive: true)
            } else {
                placeholder(systemImage: EnsembleDesign.Icon.musicNote, radius: ArtworkCornerRadius.square(for: dimension))
            }
        case .albums:
            if let album = items.albums[entry.id] {
                ArtworkView(album: album, size: size, isResponsive: true)
            } else if let track = items.tracks[entry.id] {
                ArtworkView(track: track, size: size, isResponsive: true)
            } else {
                placeholder(systemImage: EnsembleDesign.Icon.album, radius: ArtworkCornerRadius.square(for: dimension))
            }
        case .artists:
            let radius = ArtworkCornerRadius.circle(for: dimension)
            if let artist = items.artists[entry.id] {
                ArtworkView(artist: artist, size: size, cornerRadius: radius, isResponsive: true)
            } else {
                placeholder(systemImage: EnsembleDesign.Icon.artist, radius: radius)
            }
        }
    }

    private func placeholder(systemImage: String, radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(EnsembleDesign.Color.placeholderArtwork)
            .overlay {
                Image(systemName: systemImage)
                    .foregroundColor(EnsembleDesign.Color.placeholderArtworkIcon)
            }
    }
}

/// What the ↑ ↓ and ✦ beside ranks mean, and the period they compare with. Shown once the previous ranking is in.
struct RankMovementFootnote: View {
    let viewModel: StatsViewModel
    let kind: StatsEntry.Kind
    var metric: StatsMetric = .minutes

    var body: some View {
        if let previous = viewModel.previousRanking, let interval = viewModel.snapshot?.previousInterval {
            let name = StatsFormat.periodTitle(of: interval, range: viewModel.period.range)
            let arrows = Text("\(Image(systemName: "arrow.up"))\(Image(systemName: "arrow.down")) compared with \(name)")
            let marksNew = previous.marksNew(kind, by: metric)
            Group {
                if marksNew {
                    Text("\(arrows) · \(Image(systemName: "sparkle")) new")
                } else {
                    arrows
                }
            }
            .font(EnsembleDesign.Typography.cardMetadata)
            .foregroundColor(EnsembleDesign.Color.secondaryText)
            .accessibilityLabel("Arrows show moves since \(name)\(marksNew ? "; a sparkle marks a new entry" : "").")
            .accessibilityIdentifier(StatsIdentifiers.movementFootnote)
        }
    }
}

/// "All Sources" or one enabled source; the choice filters every number on Stats. Shown on Stats itself, and only
/// when there is more than one source to choose; the pages below it say when a filter is on.
struct StatsSourceMenu: View {
    let viewModel: StatsViewModel
    @Environment(DependencyContainer.self) private var deps

    /// The enabled sources with the names the app shows for them.
    @MainActor
    static func sources(in deps: DependencyContainer) -> [(key: String, label: String)] {
        deps.statsSources().compactMap { source in
            let key = source.compositeKey
            guard let presentation = deps.accountManager.sourcePresentation(for: key) else { return nil }
            return (key, mediaDetailSourceLabel(
                sourceType: source.type,
                presentation: presentation,
                demoModeEnabled: deps.settingsManager.demoModeEnabled
            ))
        }
    }

    private var sources: [(key: String, label: String)] { Self.sources(in: deps) }

    /// The enabled sources by server, each with its libraries named by library alone; Apple Music is one row
    /// of its own under no server.
    private var serverSections: [(id: String, title: String?, libraries: [(key: String, name: String)])] {
        var sections: [(id: String, title: String?, libraries: [(key: String, name: String)])] = []
        for source in deps.statsSources() {
            let key = source.compositeKey
            guard let presentation = deps.accountManager.sourcePresentation(for: key) else { continue }
            let isAppleMusic = source.type == .appleMusic
            let id = isAppleMusic ? key : "\(source.accountId)|\(source.serverId)"
            let name = isAppleMusic ? presentation.serverName : presentation.libraryName
            if let index = sections.firstIndex(where: { $0.id == id }) {
                sections[index].libraries.append((key, name))
            } else {
                let title = isAppleMusic ? nil : DemoModeRedaction.serverName(
                    presentation.serverName, isEnabled: deps.settingsManager.demoModeEnabled
                )
                sections.append((id, title, [(key, name)]))
            }
        }
        return sections
    }

    /// One menu row with the native checkmark. Rows are toggles, not one `Picker`, because a picker in a
    /// menu drops its section headers.
    private func row(_ title: String, key: String?) -> some View {
        Toggle(title, isOn: Binding(
            get: { viewModel.sourceCompositeKey == key },
            set: { isOn in if isOn { Task { await viewModel.select(sourceCompositeKey: key) } } }
        ))
    }

    private var selectedLabel: String {
        sources.first { $0.key == viewModel.sourceCompositeKey }?.label ?? "All Sources"
    }

    /// Plex libraries are grouped under one "Plex" item, so the top level names services, not servers and libraries;
    /// a single Plex library is that item itself.
    private var plexSections: [(id: String, title: String?, libraries: [(key: String, name: String)])] {
        serverSections.filter { $0.title != nil }
    }

    var body: some View {
        Menu {
            row("All Sources", key: nil)
            ForEach(serverSections.filter { $0.title == nil }, id: \.id) { section in
                ForEach(section.libraries, id: \.key) { row($0.name, key: $0.key) }
            }
            let plexLibraries = plexSections.flatMap(\.libraries)
            if plexLibraries.count == 1, let only = plexLibraries.first {
                row("Plex", key: only.key)
            } else if !plexLibraries.isEmpty {
                Menu("Plex") {
                    ForEach(plexSections, id: \.id) { section in
                        Section {
                            ForEach(section.libraries, id: \.key) { row($0.name, key: $0.key) }
                        } header: {
                            if plexSections.count > 1, let title = section.title { Text(title) }
                        }
                    }
                }
            }
        } label: {
            // The filled symbol says a filter is on; the pages below name it.
            Label(
                selectedLabel,
                systemImage: viewModel.sourceCompositeKey == nil ? EnsembleDesign.Icon.filterCircle : EnsembleDesign.Icon.filterCircleFilled
            )
            .labelStyle(.iconOnly)
        }
        .accessibilityLabel("Sources")
        .accessibilityValue(selectedLabel)
        .accessibilityIdentifier(StatsIdentifiers.sourceMenu)
    }
}

// MARK: - Load states

extension StatsViewModel {
    /// Where a page with no snapshot stands: loading, failed, or `.loaded` once the log was read and held nothing.
    var unloadedPhase: StatsLoadPhase {
        phase == .failed ? .failed : hasListens == false ? .loaded : .loading
    }
}

/// What a Stats page shows in place of content it does not have: a spinner while it loads, the failure with Try
/// Again, or, once the load finished with nothing, the empty state. A failure never reads as "nothing to show".
struct StatsLoadStateView: View {
    let phase: StatsLoadPhase
    var failedTitle = "Couldn't Load Stats"
    var emptyTitle = "Nothing to Show Yet"
    var emptyMessage: String? = "Stats fills in as you listen."
    var emptyIdentifier = StatsIdentifiers.empty
    /// A footer-sized state inside a page that has other content (a period bar, a header).
    var isCompact = false
    /// A way out of the empty state, such as showing every source again.
    var emptyAction: (title: String, systemImage: String, perform: () -> Void)?
    let retry: () -> Void

    var body: some View {
        let presentation: EnsembleStateScaffold<EmptyView>.Presentation = isCompact ? .compactFooter : .fullScreen
        switch phase {
        case .loading:
            EnsembleStateScaffold(kind: .loading, title: "Loading…", presentation: presentation)
                .accessibilityIdentifier(StatsIdentifiers.loading)
        case .failed:
            EnsembleStateScaffold(
                kind: .error,
                title: failedTitle,
                message: "Your listening history could not be read.",
                presentation: isCompact ? .compactFooter : .fullScreen
            ) {
                Button(action: retry) {
                    EnsembleStateActionLabel("Try Again", systemImage: EnsembleDesign.Icon.retry)
                }
                .buttonStyle(.plain)
            }
            .accessibilityIdentifier(StatsIdentifiers.failed)
        case .loaded:
            EnsembleStateScaffold(
                kind: .empty,
                title: emptyTitle,
                message: emptyMessage,
                iconSystemName: EnsembleDesign.Icon.stats,
                presentation: presentation
            ) {
                if let emptyAction {
                    Button(action: emptyAction.perform) {
                        EnsembleStateActionLabel(emptyAction.title, systemImage: emptyAction.systemImage)
                    }
                    .buttonStyle(.plain)
                }
            }
            .accessibilityIdentifier(emptyIdentifier)
        }
    }
}

// MARK: - How Stats are counted

/// What Stats counts, in plain words: what a listen is, where listens come from, what is left out, and how they
/// reach other devices. Reached from the info button on Stats.
struct StatsAboutSheet: View {
    @Environment(\.dismiss) private var dismiss

    private static let sections: [(title: String, text: String)] = [
        ("What counts as a listen",
         "A song counts as played once you have heard 90% of it. Moving on after at least two seconds, but before that, counts as a skip; anything shorter is not recorded. Minutes are the time you actually heard."),
        ("Where listens come from",
         "Ensemble records what you play in Ensemble, from every source. It also brings in your own plays from your Plex servers' history, including plays in other Plex apps, and new plays Apple Music adds to a song's play count. A play that is already recorded is never counted twice."),
        ("What is left out",
         "Only sources that are turned on and not hidden by a visibility profile or Focus filter are counted. A hidden library's listening comes back when it is shown again; it is never deleted. Songs, albums and artists you hide still count toward your minutes but are left off the lists."),
        ("When insights appear",
         "Cards about patterns and shares, such as Listening Clock, Devices and Genres, appear once a period has \(Int(StatsInsightMinimums.patternMinimumSeconds / 60)) minutes and \(StatsInsightMinimums.patternMinimumPlays) plays. A habit like \u{201C}on Wednesdays\u{201D} needs that day on at least \(StatsInsightMinimums.recurringWeekdayMinimumDates) dates, and a share needs at least \(StatsInsightMinimums.shareMinimumGroups) things to compare. Comparisons with an earlier period appear when each side covers at least a week and they differ by 10% or more."),
        ("On your other devices",
         "Plays recorded in Ensemble sync between your devices through your private iCloud. Plex history and Apple Music play counts are read on each device and are not uploaded."),
        ("Turning it off",
         "The Listening History switch in Settings stops recording. Clear Listening History starts the count over from now."),
    ]

    var body: some View {
        NavigationStack {
            List {
                ForEach(Self.sections, id: \.title) { section in
                    Section(section.title) {
                        Text(section.text)
                            .font(EnsembleDesign.Typography.rowSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .navigationTitle("How Stats Are Counted")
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
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }
}

// MARK: - Time-of-day sky

extension StatsTimeOfDay {
    /// The sky behind the Listening Clock reel page, top to bottom. White text sits over it under the reel's usual scrim.
    var gradientColors: [Color] {
        switch self {
        case .night: return [Color(red: 0.05, green: 0.06, blue: 0.20), Color(red: 0.12, green: 0.12, blue: 0.38)]
        case .dawn: return [Color(red: 0.36, green: 0.25, blue: 0.62), Color(red: 0.93, green: 0.50, blue: 0.62)]
        case .morning: return [Color(red: 0.98, green: 0.80, blue: 0.40), Color(red: 0.45, green: 0.72, blue: 0.95)]
        case .midday: return [Color(red: 0.16, green: 0.50, blue: 0.95), Color(red: 0.42, green: 0.76, blue: 0.98)]
        case .evening: return [Color(red: 0.98, green: 0.72, blue: 0.22), Color(red: 0.96, green: 0.42, blue: 0.22), Color(red: 0.74, green: 0.22, blue: 0.52)]
        case .dusk: return [Color(red: 0.43, green: 0.24, blue: 0.62), Color(red: 0.12, green: 0.14, blue: 0.40)]
        }
    }
}

extension View {
    /// Liquid Glass on iOS 26 and macOS 26 (the style the detail screens' actions use), a bordered button before it.
    @ViewBuilder
    func statsActionButtonStyle(prominent: Bool) -> some View {
        if #available(iOS 26, macOS 26, *) {
            mediaDetailActionButtonStyle(role: prominent ? .primary : .secondary)
        } else if prominent {
            buttonStyle(.borderedProminent).tint(EnsembleDesign.Color.accent)
        } else {
            buttonStyle(.bordered)
        }
    }
}

extension EnsembleDesign.Color {
    /// The fill of a Stats card. `groupedSurface` is white on the white light-mode page, so the card vanished; the
    /// secondary system background is a light grey there and the same dark grey as `groupedSurface` in dark mode.
    static var statsCardSurface: SwiftUI.Color {
        #if os(iOS)
        SwiftUI.Color(UIColor.secondarySystemBackground)
        #else
        groupedSurface
        #endif
    }
}

extension NavigationCoordinator.Destination {
    /// The album a ranked track or album tile stands for, opened at its top. `album(for:)` also selects the track,
    /// which is for a song's "Go to Album"; for a top album it opened the page scrolled to an arbitrary song.
    static func albumPage(of track: Track) -> NavigationCoordinator.Destination? {
        track.albumRatingKey.map { .album(id: $0, sourceKey: track.sourceCompositeKey) }
    }
}
