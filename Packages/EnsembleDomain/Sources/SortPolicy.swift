#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public enum SortDirection: String, Codable, CaseIterable, Sendable {
    case ascending
    case descending

    public var label: String { self == .ascending ? "Ascending" : "Descending" }
}
