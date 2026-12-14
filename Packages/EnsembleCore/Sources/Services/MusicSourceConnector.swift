import EnsemblePersistence
import EnsembleAPI
import Foundation

public struct LibrarySyncResult: Sendable, Equatable {
    public let changedArtists: Int
    public let changedAlbums: Int
    public let changedTracks: Int
    public let changedGenres: Int
    public let removedArtists: Int
    public let removedAlbums: Int
    public let removedTracks: Int
    public let removedTrackRatingKeys: Set<String>
    public let removedGenres: Int
    /// The writer ignored the whole batch because a newer pass had already committed: nothing changed.
    public let rejectedAsStale: Bool

    public init(
        changedArtists: Int = 0,
        changedAlbums: Int = 0,
        changedTracks: Int = 0,
        changedGenres: Int = 0,
        removedArtists: Int = 0,
        removedAlbums: Int = 0,
        removedTracks: Int = 0,
        removedTrackRatingKeys: Set<String> = [],
        removedGenres: Int = 0,
        rejectedAsStale: Bool = false
    ) {
        self.changedArtists = changedArtists
        self.changedAlbums = changedAlbums
        self.changedTracks = changedTracks
        self.changedGenres = changedGenres
        self.removedArtists = removedArtists
        self.removedAlbums = removedAlbums
        self.removedTracks = removedTracks
        self.removedTrackRatingKeys = removedTrackRatingKeys
        self.removedGenres = removedGenres
        self.rejectedAsStale = rejectedAsStale
    }

    /// Whether rows that name things (artists, albums, tracks) were written, which is what past plays'
    /// names follow. Genres are left out: they are reported on every full read.
    public var changedNames: Bool { changedArtists > 0 || changedAlbums > 0 || changedTracks > 0 }

    public var hasMaterialChanges: Bool {
        changedArtists > 0 || changedAlbums > 0 || changedTracks > 0 || changedGenres > 0 ||
        removedArtists > 0 || removedAlbums > 0 || removedTracks > 0 || removedGenres > 0
    }
}

public struct PlaylistSyncResult: Sendable, Equatable {
    public let changedPlaylists: Int
    public let removedPlaylists: Int
    /// Playlists whose body was needed and could not be read or proven complete. Their stored rows and
    /// dates are untouched, so the next pass tries them again; the pass is partial until this is empty.
    public let unresolvedPlaylists: [String]
    /// The writer ignored the whole batch because a newer list read had already committed. Nothing was
    /// written and no cursor moved; a caller that needs its read applied must read again.
    public let rejectedAsStale: Bool

    public init(
        changedPlaylists: Int = 0, removedPlaylists: Int = 0, unresolvedPlaylists: [String] = [], rejectedAsStale: Bool = false
    ) {
        self.changedPlaylists = changedPlaylists
        self.removedPlaylists = removedPlaylists
        self.unresolvedPlaylists = unresolvedPlaylists
        self.rejectedAsStale = rejectedAsStale
    }

    public var isPartial: Bool { !unresolvedPlaylists.isEmpty }

    public var hasMaterialChanges: Bool {
        changedPlaylists > 0 || removedPlaylists > 0
    }
}

/// Normalized Feed result that preserves successful sections while identifying failed ones.
public struct MusicSourceHubFetchResult: Sendable, Equatable {
    public let hubs: [Hub]
    public let failedSemanticKinds: Set<HubSemanticKind>

    public init(hubs: [Hub], failedSemanticKinds: Set<HubSemanticKind> = []) {
        self.hubs = hubs
        self.failedSemanticKinds = failedSemanticKinds
    }
}

/// Resolves source-owned playback without coupling sync callers to transport details.
public protocol MusicSourcePlaybackResolving: Sendable {
    func getStreamURL(
        for trackRatingKey: String,
        trackStreamKey: String?,
        quality: StreamingQuality,
        metadataDurationSeconds: Double?
    ) async throws -> StreamResolution
}

/// Resolves endpoint-independent playback decisions and download URLs when supported.
public protocol MusicSourceTwoPhasePlaybackResolving: MusicSourcePlaybackResolving {
    func makeStreamDecision(
        for trackRatingKey: String,
        trackStreamKey: String?,
        quality: StreamingQuality,
        metadataDurationSeconds: Double?,
        startTime: TimeInterval,
        forceTranscode: Bool
    ) async throws -> StreamDecision

    func assembleStreamResolution(from decision: StreamDecision) async throws -> StreamResolution

    func getDownloadURL(
        for trackRatingKey: String,
        trackStreamKey: String?,
        quality: StreamingQuality
    ) async throws -> URL
}

/// Describes shared cache reconciliation requested by a successful provider rating mutation.
public struct MusicSourceRatingMutationEffects: Sendable, Equatable {
    public let shouldRefreshPlaylists: Bool
    public let shouldReconcileFavoriteDownloads: Bool

    public init(
        shouldRefreshPlaylists: Bool,
        shouldReconcileFavoriteDownloads: Bool
    ) {
        self.shouldRefreshPlaylists = shouldRefreshPlaylists
        self.shouldReconcileFavoriteDownloads = shouldReconcileFavoriteDownloads
    }

    public static let none = MusicSourceRatingMutationEffects(
        shouldRefreshPlaylists: false,
        shouldReconcileFavoriteDownloads: false
    )

    public static let refreshPlaylistsAndFavoriteDownloads = MusicSourceRatingMutationEffects(
        shouldRefreshPlaylists: true,
        shouldReconcileFavoriteDownloads: true
    )
}

/// Applies the provider's normalized favorite/rating mutation.
public protocol MusicSourceRatingMutating: Sendable {
    func rateTrack(_ track: Track, rating: Int?) async throws -> MusicSourceRatingMutationEffects
}

/// Applies ratings to source-owned collections.
public protocol MusicSourceCollectionRatingMutating: Sendable {
    func rateCollection(ratingKey: String, rating: Int?) async throws
}

/// Applies provider-owned playlist mutations after shared source and permission validation.
public protocol MusicSourcePlaylistMutating: Sendable {
    func createPlaylist(title: String, tracks: [Track]) async throws -> Playlist?
    func addTracks(_ tracks: [Track], to playlistID: String) async throws -> Int
    func renamePlaylist(_ playlistID: String, title: String) async throws
    func editPlaylistDetails(_ playlistID: String, _ edit: PlaylistDetailsEdit) async throws
    func deletePlaylist(_ playlistID: String) async throws
    func replacePlaylistContents(_ playlistID: String, tracks: [Track]) async throws
    func editPlaylistItems(
        _ playlistID: String,
        originalItems: [PlaylistItem],
        editedItems: [PlaylistItem]
    ) async throws
}

extension MusicSourcePlaylistMutating {
    public func editPlaylistDetails(_ playlistID: String, _ edit: PlaylistDetailsEdit) async throws {
        throw PlaylistMutationError.detailsUnsupported
    }
}

/// Reconciles a provider whose playlist reads may lag behind accepted mutations.
public protocol MusicSourcePlaylistReconciling: MusicSourcePlaylistMutating {
    /// Reads one playlist; nil while the read does not yet show `minimumTrackCount` tracks and every
    /// required one. The caller hands the batch to `LibraryWriter`.
    func reconcilePlaylist(
        id: String,
        minimumTrackCount: Int,
        requiredTracks: [Track]
    ) async throws -> PlaylistBatch?
}

extension MusicSourcePlaylistMutating {
    public func editPlaylistItems(
        _ playlistID: String,
        originalItems _: [PlaylistItem],
        editedItems: [PlaylistItem]
    ) async throws {
        try await replacePlaylistContents(playlistID, tracks: editedItems.map(\.track))
    }
}

/// Reports playback state through the exact provider that supplied a track.
public protocol MusicSourcePlaybackReporting: Sendable {
    func reportTimeline(ratingKey: String, key: String, state: String, time: Int, duration: Int) async throws
    func scrobble(ratingKey: String) async throws
}

/// Opt-in lookup for source-owned artists not present in the local library.
public protocol MusicSourceArtistResolving: Sendable {
    func getArtist(artistKey: String?, name: String?) async throws -> Artist?
}

public protocol MusicSourceArtistAssetProviding: Sendable {
    func getArtistBackdrop(artistKey: String) async throws -> (name: String, path: String)?
    func getArtistArtworkPaths(artistKey: String, limit: Int) async -> [String]
}

/// Loads provider-owned collection relationships and Get Info metadata.
public protocol MusicSourceDetailProviding: Sendable {
    func getAlbumTracks(albumKey: String) async throws -> [Track]
    func getArtistAlbums(artistKey: String) async throws -> [Album]
    func getArtistTracks(artistKey: String) async throws -> [Track]
    func getArtistDetail(artistKey: String) async throws -> ArtistDetail?
    func getAlbumDetail(albumKey: String) async throws -> AlbumDetail?
    func getSimilarAlbums(albumKey: String) async throws -> [Album]
}

/// Loads transient source-owned file metadata for Get Info and file export surfaces.
public protocol MusicSourceFileInfoProviding: Sendable {
    func getAudioFileInfo(trackID: String) async throws -> AudioFileInfo?
    func getAlbumFolderPath(albumID: String) async throws -> String?
}

/// Provider-neutral lyrics stream metadata used by the shared lyrics cache/parser.
public struct MusicSourceLyricsAsset: Sendable, Equatable {
    public let id: String
    public let key: String
    public let codec: String?
    public let format: String?
    public let provider: String?
    public let file: String?
    public let isTimed: Bool
    public let isLocalMedia: Bool

    public init(
        id: String,
        key: String,
        codec: String?,
        format: String?,
        provider: String?,
        file: String?,
        isTimed: Bool,
        isLocalMedia: Bool
    ) {
        self.id = id
        self.key = key
        self.codec = codec
        self.format = format
        self.provider = provider
        self.file = file
        self.isTimed = isTimed
        self.isLocalMedia = isLocalMedia
    }
}

/// Track metadata and prioritized lyrics assets returned by a source.
public struct MusicSourceLyricsMetadata: Sendable, Equatable {
    public let title: String
    public let dateModified: Date?
    public let normalAssets: [MusicSourceLyricsAsset]
    public let chordCandidateAssets: [MusicSourceLyricsAsset]

    public init(
        title: String,
        dateModified: Date?,
        normalAssets: [MusicSourceLyricsAsset],
        chordCandidateAssets: [MusicSourceLyricsAsset]
    ) {
        self.title = title
        self.dateModified = dateModified
        self.normalAssets = normalAssets
        self.chordCandidateAssets = chordCandidateAssets
    }
}

/// Discovers and fetches lyrics without exposing provider API models to shared UI services.
public protocol MusicSourceLyricsProviding: Sendable {
    func getLyricsMetadata(trackID: String) async throws -> MusicSourceLyricsMetadata?
    func getLyricsContent(asset: MusicSourceLyricsAsset, raw: Bool) async throws -> String?
}

/// Supplies source-native recommendations for Ensemble autoplay.
public protocol MusicSourceRadioProviding: Sendable {
    func getRecommendedTracks(basedOn track: Track, limit: Int) async -> [Track]?
}

/// Supplies the source's own measure of which tracks sound alike, for Smart Shuffle.
public protocol MusicSourceSimilarityProviding: Sendable {
    /// The tracks of the same library nearest to the track with this `Track.id`, by `Track.id`, with the
    /// source's distance to each (0 is identical).
    func nearestTracks(toTrackId trackId: String, limit: Int) async throws -> [String: Double]
}

/// One play a source remembers, normalized for the listening log.
public struct ListeningHistoryEntry: Sendable, Equatable {
    /// Unique across sources and stable across reads, so a repeat import cannot duplicate it.
    public let id: String
    /// The source's id for the track (`Track.id`) when the play still names a library item.
    public let trackKey: String?
    public let title: String
    public let artistName: String?
    public let albumName: String?
    public let playedAt: Date
    public let origin: ListenOrigin
    /// The source's id for the device that played it, resolved by `MusicSourceListeningDevicesProviding`.
    public let deviceID: String?

    public init(
        id: String,
        trackKey: String?,
        title: String,
        artistName: String?,
        albumName: String?,
        playedAt: Date,
        origin: ListenOrigin,
        deviceID: String? = nil
    ) {
        self.deviceID = deviceID
        self.id = id
        self.trackKey = trackKey
        self.title = title
        self.artistName = artistName
        self.albumName = albumName
        self.playedAt = playedAt
        self.origin = origin
    }
}

/// One checked page of a source's play history, oldest first.
public struct ListeningHistoryPage: Sendable, Equatable {
    public let entries: [ListeningHistoryEntry]
    /// Where the next page starts; nil when the source has nothing more after this page.
    public let nextOffset: Int?
    /// The oldest and newest play time this page covered, including plays it left out as not the
    /// user's or not music. A cursor may move up to `coveredThrough` once the entries are stored.
    public let coveredFrom: Date?
    public let coveredThrough: Date?
    /// The account the rows belong to, when the source could tell. The importer remembers it and
    /// refuses a later page for another account.
    public let account: String?

    public init(
        entries: [ListeningHistoryEntry],
        nextOffset: Int?,
        coveredFrom: Date?,
        coveredThrough: Date?,
        account: String? = nil
    ) {
        self.entries = entries
        self.nextOffset = nextOffset
        self.coveredFrom = coveredFrom
        self.coveredThrough = coveredThrough
        self.account = account
    }
}

/// A device a source's plays can name, with the platform spelled the way Ensemble records its own.
public struct ListeningDevice: Sendable, Equatable {
    public let name: String?
    public let platform: String?

    public init(name: String?, platform: String?) {
        self.name = name.flatMap(Self.clean)
        self.platform = platform.flatMap(Self.clean).map(Self.normalizedPlatform)
    }

    private static func clean(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Sources spell Apple platforms differently ("macos", "Mac OS X"); the recorder's labels win.
    static func normalizedPlatform(_ platform: String) -> String {
        switch platform.lowercased().replacingOccurrences(of: " ", with: "") {
        case "ios": "iOS"
        case "ipados": "iPadOS"
        case "macos", "macosx": "macOS"
        case "watchos": "watchOS"
        case "tvos": "tvOS"
        default: platform
        }
    }
}

/// Optional: a source whose history rows name a device it can describe. Read once per import run;
/// a failure means plays import without device information.
public protocol MusicSourceListeningDevicesProviding: Sendable {
    /// Devices by the id history entries carry in `ListeningHistoryEntry.deviceID`.
    func fetchListeningDevices() async throws -> [String: ListeningDevice]
}

/// Optional: a source that remembers plays made outside Ensemble.
public protocol MusicSourceListeningHistoryProviding: Sendable {
    /// The signed-in user's plays on or after `since` (all when nil), oldest first, one bounded
    /// page from `offset`. `expectedAccount` is the account earlier pages belonged to; a page for
    /// anyone else, or one that cannot be attributed, throws. A failed or inconsistent read
    /// throws; it never returns a partial page as if it were complete.
    func fetchListeningHistory(
        since: Date?,
        offset: Int,
        limit: Int,
        expectedAccount: String?
    ) async throws -> ListeningHistoryPage
}

/// One song's running play count as the source reports it, read in a library pass.
public struct PlayCountObservation: Sendable, Equatable {
    public let trackKey: String
    public let title: String
    public let artistName: String?
    public let albumName: String?
    public let playCount: Int
    public let lastPlayedAt: Date?
}

extension LibraryBatch {
    /// The counts this pass actually read. A song the pass could not read, or one with no count, is
    /// left out so its stored count stays the baseline.
    var playCountObservations: [PlayCountObservation] {
        guard isFullMetadataPass else { return [] }
        return tracks.compactMap { track in
            guard !tracksWithoutPlayHistory.contains(track.ratingKey),
                  let count = track.playCount, count >= 0 else { return nil }
            return PlayCountObservation(
                trackKey: track.ratingKey, title: track.title, artistName: track.artistName,
                albumName: track.albumName, playCount: count, lastPlayedAt: track.lastPlayed
            )
        }
    }
}

/// Optional: a source that keeps only a running play count per song, with no play history, and
/// reports it in its library passes. `ListeningPlayCountImporter` turns a rise in the count between
/// passes into listens.
public protocol MusicSourcePlayCountReporting: Sendable {}

/// The converged result of adding a catalog item to its source library.
public enum MusicSourceLibraryAddOutcome: Sendable, Equatable {
    case added
    case alreadyPresent
}

/// A connected music service. It reads from and changes the remote service;
/// `LibraryWriter` applies what it returns to the store.
public protocol MusicSourceConnector: Sendable {
    var sourceIdentifier: MusicSourceIdentifier { get }

    /// Reads the library into a batch for `LibraryWriter`: the whole library when `plan.since` is nil,
    /// otherwise what changed, plus an inventory only when the source proved it complete. A failed,
    /// partial or cancelled read throws or omits the inventory; it never reports a partial one.
    func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch

    /// Reads every playlist header of the source's playlist scope (once per server for Plex, not per
    /// library). The list carries an inventory only when the connector proved it complete; a failed,
    /// partial or cancelled read throws or omits it, and never reports a partial one.
    func fetchPlaylistHeaders() async throws -> PlaylistHeaderList

    /// Reads the complete membership of the listed playlists. A playlist whose read failed or cannot be
    /// proven complete is left out, so `LibraryWriter` keeps its stored body. A complete read of an
    /// empty playlist returns an entry with an empty body.
    func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry]

    /// Fetch source-owned Feed sections already normalized to Ensemble's hub model.
    func getHomeHubs(limit: Int) async throws -> [Hub]

    /// Fetch normalized Feed sections plus any individual section failures.
    func getHomeHubResult(limit: Int) async throws -> MusicSourceHubFetchResult

    /// Get an artwork URL
    func getArtworkURL(path: String?, size: Int) async throws -> URL?
}

/// A change hint from a live channel (the Plex WebSocket today).
public struct LibraryChangeHint: Hashable, Sendable {
    public enum Kind: Sendable { case artist, album, track }

    public let itemID: String
    public let kind: Kind
    public let isDeleted: Bool

    public init(itemID: String, kind: Kind, isDeleted: Bool) {
        self.itemID = itemID
        self.kind = kind
        self.isDeleted = isDeleted
    }
}

/// Turns live-channel hints into a delta. A delta never deletes; a deletion
/// hint only marks the inventory due (the caller does that).
public protocol MusicSourceChangeFetching: MusicSourceConnector {
    func fetchChanges(_ hints: Set<LibraryChangeHint>) async throws -> LibraryBatch
}

extension MusicSourceConnector {
    public func getHomeHubs(limit: Int) async throws -> [Hub] { [] }
    public func getHomeHubResult(limit: Int) async throws -> MusicSourceHubFetchResult {
        MusicSourceHubFetchResult(hubs: try await getHomeHubs(limit: limit))
    }
}

extension MusicSourceDetailProviding {
    public func getArtistDetail(artistKey: String) async throws -> ArtistDetail? { nil }
    public func getAlbumDetail(albumKey: String) async throws -> AlbumDetail? { nil }
    public func getSimilarAlbums(albumKey: String) async throws -> [Album] { [] }
}
