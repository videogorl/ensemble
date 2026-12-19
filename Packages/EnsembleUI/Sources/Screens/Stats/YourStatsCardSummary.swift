import EnsembleCore
import Foundation

struct YourStatsCardSummary: Codable, Equatable {
    struct Bar: Codable, Equatable, Identifiable {
        let start: Date
        let minutes: Double
        var id: Date { start }
    }

    let range: StatsRange
    let title: String
    let seconds: TimeInterval
    let comparisonText: String?
    let isRising: Bool
    let topArtist: String?
    let bars: [Bar]
    let inProgressStart: Date?
    let sources: Set<String>

    var comparison: StatsComparison? {
        comparisonText.map { StatsComparison(text: $0, trend: isRising ? .up : .down) }
    }

    init(snapshot: StatsSnapshot, topArtist: String?) {
        let comparison = StatsFormat.comparison(for: snapshot)
        range = snapshot.period.range
        title = StatsFormat.periodTitle(for: snapshot, period: snapshot.period)
        seconds = snapshot.totalSeconds
        comparisonText = comparison?.text
        isRising = comparison?.trend == .up
        self.topArtist = topArtist
        bars = snapshot.buckets.map { Bar(start: $0.start, minutes: $0.minutes) }
        inProgressStart = snapshot.inProgressBucket()?.start
        sources = snapshot.sources ?? []
    }

    private init(placeholderFor range: StatsRange) {
        self.range = range
        title = "Jan 1 – 7, 2026"
        seconds = 7_380
        comparisonText = "12% more than last week"
        isRising = true
        topArtist = "Artist name"
        bars = []
        inProgressStart = nil
        sources = []
    }

    static func placeholder(for range: StatsRange) -> Self { Self(placeholderFor: range) }
}

@MainActor
enum YourStatsCardCache {
    private static let url = URL.cachesDirectory.appending(path: "YourStatsCards.json")

    private(set) static var summaries: [YourStatsCardSummary]? =
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([YourStatsCardSummary].self, from: $0) }

    static func save(_ summaries: [YourStatsCardSummary]) {
        self.summaries = summaries
        try? JSONEncoder().encode(summaries).write(to: url, options: .atomic)
    }
}
