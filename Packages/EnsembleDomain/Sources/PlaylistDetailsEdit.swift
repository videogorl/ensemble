#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public struct PlaylistDetailsEdit: Equatable, Sendable {
    public enum Cover: Equatable, Sendable {
        case set(Data)
        case remove
    }

    public var title: String?
    public var summary: String?
    public var cover: Cover?

    public init(title: String? = nil, summary: String? = nil, cover: Cover? = nil) {
        self.title = title
        self.summary = summary
        self.cover = cover
    }

    public var isEmpty: Bool { title == nil && summary == nil && cover == nil }
    public var changesText: Bool { title != nil || summary != nil }
}
