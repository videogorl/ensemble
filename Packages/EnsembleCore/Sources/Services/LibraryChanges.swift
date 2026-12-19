import EnsembleSupport

/// Changes to locally stored library data that make shown rows stale:
/// downloads, metadata edits, and cleared caches. Their owners send events;
/// view models and services that show library data reload. The step 5 store's
/// own change feed is expected to replace this.
@MainActor
public final class LibraryChanges {
    public enum Event: Sendable, Hashable {
        case downloadsChanged
        case metadataChanged
        case libraryDataCleared
        case artworkCachesCleared
        /// The shown catalog changed: a sync with material changes, or an
        /// account or source change. Siri and Spotlight indexes rebuild.
        case catalogChanged
        /// Artwork for these rating keys is stale and should be fetched again.
        case artworkInvalidated(ratingKeys: Set<String>)
        /// Servers that were unreachable are available; failed artwork can retry.
        case artworkServersAvailable

        var invalidatesPlaylistCandidates: Bool {
            self == .catalogChanged || self == .libraryDataCleared || self == .downloadsChanged
        }
    }

    private let broadcast = Broadcast<Event>()
    /// Changes that invalidate cached Shared Playlist copies, even before observers receive the event.
    private(set) var playlistCandidateRevision: UInt64 = 0
    private(set) var catalogIndexRevision: UInt64 = 0
    public private(set) var artworkCacheRevision: UInt64 = 0

    public init() {}

    public func send(_ event: Event) {
        if event.invalidatesPlaylistCandidates {
            playlistCandidateRevision &+= 1
            catalogIndexRevision &+= 1
        } else if event == .metadataChanged {
            catalogIndexRevision &+= 1
        }
        if event == .artworkCachesCleared {
            artworkCacheRevision &+= 1
        }
        broadcast.send(event)
    }

    /// Events from now on.
    public func events() -> AsyncStream<Event> {
        broadcast.stream()
    }

    /// Rating keys of invalidated artwork, from now on.
    public func artworkInvalidations() -> AsyncCompactMapSequence<AsyncStream<Event>, Set<String>> {
        events().compactMap { event in
            guard case let .artworkInvalidated(ratingKeys) = event else { return nil }
            return ratingKeys
        }
    }

    /// Only the given events, from now on.
    public func events(_ kinds: Set<Event>) -> AsyncFilterSequence<AsyncStream<Event>> {
        events().filter { kinds.contains($0) }
    }
}
