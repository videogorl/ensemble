import Foundation

/// A period's listening time set against something of the same length ("That’s about 330 feature films."), for the
/// reel's first page. Built in: no catalogue, just a few well-known lengths, each a defensible round figure.
public enum ListeningTimeComparison {
    enum Kind {
        case screen
        case travel
        case time
        case playful
    }

    struct Measure {
        let kind: Kind
        /// How long one of the thing takes.
        let seconds: TimeInterval
        /// The sentence for an already rounded, formatted count.
        let sentence: (String) -> String
    }

    /// Hours to seconds.
    private static func hours(_ value: Double) -> TimeInterval { value * 3600 }

    static let measures: [Measure] = [
        // Most feature films run between 90 and 150 minutes; two hours is the usual middle.
        Measure(kind: .screen, seconds: hours(2)) { "That’s about \($0) feature films." },
        // A half-hour sitcom slot holds about 22 minutes of show once the ads are taken out.
        Measure(kind: .screen, seconds: 22 * 60) { "That’s about \($0) sitcom episodes." },
        // London Heathrow to Los Angeles is scheduled at about 11 hours westbound.
        Measure(kind: .travel, seconds: hours(11)) { "That’s about \($0) flights from London to Los Angeles." },
        // About 2,800 miles by the interstates; route planners give about 41 hours behind the wheel, without stops.
        Measure(kind: .travel, seconds: hours(41)) { "That’s about \($0) drives from New York to Los Angeles." },
        Measure(kind: .time, seconds: hours(24)) { "That’s about \($0) full days." },
        // Ten to twenty minutes is the usual advice for a nap that leaves you rested rather than groggy.
        Measure(kind: .playful, seconds: 20 * 60) { "That’s about \($0) twenty-minute naps." },
    ]

    /// Hours awake in a day, taking eight hours of sleep.
    static let wakingHoursPerDay = 16.0
    /// A count is said only from 2 of the thing (one film is not a comparison) and below 1,000 (beyond it the
    /// number says less than the minutes do).
    static let countRange = 2.0..<1000.0

    /// "About" figures: whole numbers below 100, then tens ("about 330"); nil outside `countRange`.
    static func rounded(_ count: Double) -> Int? {
        guard countRange.contains(count) else { return nil }
        let whole = count.rounded()
        return Int(whole < 100 ? whole : (count / 10).rounded() * 10)
    }

    /// The share of waking hours, as a whole percent from 1 to 99, or nil.
    static func wakingShare(seconds: TimeInterval, elapsed: TimeInterval) -> Int? {
        guard elapsed > 0 else { return nil }
        let percent = (seconds / (elapsed * wakingHoursPerDay / 24) * 100).rounded()
        return (1...99).contains(percent) ? Int(percent) : nil
    }

    /// Every sentence that holds a sensible number for `seconds`, in table order, the waking-hours share last.
    /// `elapsed` is how much of the period has passed (nil for all time, whose start is only the first listen's
    /// year); `periodPhrase` ends the share's sentence ("this year").
    static func sentences(seconds: TimeInterval, elapsed: TimeInterval?, periodPhrase: String) -> [String?] {
        measures.map { measure in
            rounded(seconds / measure.seconds).map { measure.sentence($0.formatted()) }
        } + [
            elapsed.flatMap { wakingShare(seconds: seconds, elapsed: $0) }
                .map { "That’s about \($0)% of your waking hours \(periodPhrase)." },
        ]
    }

    /// One sentence for the period, or nil when nothing makes a sensible number. `seed` (the period's start and its
    /// minutes) picks a place in the table and the first sensible sentence from there is said, so reopening the
    /// same reel says the same thing and another period usually says something else.
    public static func sentence(seconds: TimeInterval, elapsed: TimeInterval?, periodPhrase: String, seed: String) -> String? {
        let all = sentences(seconds: seconds, elapsed: elapsed, periodPhrase: periodPhrase)
        let start = Int(stableHash(seed) % UInt64(all.count))
        return (0..<all.count).lazy.compactMap { all[(start + $0) % all.count] }.first
    }

    /// FNV-1a: unlike `hashValue`, the same for the same text on every launch.
    static func stableHash(_ text: String) -> UInt64 {
        text.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
}
