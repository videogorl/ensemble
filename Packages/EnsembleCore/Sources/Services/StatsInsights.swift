import EnsembleDomain
import EnsemblePersistence
import Foundation

public enum InsightKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case listeningTime
    case listeningClock
    case streak
    case discovery
    case devices
    case genres
    case decades
    case sources
    case onRepeat
    case topAlbum
    case mostSkipped
    case artistOrbit
    case milestones
    case playlists
    case deepCuts
    case charts

    public var id: String { rawValue }

    /// The kinds that have cards. `streak` is retired (Listening Time carries the streak) but stays
    /// decodable, so a layout saved with it still loads and simply no longer shows it.
    public static let allCases: [InsightKind] = [
        .listeningTime, .listeningClock, .discovery, .devices, .genres, .decades, .sources,
        .onRepeat, .topAlbum, .mostSkipped, .artistOrbit, .milestones, .playlists, .deepCuts, .charts,
    ]

    /// The small label at the top of a card.
    public var label: String {
        switch self {
        case .listeningTime: return "Listening Time"
        case .listeningClock: return "Listening Clock"
        case .streak: return "Streak"
        case .discovery: return "Discovery"
        case .devices: return "Devices"
        case .genres: return "Genres"
        case .decades: return "Decades"
        case .sources: return "Sources"
        case .onRepeat: return "On Repeat"
        case .topAlbum: return "Top Album"
        case .mostSkipped: return "Most Skipped"
        case .artistOrbit: return "Artist Orbit"
        case .milestones: return "Milestones"
        case .playlists: return "Playlists & Stations"
        case .deepCuts: return "Deep Cuts"
        case .charts: return "Taste vs the Charts"
        }
    }
}

public struct InsightPoint: Equatable, Identifiable, Sendable {
    public let date: Date
    public let value: Double
    /// A bar still filling (today, this month): drawn apart and read as "so far".
    public let isPartial: Bool
    public var id: Date { date }

    public init(date: Date, value: Double, isPartial: Bool = false) {
        self.date = date
        self.value = value
        self.isPartial = isPartial
    }
}

public struct InsightShare: Equatable, Identifiable, Sendable {
    public let label: String
    public let value: Double
    /// Of the total the card compares.
    public let fraction: Double
    /// The `StatsEntry` the share stands for, when it stands for one.
    public let entryID: String?
    public var id: String { label }

    public init(label: String, value: Double, fraction: Double, entryID: String? = nil) {
        self.label = label
        self.value = value
        self.fraction = fraction
        self.entryID = entryID
    }
}

/// A playlist in the library, as the Playlists card names and opens it.
public struct StatsPlaylist: Equatable, Sendable {
    public let id: String
    public let title: String
    public let sourceCompositeKey: String
    public let isHidden: Bool

    public init(id: String, title: String, sourceCompositeKey: String, isHidden: Bool = false) {
        self.id = id
        self.title = title
        self.sourceCompositeKey = sourceCompositeKey
        self.isHidden = isHidden
    }
}

/// Which way a number moved against an earlier period; shown as an arrow beside its sentence.
public enum StatsTrend: Equatable, Sendable {
    case up
    case down
}

/// One line of a card's detail list.
public struct InsightRow: Equatable, Identifiable, Sendable {
    public let title: String
    /// The trailing value, such as "212 min".
    public let detail: String
    public let subtitle: String?
    /// The `StatsEntry` the row stands for: its artwork shows, and the row opens or plays it.
    public let entryID: String?
    /// A header shown above the first row of each run of rows that share it.
    public let section: String?
    /// The playlist the row opens, when it is one still in the library.
    public let playlist: StatsPlaylist?
    /// What the row belongs to when its section header shows only on the first row of a run.
    public let group: String?
    public let id: String

    public init(
        title: String,
        detail: String,
        subtitle: String? = nil,
        entryID: String? = nil,
        section: String? = nil,
        playlist: StatsPlaylist? = nil,
        group: String? = nil
    ) {
        self.title = title
        self.detail = detail
        self.subtitle = subtitle
        self.entryID = entryID
        self.section = section
        self.playlist = playlist
        self.group = group
        id = [group, section, entryID, title, detail].compactMap { $0 }.joined(separator: "|")
    }
}

/// Days listened in a span, for the calendar grid on Listening Time.
public struct InsightCalendar: Equatable, Sendable {
    /// Minutes on each day with listening, keyed by the day's start.
    public let minutes: [Date: Double]
    /// The days the grid covers; the span may be shorter than the period (all time shows the last 53 weeks).
    public let span: DateInterval
    public let firstWeekday: Int
    /// The run still going (0 when it has ended) and the longest in the whole period.
    public let currentStreak: Int
    public let longestStreak: Int
    public let note: String?
}

/// What made up a card's number, loaded when its detail page opens.
public struct InsightBreakdown: Equatable, Sendable {
    public var rows: [InsightRow] = []
    /// The entries `rows` name, so the screen can resolve their artwork.
    public var entries: [StatsEntry] = []
    public var calendar: InsightCalendar?

    public init(rows: [InsightRow] = [], entries: [StatsEntry] = [], calendar: InsightCalendar? = nil) {
        self.rows = rows
        self.entries = entries
        self.calendar = calendar
    }
}

public enum InsightChartData: Equatable, Sendable {
    /// Bars per period with the average of the earlier stretch (before `splitIndex`) and the recent one.
    case trend(points: [InsightPoint], splitIndex: Int, earlierAverage: Double, recentAverage: Double, unit: Calendar.Component)
    /// Bars per day or period.
    case series(points: [InsightPoint], unit: Calendar.Component, valueName: String)
    /// Minutes per weekday and hour, indexed `(weekday - 1) * 24 + hour`, weekday 1 being Sunday.
    case clock(minutes: [Double], firstWeekday: Int)
    case shares(valueName: String, [InsightShare])
    /// Running total of minutes by day, with a mark where a milestone was crossed.
    case cumulative(points: [InsightPoint], marks: [InsightPoint])
    /// The top share is the centre; the rest sit on rings around it, largest first.
    case orbit([InsightShare])
}

public struct InsightCard: Equatable, Identifiable, Sendable {
    public let kind: InsightKind
    /// One plain sentence saying what was found.
    public internal(set) var headline: String
    /// The large number on the detail page, and what it counts.
    public internal(set) var number: String
    public internal(set) var numberCaption: String
    public internal(set) var facts: [String]
    public internal(set) var chart: InsightChartData
    /// Set when the headline compares with an earlier stretch.
    public var trend: StatsTrend?
    /// The detail page's list, when the card has one.
    public var rows: [InsightRow] = []
    /// How many of `rows` the compact card shows in place of its chart.
    public var compactRowCount = 0
    /// Entries `rows` name that may lie outside the ranked lists, so their artwork and taps still resolve.
    public var entries: [StatsEntry] = []
    /// The song or artist the card is about, so the reel can show its cover. Not drawn on cards.
    public var featuredEntry: StatsEntry?
    /// The reel's line under the big number, for a card whose headline repeats that number: who or when, never the
    /// number again. Nil uses the headline; empty shows no line.
    public var reelLine: String?
    /// Sources only: both Apple Music and a Plex source had listening in the period.
    public var mixesAppleMusicAndPlex = false

    public var id: InsightKind { kind }
}

/// Which insight cards show, and in what order. Kinds added later join the end, shown.
public struct InsightsLayout: Codable, Equatable, Sendable {
    public var order: [InsightKind]
    public var hidden: Set<InsightKind>

    public static let `default` = InsightsLayout(order: InsightKind.allCases, hidden: [])

    public init(order: [InsightKind], hidden: Set<InsightKind>) {
        self.order = order
        self.hidden = hidden
    }

    /// Every kind once: the saved order first, then any kind it does not know.
    public var fullOrder: [InsightKind] {
        var seen = Set<InsightKind>()
        return (order + InsightKind.allCases).filter { InsightKind.allCases.contains($0) && seen.insert($0).inserted }
    }

    public func arranged(_ cards: [InsightCard]) -> [InsightCard] {
        let byKind = Dictionary(uniqueKeysWithValues: cards.map { ($0.kind, $0) })
        return fullOrder.filter { !hidden.contains($0) }.compactMap { byKind[$0] }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // An unknown kind from a newer build is dropped instead of failing the whole setting.
        let orderNames = try container.decodeIfPresent([String].self, forKey: .order) ?? []
        let hiddenNames = try container.decodeIfPresent([String].self, forKey: .hidden) ?? []
        order = orderNames.compactMap(InsightKind.init(rawValue:))
        hidden = Set(hiddenNames.compactMap(InsightKind.init(rawValue:)))
    }
}

