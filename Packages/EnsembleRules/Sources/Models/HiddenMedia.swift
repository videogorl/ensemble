import EnsembleDomain
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public struct HiddenMediaSnapshot: Equatable, Sendable {
    public static let empty = HiddenMediaSnapshot(identities: [])

    public let identities: Set<HiddenMediaIdentity>

    public init(identities: Set<HiddenMediaIdentity>) {
        self.identities = identities
    }

    public func contains(_ identity: HiddenMediaIdentity) -> Bool {
        identities.contains(identity)
    }

    public func isHidden(_ track: Track) -> Bool {
        guard !identities.isEmpty, let sourceKey = track.sourceCompositeKey else { return false }
        if contains(.init(kind: .track, itemID: track.id, sourceCompositeKey: sourceKey)) { return true }
        if let albumID = track.albumRatingKey,
            contains(.init(kind: .album, itemID: albumID, sourceCompositeKey: sourceKey))
        {
            return true
        }
        if let artistID = track.artistRatingKey,
            contains(.init(kind: .artist, itemID: artistID, sourceCompositeKey: sourceKey))
        {
            return true
        }
        return false
    }

    public func isHidden(_ album: Album) -> Bool {
        guard let sourceKey = album.sourceCompositeKey else { return false }
        if contains(.init(kind: .album, itemID: album.id, sourceCompositeKey: sourceKey)) { return true }
        guard let artistID = album.artistRatingKey else { return false }
        return contains(.init(kind: .artist, itemID: artistID, sourceCompositeKey: sourceKey))
    }

    public func isAlbumHidden(ratingKey: String, sourceCompositeKey: String?) -> Bool {
        guard !identities.isEmpty, let sourceCompositeKey else { return false }
        return contains(.init(kind: .album, itemID: ratingKey, sourceCompositeKey: sourceCompositeKey))
    }

    public func isHidden(_ artist: Artist) -> Bool {
        HiddenMediaIdentity(artist).map(contains) ?? false
    }

    public func visibleTracks(_ tracks: [Track]) -> [Track] {
        identities.isEmpty ? tracks : tracks.filter { !isHidden($0) }
    }
}

extension HiddenMediaIdentity {
    public init?(_ track: Track) {
        guard let sourceKey = track.sourceCompositeKey, !sourceKey.isEmpty else { return nil }
        self.init(kind: .track, itemID: track.id, sourceCompositeKey: sourceKey)
    }

    public init?(_ album: Album) {
        guard let sourceKey = album.sourceCompositeKey, !sourceKey.isEmpty else { return nil }
        self.init(kind: .album, itemID: album.id, sourceCompositeKey: sourceKey)
    }

    public init?(_ artist: Artist) {
        guard let sourceKey = artist.sourceCompositeKey, !sourceKey.isEmpty else { return nil }
        self.init(kind: .artist, itemID: artist.id, sourceCompositeKey: sourceKey)
    }
}
