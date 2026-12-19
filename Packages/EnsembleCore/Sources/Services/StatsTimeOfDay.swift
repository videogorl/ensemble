import Foundation

/// A named part of the day, for the Listening Clock's sky.
public enum StatsTimeOfDay: String, CaseIterable, Sendable {
    case night, dawn, morning, midday, evening, dusk

    /// The part of the day an hour (0 to 23) falls in: night 22 to 4, dawn 5 and 6, morning 7 to 10,
    /// midday 11 to 15, evening 16 to 18, dusk 19 to 21.
    public static func part(forHour hour: Int) -> StatsTimeOfDay {
        switch ((hour % 24) + 24) % 24 {
        case 5...6: return .dawn
        case 7...10: return .morning
        case 11...15: return .midday
        case 16...18: return .evening
        case 19...21: return .dusk
        default: return .night
        }
    }
}

extension InsightCard {
    /// The hour (0 to 23) of the busiest weekday-and-hour on a Listening Clock card, the one its headline names.
    public var peakHour: Int? {
        guard case let .clock(minutes, _) = chart,
              let peak = minutes.enumerated().max(by: { $0.element < $1.element }), peak.element > 0 else { return nil }
        return peak.offset % 24
    }
}
