import EnsembleDomain
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// A song described by plain values, as a Shared Playlist item stores it, with optional hints to exact copies.
/// Unknown values are nil, never 0 or 1. Values come from records other devices wrote, so numbers outside what a
/// library row can hold are treated as unknown: they can't form a merge key.
public struct TrackCopyQuery: Hashable, Sendable {
    /// Longer than any song; anything above is malformed.
    static let maxDurationMs = 86_400_000

    public let title: String
    /// The track artist, else the album artist, as `MergingProjection.trackIdentity` reads a `Track`.
    public let artist: String?
    public let album: String?
    public let trackNumber: Int?
    public let discNumber: Int?
    /// `floor(duration * 1000)`.
    public let durationMs: Int?
    public let plexServerID: String?
    public let plexRatingKey: String?
    public let appleCatalogID: String?
    public let appleLibraryID: String?

    public init(
        title: String,
        artist: String?,
        album: String?,
        trackNumber: Int?,
        discNumber: Int?,
        durationMs: Int?,
        plexServerID: String? = nil,
        plexRatingKey: String? = nil,
        appleCatalogID: String? = nil,
        appleLibraryID: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.trackNumber = trackNumber.flatMap { (1 ... Int(Int32.max)).contains($0) ? $0 : nil }
        self.discNumber = discNumber.flatMap { (1 ... Int(Int32.max)).contains($0) ? $0 : nil }
        self.durationMs = durationMs.flatMap { (1 ... Self.maxDurationMs).contains($0) ? $0 : nil }
        self.plexServerID = plexServerID
        self.plexRatingKey = plexRatingKey
        self.appleCatalogID = appleCatalogID
        self.appleLibraryID = appleLibraryID
    }

    /// The song as a `Track`, so it shares `trackIdentity` with library rows. Missing numbers become 0, which
    /// can't match, because `Track.init` would default the disc to 1. Milliseconds stay fractional seconds so
    /// the key's rounding sees half-second boundaries.
    var standIn: Track {
        Track(
            id: "",
            key: "",
            title: title,
            artistName: artist,
            albumName: album,
            trackNumber: trackNumber ?? 0,
            discNumber: discNumber ?? 0,
            duration: durationMs.map { TimeInterval($0) / 1000 } ?? 0
        )
    }

    /// The merge key, or nil when a field it needs is missing. A blank title has none: `Track` would call it
    /// "Unknown Track".
    public var identity: String? {
        guard EnsembleMergeIdentity.normalized(title) != nil else { return nil }
        return MergingProjection.trackIdentity(standIn)
    }
}
