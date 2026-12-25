#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public struct AppleMusicLookupSong: Sendable, Equatable {
    public let id: String
    let title: String
    let artist: String?
    let album: String?
    let trackNumber: Int?
    let discNumber: Int?
    let duration: TimeInterval?

    public init(
        id: String,
        title: String,
        artist: String?,
        album: String?,
        trackNumber: Int?,
        discNumber: Int?,
        duration: TimeInterval?
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.duration = duration
    }
}
