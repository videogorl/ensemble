import EnsembleDomain
import EnsembleRules

#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

private struct Names: Decodable {
    let titles: [Name]

    struct Name: Decodable {
        let kind: String
        let title: String?
        let file: String?
    }

    func resolve() -> [String] {
        titles.map {
            switch $0.kind {
            case "album": PlexTitleFallback.albumTitle(from: $0.title, filePath: $0.file)
            case "track": PlexTitleFallback.trackTitle(from: $0.title, filePath: $0.file)
            default: EnsembleText.trimmed($0.title ?? "")
            }
        }
    }
}

private struct Settings: Codable {
    var hiddenMutations: [HiddenMediaMutation]
    var libraryFlags: [EnsembleLibraryFlagEntry]
    var mergingPreferences: EnsembleMergingPreferences?

    func merged(with request: SettingsChange) -> Settings {
        var hidden = request.remote?.hiddenMutations ?? []
        var flags = request.remote?.libraryFlags ?? []
        if let identities = request.identities, let isHidden = request.isHidden {
            let date = Date()
            hidden += identities.map { HiddenMediaMutation(identity: $0, isHidden: isHidden, modifiedAt: date) }
        }
        if let source = request.sourceKey.flatMap(MusicSourceIdentifier.init(compositeKey:)),
            let isEnabled = request.isEnabled
        {
            flags.append(
                EnsembleLibraryFlagEntry(
                    key: source.libraryFlagKey, isEnabled: isEnabled, updatedAt: Date().timeIntervalSince1970))
        }
        func indexed(_ entries: [EnsembleLibraryFlagEntry]) -> [String: EnsembleLibraryFlagEntry] {
            Dictionary(entries.map { ($0.key, $0) }, uniquingKeysWith: EnsembleLibraryFlagPolicy.preferred)
        }
        return Settings(
            hiddenMutations: HiddenMediaMutation.merged(hiddenMutations, hidden),
            libraryFlags: EnsembleLibraryFlagPolicy.merged(local: indexed(libraryFlags), remote: indexed(flags))
                .values.sorted { $0.key < $1.key },
            mergingPreferences: request.remote?.mergingPreferences ?? mergingPreferences
        )
    }
}

private struct SettingsChange: Decodable {
    let local: Settings
    let remote: Settings?
    let identities: [HiddenMediaIdentity]?
    let isHidden: Bool?
    let sourceKey: String?
    let isEnabled: Bool?
}

private struct Projection: Decodable {
    let albums: [Album]
    let artists: [Artist]
    let tracks: [Track]
    let genres: [Genre]
    let playlistTracks: [Track]
    let playlists: [Playlist]
    let sharedPlaylists: [SharedPlaylist]?
    let reachableServers: Set<String>?
    let sourceKeys: [String]
    let settings: Settings

    struct Playlist: Decodable {
        let id: String
        let sourceCompositeKey: String
        let title: String
    }

    struct AlbumGroup: Encodable {
        let id: String
        let copies: [String]
        let art: String
        let year: Int?
        let addedAt: Double?
        let genres: [String]
        let tracks: [String]
    }

    struct ArtistGroup: Encodable {
        let id: String
        let name: String
        let copies: [String]
        let art: String
    }

    struct GenreGroup: Encodable {
        let id: String
        let name: String
        let key: String
    }

    struct Result: Encodable {
        let albums: [AlbumGroup]
        let artists: [ArtistGroup]
        let tracks: [[String]]
        let playbackCopies: [[String]]?
        let mutationCopies: [[String]]?
        let genres: [GenreGroup]
        let hiddenAlbums: [String]
        let hiddenArtists: [String]
        let hiddenTracks: [String]
        let playlistTracks: [String]
        let playlists: [String]
        let favorites: Set<String>
        let dislikes: Set<String>
        let folded: [String: String]
        let trackRating: Int
        let noRating: Int
        let dislikeRating: Int
        let sharedPlaylists: [String: [SharedPlaylist.Entry]]
        let mergeMs: Double
    }

    func run() -> Result {
        let start = ContinuousClock.now
        let preferences =
            settings.mergingPreferences ?? EnsembleMergingPreferences(mergeAlbums: true, mergeTracks: true)
        let hidden = HiddenMediaSnapshot(identities: Set(settings.hiddenMutations.filter(\.isHidden).map(\.identity)))
        let disabled = Set(settings.libraryFlags.filter { !$0.isEnabled }.map(\.key))
        let sources = sourceKeys.compactMap(MusicSourceIdentifier.init(compositeKey:))
        let enabled = sources.filter { !disabled.contains($0.libraryFlagKey) }
        let configuration = SourceConfigurationSnapshot(
            configuredSources: sources, enabledSources: enabled, authoritativeSourceTypes: [.plex],
            hasAnySources: !sources.isEmpty, isAuthoritative: true
        )
        let snapshot = LibraryVisibilitySnapshot(
            sourceConfiguration: configuration, enabledSourceKeys: configuration.enabledSourceKeys,
            hiddenSourceCompositeKeys: disabled, focusVisibleSourceKeys: nil, hiddenMedia: hidden
        )
        let visibleAlbums = LibraryVisibilityFiltering.visibleItems(albums, snapshot: snapshot)
        let visibleTracks = LibraryVisibilityFiltering.visibleItems(tracks, snapshot: snapshot)
        let visibleArtists = LibraryVisibilityFiltering.visibleItems(artists, snapshot: snapshot)
        let artistIDs = Set(
            visibleAlbums.compactMap { album in
                album.artistRatingKey.map {
                    sourceScopedIdentity(ratingKey: $0, sourceCompositeKey: album.sourceCompositeKey)
                }
            })
        let albumSources = Set(albums.compactMap(\.sourceCompositeKey))
        let albumArtists = visibleArtists.filter { artist in
            artistIDs.contains(artist.sourceScopedID) || !albumSources.contains(artist.sourceCompositeKey ?? "")
        }
        let groupedArtists = DisplayArtist.group(albumArtists, preferences: preferences)
        let groupedAlbums = MergingProjection.albums(visibleAlbums, preferences: preferences)
        let trackIdentity: (Track) -> String? = {
            preferences.isEnabled && preferences.mergeTracks ? MergingProjection.trackIdentity($0) : nil
        }
        let trackGroups = EnsembleMergeIdentity.grouped(
            visibleTracks, preferences: preferences, identity: trackIdentity,
            sourceKey: \.sourceCompositeKey
        )
        let visiblePlaylistTracks = LibraryVisibilityFiltering.visiblePlaylistTracks(playlistTracks, snapshot: snapshot)
        let playbackGroups =
            visiblePlaylistTracks.isEmpty
            ? nil
            : EnsembleMergeIdentity.grouped(
                visibleTracks + visiblePlaylistTracks, preferences: preferences,
                identity: trackIdentity,
                sourceKey: \.sourceCompositeKey
            )
        let allTracksVisible =
            visibleTracks.count == tracks.count && visiblePlaylistTracks.count == playlistTracks.count
        let mutationGroups =
            allTracksVisible
            ? nil
            : EnsembleMergeIdentity.grouped(
                tracks + playlistTracks, preferences: preferences, identity: trackIdentity,
                sourceKey: \.sourceCompositeKey
            )
        let elapsed = start.duration(to: .now).components
        let mergeMs = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        var tracksByAlbum: [String: [Track]] = [:]
        for track in visibleTracks {
            guard let album = track.albumRatingKey else { continue }
            tracksByAlbum[
                sourceScopedIdentity(ratingKey: album, sourceCompositeKey: track.sourceCompositeKey), default: []
            ]
            .append(track)
        }
        let displayAlbums = groupedAlbums.map { album in
            let copies = album.albums.map(\.sourceScopedID)
            let tracks = copies.flatMap { tracksByAlbum[$0] ?? [] }
            return AlbumGroup(
                id: album.id, copies: copies, art: album.artworkAlbum.sourceScopedID, year: album.year,
                addedAt: album.dateAdded?.timeIntervalSince1970,
                genres: album.primaryAlbum.genres.map(DisplayGenre.normalizedTitle),
                tracks: MergingProjection.albumTracks(tracks, preferences: preferences).map(\.sourceScopedID)
            )
        }
        let visiblePlaylists = playlists.filter {
            configuration.shouldPreserveSourceKey($0.sourceCompositeKey)
                && !hidden.contains(.init(kind: .playlist, itemID: $0.id, sourceCompositeKey: $0.sourceCompositeKey))
        }
        var folded: [String: String] = [:]
        func index(_ id: String, _ values: String?...) {
            folded[id] = EnsembleText.folded(values.compactMap { $0 }.joined(separator: " "))
        }
        for album in groupedAlbums { index(album.id, album.title, album.artistName) }
        for artist in groupedArtists { index(artist.id, artist.name) }
        for track in visibleTracks { index(track.sourceScopedID, track.title, track.artistName, track.albumName) }
        for playlist in visiblePlaylists {
            index(
                sourceScopedIdentity(ratingKey: playlist.id, sourceCompositeKey: playlist.sourceCompositeKey),
                playlist.title)
        }
        let shared = sharedPlaylists ?? []
        for playlist in shared { index(playlist.id, playlist.title) }
        func directlyHidden(_ kind: HiddenMediaKind, _ id: String, _ source: String?) -> Bool {
            guard let source else { return false }
            return hidden.contains(.init(kind: kind, itemID: id, sourceCompositeKey: source))
        }
        return Result(
            albums: displayAlbums,
            artists: groupedArtists.map {
                ArtistGroup(
                    id: $0.id, name: $0.name, copies: $0.artists.map(\.sourceScopedID),
                    art: $0.artworkArtist.sourceScopedID)
            },
            tracks: trackGroups.map { $0.map(\.sourceScopedID) },
            playbackCopies: playbackGroups?.map { $0.map(\.sourceScopedID) },
            mutationCopies: mutationGroups?.filter { $0.count > 1 }.map { $0.map(\.sourceScopedID) },
            genres: DisplayGenre.group(
                LibraryVisibilityFiltering.visibleItems(genres, snapshot: snapshot), preferences: preferences
            )
            .map { GenreGroup(id: $0.id, name: $0.title, key: DisplayGenre.normalizedTitle($0.title)) },
            hiddenAlbums: albums.filter { directlyHidden(.album, $0.id, $0.sourceCompositeKey) }.map(\.sourceScopedID),
            hiddenArtists: artists.filter { directlyHidden(.artist, $0.id, $0.sourceCompositeKey) }.map(
                \.sourceScopedID),
            hiddenTracks: (tracks + playlistTracks).filter { directlyHidden(.track, $0.id, $0.sourceCompositeKey) }.map(
                \.sourceScopedID),
            playlistTracks: visiblePlaylistTracks.map(\.sourceScopedID),
            playlists: visiblePlaylists.map {
                sourceScopedIdentity(ratingKey: $0.id, sourceCompositeKey: $0.sourceCompositeKey)
            },
            favorites: Set(
                (tracks + playlistTracks).filter(\.isFavorite).map(\.sourceScopedID)
                    + albums.filter(\.isFavorite).map(\.sourceScopedID)),
            dislikes: Set(
                (tracks + playlistTracks).filter { MediaRating(rating: $0.rating) == .disliked }.map(\.sourceScopedID)
                    + albums.filter { MediaRating(rating: $0.rating) == .disliked }.map(\.sourceScopedID)),
            folded: folded, trackRating: MediaRating.favorite.storedRating, noRating: MediaRating.unrated.storedRating,
            dislikeRating: MediaRating.disliked.storedRating,
            sharedPlaylists: SharedPlaylist.resolve(
                shared, tracks: visibleTracks + visiblePlaylistTracks,
                sourceKeys: enabled.map(\.compositeKey), preferences: preferences, reachable: reachableServers ?? []
            ),
            mergeMs: mergeMs
        )
    }
}

private struct Request: Decodable {
    let locale: String
    let names: Names?
    let project: Projection?
    let settings: SettingsChange?
    let fold: String?
    let cloudSettings: [CloudSettingChange]?
    let playbackPolicy: Bool?
}

private func run(_ input: Data) throws -> Data {
    let request = try JSONDecoder().decode(Request.self, from: input)
    return try EnsembleText.$localeIdentifier.withValue(request.locale) {
        let encoder = JSONEncoder()
        if request.playbackPolicy == true {
            return try encoder.encode(["autoplayLookahead": EnsembleQueuePolicy.autoplayLookaheadLimit])
        }
        if let changes = request.cloudSettings { return try encoder.encode(changes.map { try? $0.resolve() }) }
        if let names = request.names { return try encoder.encode(names.resolve()) }
        if let project = request.project { return try encoder.encode(project.run()) }
        if let settings = request.settings {
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(settings.local.merged(with: settings))
        }
        if let text = request.fold { return try encoder.encode(EnsembleText.folded(EnsembleText.trimmed(text))) }
        return Data("null".utf8)
    }
}

#if os(WASI)
@_cdecl("ensemble_alloc")
func ensembleAllocate(_ count: Int) -> UnsafeMutableRawPointer? {
    malloc(count)
}

@_cdecl("ensemble_free")
func ensembleFree(_ pointer: UnsafeMutableRawPointer) {
    free(pointer)
}

@_cdecl("ensemble_run")
func ensembleRun(
    _ pointer: UnsafeRawPointer,
    _ count: Int,
    _ outputLength: UnsafeMutablePointer<Int>
) -> UnsafeMutableRawPointer? {
    guard let result = try? run(Data(bytes: pointer, count: count)),
        let output = malloc(result.count)
    else { return nil }
    outputLength.pointee = result.count
    result.copyBytes(to: output.assumingMemoryBound(to: UInt8.self), count: result.count)
    return output
}
#else
let input = FileHandle.standardInput.readDataToEndOfFile()
FileHandle.standardOutput.write(try run(input))
#endif
