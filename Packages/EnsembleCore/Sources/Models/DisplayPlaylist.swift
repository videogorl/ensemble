import EnsembleAPI
import EnsembleCloud
import EnsembleDomain
import EnsemblePersistence
import Foundation

/// Represents a playlist entry in the UI — either a single playlist or a merged group
/// of same-named playlists from different sources.
public struct DisplayPlaylist: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let isSmart: Bool
    public let playlists: [Playlist]

    /// Whether this entry represents multiple playlists merged together
    public var isMerged: Bool { playlists.count > 1 }

    public var editablePlaylists: [Playlist] { playlists.filter(\.supportsPlaylistEditing) }

    public var deletablePlaylists: [Playlist] { playlists.filter(\.supportsPlaylistDeletion) }

    /// The Shared Playlist this row stands for, if it is one.
    public var cloudPlaylistID: CloudPlaylistID? { primaryPlaylist.cloudPlaylistID }

    public var primaryPlaylist: Playlist { playlists[0] }

    public var artworkPlaylist: Playlist {
        artworkCandidates[0]
    }

    public var artworkCandidates: [Playlist] {
        let withArt = playlists.filter { $0.compositePath?.isEmpty == false }
        return withArt.isEmpty ? [primaryPlaylist] : withArt
    }

    public var summary: String? {
        playlists.lazy
            .compactMap { $0.summary?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    // MARK: - Aggregated Properties

    /// Sum of all constituent playlists' track counts
    public var trackCount: Int { playlists.reduce(0) { $0 + $1.trackCount } }

    /// Sum of all constituent playlists' durations
    public var duration: TimeInterval { playlists.reduce(0) { $0 + $1.duration } }

    /// Most recent dateAdded across all constituent playlists
    public var dateAdded: Date? { playlists.compactMap(\.dateAdded).max() }

    /// Most recent dateModified across all constituent playlists
    public var dateModified: Date? { playlists.compactMap(\.dateModified).max() }

    /// Most recent lastPlayed across all constituent playlists
    public var lastPlayed: Date? { playlists.compactMap(\.lastPlayed).max() }

    public var compositePath: String? { artworkPlaylist.compositePath }

    /// Source composite key from the primary playlist
    public var sourceCompositeKey: String? { primaryPlaylist.sourceCompositeKey }

    /// All constituent playlist source keys (for server name resolution)
    public var sourceKeys: [String] { playlists.compactMap(\.sourceCompositeKey) }

    // MARK: - Formatted Display

    /// Formatted total duration string
    public var formattedDuration: String {
        MediaFormatters.collectionDuration(duration)
    }

    // MARK: - Initialization

    public init(id: String, title: String, isSmart: Bool, playlists: [Playlist]) {
        self.id = id
        self.title = title
        self.isSmart = isSmart
        self.playlists = playlists
    }

    // MARK: - Factory Methods

    /// Wraps a single playlist as a non-merged DisplayPlaylist
    public static func single(_ playlist: Playlist) -> DisplayPlaylist {
        DisplayPlaylist(
            id: playlist.cloudPlaylistID != nil
                ? "cloud:\(playlist.id)" : "single:\(playlist.id):\(playlist.sourceCompositeKey ?? "")",
            title: playlist.title,
            isSmart: playlist.isSmart,
            playlists: [playlist]
        )
    }

    /// Creates a merged DisplayPlaylist from multiple same-named playlists
    public static func merged(title: String, isSmart: Bool, playlists: [Playlist]) -> DisplayPlaylist {
        DisplayPlaylist(
            id: "merged:\(title):\(isSmart)",
            title: title,
            isSmart: isSmart,
            playlists: playlists
        )
    }

    // MARK: - Grouping Helpers

    /// Groups playlists into DisplayPlaylist entries based on merge toggle.
    /// When merge is enabled, playlists with the same normalized title and grouping kind are grouped.
    /// Mutability does not affect grouping; regular and smart classification remains semantic.
    /// When merge is disabled, each playlist becomes its own DisplayPlaylist.
    /// The input order is preserved — the first occurrence of each group key
    /// determines the group's position in the output. A Shared Playlist is a different type
    /// from every source playlist and from every other Shared Playlist, so it always gets
    /// its own row, merging on or off; those rows follow the grouped source playlists.
    public static func group(
        _ playlists: [Playlist],
        merge: Bool,
        preferences: EnsembleMergingPreferences = .default
    ) -> [DisplayPlaylist] {
        guard merge else {
            return playlists.map { .single($0) }
        }
        let shared = playlists.filter { $0.cloudPlaylistID != nil }
        let sourcePlaylists = shared.isEmpty ? playlists : playlists.filter { $0.cloudPlaylistID == nil }

        return PlexPlaylistMergeRules.grouped(
            sourcePlaylists,
            title: \.title,
            isSmart: \.isSmartForPlaylistGrouping
        ).map { group in
            let playlists = preferences.ordered(group, sourceKey: \.sourceCompositeKey)
            if playlists.count == 1 {
                return .single(playlists[0])
            }
            return .merged(
                title: playlists[0].title,
                isSmart: playlists.contains(where: \.isSmart),
                playlists: playlists
            )
        } + shared.map { .single($0) }
    }

    public static func sections(
        _ sorted: [DisplayPlaylist],
        by grouping: PlaylistGrouping,
        now: Date,
        calendar: Calendar
    ) -> [PlaylistSection] {
        guard !sorted.isEmpty else { return [] }
        let bucket: (DisplayPlaylist) -> PlaylistSection.Bucket
        switch grouping {
        case .none: return [PlaylistSection(id: "all", title: nil, rows: sorted)]
        case .type: bucket = { $0.typeBucket }
        case .dateAdded: bucket = { .date($0.dateAdded, now: now, calendar: calendar) }
        case .dateModified: bucket = { .date($0.dateModified, now: now, calendar: calendar) }
        case .lastPlayed: bucket = { .date($0.lastPlayed, now: now, calendar: calendar) }
        }
        var buckets: [PlaylistSection.Bucket: [DisplayPlaylist]] = [:]
        for row in sorted { buckets[bucket(row), default: []].append(row) }
        return buckets.keys.sorted().map { key in
            PlaylistSection(id: key.id, title: key.title(calendar: calendar), rows: buckets[key] ?? [])
        }
    }

    private var typeBucket: PlaylistSection.Bucket {
        if cloudPlaylistID != nil { return .shared }
        if isSmart { return .smart }
        let types = Set(playlists.compactMap { MediaSourceIdentity.sourceType(from: $0.sourceCompositeKey) })
        return types == [.appleMusic] ? .appleMusic : .playlists
    }

    /// What a playlist opened from outside the app (Spotlight, a link, a pin, a saved shortcut) lands on, as the playlist
    /// list shows it: the playlist's visible group when merging is on (merged or a single visible copy, even if this very
    /// copy is hidden and the list leads with another), the playlist itself when merging is off and it is visible. Nil
    /// when nothing visible stands for it, so a hidden copy is never opened.
    public static func displayedGroup(
        for playlist: Playlist,
        among visible: [Playlist],
        preferences: EnsembleMergingPreferences
    ) -> DisplayPlaylist? {
        guard playlist.cloudPlaylistID == nil else { return nil }
        let visible = visible.filter { $0.cloudPlaylistID == nil }
        guard preferences.isEnabled, preferences.mergePlaylists else {
            return visible.first { $0.sourceScopedID == playlist.sourceScopedID }.map(single)
        }
        let key = PlexPlaylistMergeRules.key(title: playlist.title, isSmart: playlist.isSmartForPlaylistGrouping)
        return group(visible, merge: true, preferences: preferences).first {
            PlexPlaylistMergeRules.key(title: $0.title, isSmart: $0.isSmart) == key
        }
    }

    /// Detects playlist titles that exist on multiple servers (name collisions).
    /// Scoped by isSmart so smart and regular playlists are checked independently.
    /// Returns a set of titles that have name collisions.
    public static func detectNameCollisions(_ playlists: [Playlist]) -> Set<String> {
        // Group by (title, isSmart), then check if any group has 2+ distinct source keys
        var groups: [String: (title: String, sourceKeys: Set<String>)] = [:]

        for playlist in playlists where playlist.cloudPlaylistID == nil {
            let groupKey = PlexPlaylistMergeRules.key(
                title: playlist.title,
                isSmart: playlist.isSmartForPlaylistGrouping
            )
            let sourceKey = playlist.sourceCompositeKey ?? ""
            if groups[groupKey] == nil {
                groups[groupKey] = (playlist.title, [])
            }
            groups[groupKey]?.sourceKeys.insert(sourceKey)
        }

        var collisionTitles = Set<String>()
        for group in groups.values where group.sourceKeys.count > 1 {
            collisionTitles.insert(group.title)
        }
        return collisionTitles
    }

    /// Case-, diacritic-, width-, and whitespace-insensitive playlist identity.
    public static func normalizedTitle(_ title: String) -> String {
        PlexPlaylistMergeRules.normalizedTitle(title)
    }

    /// Round-robin interleaves tracks from multiple playlists.
    /// Alternates one track from each source; when a source runs out, continues with remaining.
    public static func interleave(_ trackSets: [[Track]]) -> [Track] {
        PlexPlaylistMergeRules.interleaved(trackSets)
    }

    /// Resolves this display playlist's cached tracks while preserving constituent playlist order.
    public func resolvedTracks(using playlistRepository: PlaylistRepositoryProtocol) async throws -> [Track] {
        try await Self.resolvedTracks(for: playlists, using: playlistRepository)
    }

    /// Like `resolvedTracks`, with the playlist each song came from. One read of the cached bodies gives both:
    /// the tracks are the rows linked to a track, the origins come from every row.
    public func resolvedTracksWithOrigins(
        using playlistRepository: PlaylistRepositoryProtocol
    ) async throws -> (tracks: [Track], origins: PlaylistQueueOrigins) {
        try await Self.resolvedTracksWithOrigins(for: playlists, title: title, using: playlistRepository)
    }

    // The bodies belong to the main-queue context, so they are read on the main actor here and in the two below.
    // Read on another thread they crash, which the Stats menu preload did on the Playlists list.
    @MainActor
    public static func resolvedTracksWithOrigins(
        for playlists: [Playlist],
        title: String,
        using playlistRepository: PlaylistRepositoryProtocol
    ) async throws -> (tracks: [Track], origins: PlaylistQueueOrigins) {
        let bodies = try await cachedBodies(for: playlists, using: playlistRepository)
        return resolvedTracksWithOrigins(from: bodies, title: title)
    }

    /// The same from bodies a caller already read.
    public static func resolvedTracksWithOrigins(
        from bodies: [CDPlaylist],
        title: String
    ) -> (tracks: [Track], origins: PlaylistQueueOrigins) {
        var trackSets: [[Track]] = []
        var stored: [(playlist: Playlist, items: [PlaylistItem])] = []
        for body in bodies {
            let memberships = body.playlistItemsArray
            let items = memberships.map(PlaylistItem.init(from:))
            trackSets.append(zip(memberships, items).filter { $0.0.track != nil }.map { $0.1.track })
            stored.append((Playlist(from: body), items))
        }
        return (interleave(trackSets), PlaylistQueueOrigins(title: title, playlists: stored))
    }

    /// Resolves every cached membership, including tracks whose library is not synced
    /// (as unavailable placeholders), so a playlist shows all of its songs.
    public func resolvedItems(using playlistRepository: PlaylistRepositoryProtocol) async throws -> [PlaylistItem] {
        try await Self.resolvedItems(for: playlists, using: playlistRepository)
    }

    /// Resolves cached tracks for playlists with proven source ownership, batching
    /// source-scoped lookups before interleaving. Legacy unscoped entries are skipped
    /// because a provider-local playlist ID is not globally unique.
    @MainActor
    public static func resolvedTracks(
        for playlists: [Playlist],
        using playlistRepository: PlaylistRepositoryProtocol
    ) async throws -> [Track] {
        let cachedPlaylists = try await cachedBodies(for: playlists, using: playlistRepository)
        return interleave(cachedPlaylists.map { $0.tracksArray.map { Track(from: $0) } })
    }

    /// For the tvOS playlist screen only: like `resolvedTracks`, but keeps memberships whose track is outside the
    /// synced libraries (as unavailable placeholders), so a playlist shows all of its songs.
    @MainActor
    public static func resolvedItems(
        for playlists: [Playlist],
        using playlistRepository: PlaylistRepositoryProtocol
    ) async throws -> [PlaylistItem] {
        let cachedPlaylists = try await cachedBodies(for: playlists, using: playlistRepository)
        return PlexPlaylistMergeRules.interleaved(cachedPlaylists.map { $0.playlistItemsArray.map(PlaylistItem.init(from:)) })
    }

    private static func cachedBodies(
        for playlists: [Playlist],
        using playlistRepository: PlaylistRepositoryProtocol
    ) async throws -> [CDPlaylist] {
        guard !playlists.isEmpty else { return [] }

        let references = playlists.compactMap { playlist -> SourceScopedArtworkReference? in
            guard let sourceCompositeKey = playlist.sourceCompositeKey else { return nil }
            return SourceScopedArtworkReference(
                ratingKey: playlist.id,
                sourceCompositeKey: sourceCompositeKey
            )
        }
        let playlistsByReference = references.isEmpty
            ? [:]
            : try await playlistRepository.fetchPlaylistBodies(forReferences: references)

        var cached: [CDPlaylist] = []
        cached.reserveCapacity(playlists.count)
        for playlist in playlists {
            guard let sourceCompositeKey = playlist.sourceCompositeKey else { continue }
            let reference = SourceScopedArtworkReference(
                ratingKey: playlist.id,
                sourceCompositeKey: sourceCompositeKey
            )
            if let cachedPlaylist = playlistsByReference[reference.lookupKey] {
                cached.append(cachedPlaylist)
            }
        }
        return cached
    }
}

public struct PlaylistSection: Identifiable, Equatable {
    public let id: String
    public let title: String?
    public let rows: [DisplayPlaylist]

    enum Bucket: Hashable, Comparable {
        case shared, smart, playlists, appleMusic
        case today, past7Days, past30Days
        case month(year: Int, month: Int)
        case noDate

        static func date(_ date: Date?, now: Date, calendar: Calendar) -> Bucket {
            guard let date else { return .noDate }
            let startOfToday = calendar.startOfDay(for: now)
            if date >= startOfToday { return .today }
            if let start = calendar.date(byAdding: .day, value: -7, to: startOfToday), date >= start {
                return .past7Days
            }
            if let start = calendar.date(byAdding: .day, value: -30, to: startOfToday), date >= start {
                return .past30Days
            }
            let parts = calendar.dateComponents([.year, .month], from: date)
            return .month(year: parts.year ?? 0, month: parts.month ?? 0)
        }

        private var rank: (Int, Int) {
            switch self {
            case .shared: (0, 0)
            case .smart: (1, 0)
            case .playlists: (2, 0)
            case .appleMusic: (3, 0)
            case .today: (6, 0)
            case .past7Days: (7, 0)
            case .past30Days: (8, 0)
            case let .month(year, month): (9, -(year * 12 + month))
            case .noDate: (10, 0)
            }
        }

        static func < (lhs: Bucket, rhs: Bucket) -> Bool { lhs.rank < rhs.rank }

        var id: String {
            switch self {
            case let .month(year, month): "month-\(year)-\(month)"
            default: String(describing: self)
            }
        }

        func title(calendar: Calendar) -> String {
            switch self {
            case .shared: "Shared Playlists"
            case .smart: "Smart Playlists"
            case .playlists: "Playlists"
            case .appleMusic: "Apple Music"
            case .today: "Today"
            case .past7Days: "Past 7 Days"
            case .past30Days: "Past 30 Days"
            case .noDate: "No Date"
            case let .month(year, month):
                calendar.date(from: DateComponents(year: year, month: month, day: 1)).map {
                    var style = Date.FormatStyle(
                        date: .omitted, time: .omitted, calendar: calendar, timeZone: calendar.timeZone
                    )
                    .month(.wide).year()
                    style.locale = calendar.locale ?? .current
                    return $0.formatted(style)
                } ?? "\(year)"
            }
        }
    }
}
