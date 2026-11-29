#if os(iOS)
import Intents

extension INPlayMediaIntent {
    public var ensembleSiriPlaybackFields: SiriPlaybackIntentFields {
        let search = mediaSearch
        return SiriPlaybackIntentFields(
            mediaItemTitle: mediaItems?.first?.title,
            mediaItemIdentifier: mediaItems?.first?.identifier,
            mediaItemKind: mediaItems?.first?.type.ensembleSiriKindHint ?? .unknown,
            mediaContainerTitle: mediaContainer?.title,
            mediaContainerIdentifier: mediaContainer?.identifier,
            mediaContainerKind: mediaContainer?.type.ensembleSiriKindHint ?? .unknown,
            searchMediaName: search?.mediaName,
            searchArtistName: search?.artistName,
            searchAlbumName: search?.albumName,
            searchGenreName: search?.genreNames?.first,
            searchMoodName: search?.moodNames?.first,
            searchMediaIdentifier: search?.mediaIdentifier,
            searchKind: search?.mediaType.ensembleSiriKindHint ?? .unknown,
            playShuffled: playShuffled,
            queueLocation: playbackQueueLocation.ensembleSiriQueueLocation,
            repeatMode: playbackRepeatMode.ensembleSiriRepeat
        )
    }
}

extension INPlaybackQueueLocation {
    /// `nil` when Siri named no location; callers treat that as `now`.
    public var ensembleSiriQueueLocation: SiriPlaybackQueueLocation? {
        switch self {
        case .now: return .now
        case .next: return .next
        case .later: return .later
        default: return nil
        }
    }
}

extension INPlaybackRepeatMode {
    /// `nil` when Siri asked for no repeat change.
    public var ensembleSiriRepeat: SiriPlaybackRepeat? {
        switch self {
        case .none: return .off
        case .all: return .all
        case .one: return .one
        default: return nil
        }
    }
}

extension INMediaItemType {
    public var ensembleSiriKindHint: SiriPlaybackIntentKindHint {
        switch self {
        case .song:
            return .track
        case .album:
            return .album
        case .artist:
            return .artist
        case .playlist:
            return .playlist
        default:
            return .unknown
        }
    }
}
#endif
