import Foundation

/// How much listening a claim needs before Stats makes it, and how a comparison is worded. One place, so the cards,
/// the hero, the reel and "How Stats Are Counted" agree.
public enum StatsInsightMinimums {
    /// Below either of these in a period, the cards in `patternKinds` are left out: a few plays cannot carry them.
    public static let patternMinimumSeconds: TimeInterval = 30 * 60
    public static let patternMinimumPlays = 5
    /// "On Wednesdays" needs listening on Wednesday on at least this many different dates; with fewer the card
    /// names the one day instead.
    public static let recurringWeekdayMinimumDates = 2
    /// A share card compares at least this many groups; one group alone is "100%" of itself.
    public static let shareMinimumGroups = 2
    /// A month, week or day of the highlight reel names its top artist, song and album only with at least this much
    /// listening and this many completed plays; below either its tile is empty, so a single play is never crowned.
    public static let partTopMinimumSeconds: TimeInterval = 15 * 60
    public static let partTopMinimumPlays = 3

    /// From this many times the earlier amount, a comparison says "twice" or "about N times" instead of a percentage…
    static let multipleFromRatio = 2.0
    /// …up to this many times; beyond it, "more than 10 times".
    static let multipleCap = 10
    /// At or below this fraction of the earlier amount, a comparison says "less than half".
    static let halfRatio = 0.5

    /// The cards a thin period leaves out. Listening Time, On Repeat, Most Skipped, Milestones and Playlists state
    /// facts (minutes, counts, a day), which hold however little was played.
    public static let patternKinds: Set<InsightKind> = [
        .listeningClock, .discovery, .devices, .genres, .decades, .sources, .topAlbum, .artistOrbit, .deepCuts, .charts,
    ]

    /// The line a thin period shows under its cards: why some are missing, in the thresholds' own numbers.
    public static var moreListeningNote: String {
        "More cards appear once a period has \(Int(patternMinimumSeconds / 60)) minutes and \(patternMinimumPlays) plays."
    }

    /// Whether the snapshot's period has too little listening for pattern and share cards.
    public static func isThin(_ snapshot: StatsSnapshot) -> Bool {
        isThin(seconds: snapshot.totalSeconds, plays: snapshot.songs.reduce(0) { $0 + $1.plays })
    }

    static func partCanNameLeaders(seconds: TimeInterval, plays: Int) -> Bool {
        seconds >= partTopMinimumSeconds && plays >= partTopMinimumPlays
    }

    static func isThin(seconds: TimeInterval, plays: Int) -> Bool {
        seconds < patternMinimumSeconds || plays < patternMinimumPlays
    }

    /// The words before what is compared with, for a notable `change` (a fraction, as `StatsService.notableChange`
    /// gives): "12% more than", "8% less than", "twice as much as", "about 9 times as much as", "more than 10
    /// times as much as", "less than half as much as". A large percentage is never voiced: "874% more" says less
    /// than "about 9 times".
    public static func comparisonWords(change: Double) -> String {
        let ratio = 1 + change
        if ratio >= multipleFromRatio {
            let times = Int(ratio.rounded())
            if times > multipleCap { return "more than \(multipleCap) times as much as" }
            return times == 2 ? "twice as much as" : "about \(times) times as much as"
        }
        if ratio <= halfRatio { return "less than half as much as" }
        return "\(Int((abs(change) * 100).rounded()))% \(change > 0 ? "more" : "less") than"
    }
}
