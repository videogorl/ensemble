import EnsembleDomain
import Foundation

extension Track {
    public var formattedDuration: String {
        MediaFormatters.trackClock(duration)
    }

    public func withRating(_ rating: Int) -> Track {
        copy(
            rating: rating,
            favoriteState: favoriteState == nil ? nil : MediaRating(rating: rating) == .favorite,
            useFavoriteStateOverride: favoriteState != nil
        )
    }

    public func withLocalFilePath(_ localFilePath: String?) -> Track {
        copy(
            localFilePath: localFilePath,
            useLocalFilePathOverride: true,
            downloadedQuality: localFilePath.flatMap {
                AudioQualityPreference.fileQuality(at: URL(fileURLWithPath: $0))
            },
            useDownloadedQualityOverride: true
        )
    }

    public func withThumbPath(_ thumbPath: String?) -> Track {
        copy(thumbPath: thumbPath, useThumbPathOverride: true)
    }

    private func copy(
        rating: Int? = nil,
        favoriteState: Bool? = nil,
        useFavoriteStateOverride: Bool = false,
        thumbPath: String? = nil,
        useThumbPathOverride: Bool = false,
        localFilePath: String? = nil,
        useLocalFilePathOverride: Bool = false,
        downloadedQuality: String? = nil,
        useDownloadedQualityOverride: Bool = false
    ) -> Track {
        Track(
            id: id,
            key: key,
            title: title,
            artistName: artistName,
            albumArtistName: albumArtistName,
            albumName: albumName,
            albumRatingKey: albumRatingKey,
            artistRatingKey: artistRatingKey,
            trackNumber: trackNumber,
            discNumber: discNumber,
            duration: duration,
            thumbPath: useThumbPathOverride ? thumbPath : self.thumbPath,
            fallbackThumbPath: fallbackThumbPath,
            fallbackRatingKey: fallbackRatingKey,
            streamKey: streamKey,
            streamId: streamId,
            localFilePath: useLocalFilePathOverride ? localFilePath : self.localFilePath,
            downloadedQuality: useDownloadedQualityOverride ? downloadedQuality : self.downloadedQuality,
            dateAdded: dateAdded,
            dateModified: dateModified,
            lastPlayed: lastPlayed,
            lastRatedAt: lastRatedAt,
            rating: rating ?? self.rating,
            favoriteState: useFavoriteStateOverride ? favoriteState : self.favoriteState,
            playCount: playCount,
            genres: genres,
            sourceCompositeKey: sourceCompositeKey,
            unavailableReason: unavailableReason,
            actionCapabilities: actionCapabilities
        )
    }
}
