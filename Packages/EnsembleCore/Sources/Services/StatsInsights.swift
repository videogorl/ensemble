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

    public var id: String { rawValue }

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
        }
    }
}

public struct InsightPoint: Equatable, Identifiable, Sendable {
    public let date: Date
    public let value: Double
    public var id: Date { date }

    public init(date: Date, value: Double) {
        self.date = date
        self.value = value
    }
}

public struct InsightShare: Equatable, Identifiable, Sendable {
    public let label: String
    public let value: Double
    /// Of the total the card compares.
    public let fraction: Double
    public var id: String { label }

    public init(label: String, value: Double, fraction: Double) {
        self.label = label
        self.value = value
        self.fraction = fraction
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
}

public struct InsightCard: Equatable, Identifiable, Sendable {
    public let kind: InsightKind
    /// One plain sentence saying what was found.
    public let headline: String
    /// The large number on the detail page, and what it counts.
    public let number: String
    public let numberCaption: String
    public let facts: [String]
    public let chart: InsightChartData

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
        return (order + InsightKind.allCases).filter { seen.insert($0).inserted }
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

