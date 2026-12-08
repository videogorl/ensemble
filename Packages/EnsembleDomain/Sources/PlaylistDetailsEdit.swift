import Foundation

public struct PlaylistDetailsEdit: Equatable, Sendable {
    public enum Cover: Equatable, Sendable {
        case keep
        case set(Data)
        case remove
    }

    public var title: String
    public var summary: String
    public var cover: Cover

    public init(title: String, summary: String, cover: Cover = .keep) {
        self.title = title
        self.summary = summary
        self.cover = cover
    }
}
