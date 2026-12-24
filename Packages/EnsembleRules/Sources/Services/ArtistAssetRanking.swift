import EnsembleDomain
import Foundation

public enum ArtistAssetRanking {
    public static func searchNames(
        storedName: String?,
        artistName: String?,
        albumArtistName: String?
    ) -> (primary: String?, secondary: String?) {
        let primary = nonEmptyTrimmed(storedName) ?? nonEmptyTrimmed(artistName)
        let secondary = nonEmptyTrimmed(albumArtistName).flatMap { candidate -> String? in
            let normalizedCandidate = DisplayArtist.normalizedName(candidate)
            guard !normalizedCandidate.isEmpty,
                normalizedCandidate != "various artists",
                normalizedCandidate != primary.map(DisplayArtist.normalizedName)
            else { return nil }
            return candidate
        }
        return (primary, secondary)
    }

    public static func matching(_ artists: [Artist], normalizedName: String) -> [Artist] {
        var seenIDs = Set<String>()
        return artists.filter {
            DisplayArtist.normalizedName($0.name) == normalizedName && seenIDs.insert($0.sourceScopedID).inserted
        }
    }

    public static func ordered(
        _ artists: [Artist],
        preferences: EnsembleMergingPreferences,
        preferredFallbackSourceKey: String?
    ) -> [Artist] {
        let ranked = artists.enumerated().map {
            offset, artist -> (offset: Int, artist: Artist, rank: Int, isFallbackSource: Bool) in
            (
                offset,
                artist,
                preferences.rank(for: artist.sourceCompositeKey),
                artist.sourceCompositeKey == preferredFallbackSourceKey
            )
        }
        return ranked.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.isFallbackSource != rhs.isFallbackSource { return lhs.isFallbackSource }
            return lhs.offset < rhs.offset
        }.map(\.artist)
    }

    public static func backdropPaths(for artist: Artist) -> [String] {
        [artist.artPath, artist.thumbPath].compactMap { $0 }.filter { !$0.isEmpty }
    }

    public static func nonEmptyTrimmed(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else { return nil }
        return trimmed
    }
}
