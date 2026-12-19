#if DEBUG
import EnsembleCore
import Foundation

/// Debug-only launch options for scripted runs without a Plex sign-in.
///
/// - `-EnsembleTVSeedQueue YES`: plays three generated tone files as a local queue.
/// - `-EnsembleTVSeedTone <Hz>[:both|left|right][:<dBFS>]`: with the seeded queue, every track is instead a steady
///   one-minute 44.1 kHz stereo sine (default `both` at -20 dBFS), for checking Aurora's stereo glow. Example: `958:left:-20`.
/// - `-EnsembleTVSeedLibrary YES`: stores a small library (artists, albums, songs, playlists) whose songs play the same tones.
/// - `-EnsembleTVSeedAccount YES`: signs in a fake Plex account that owns the seeded library, to exercise sign-out.
///   A launch without it removes that account again, so runs do not leave it behind.
/// - `-EnsembleTVSeedPin YES`: with the seeded library, pins the album "Slow Tide" and the playlist "Evening Mix" to Home.
/// - `-EnsembleTVSeedAppleMusic YES`: with the seeded library, turns Apple Music on and adds the album "Library Only", whose two
///   songs exist only in the Apple Music library (no catalog ID), which tvOS cannot play. A launch without it turns Apple Music off
///   again in the simulator.
/// - `-EnsembleTVSeedSharedPlaylist YES`: with the seeded account and library, `ENSEMBLE_AUTOMATION_MODE=1` and
///   `ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY=1`, adds "Zz TV Playlist" to the in-memory iCloud stand-in: a song nobody has,
///   three library songs, then a repeat of the first (the iPhone's `memoryseedlibrary` rows). A URL can't do this, because
///   opening one relaunches the tvOS app.
/// - `-EnsembleTVOpenTab home|library|nowPlaying|search|settings`: selects that tab at launch.
enum TVAutomation {
    static var seedsQueue: Bool { UserDefaults.standard.bool(forKey: "EnsembleTVSeedQueue") }
    static var seedsLibrary: Bool { UserDefaults.standard.bool(forKey: "EnsembleTVSeedLibrary") }
    static var seedsPins: Bool { UserDefaults.standard.bool(forKey: "EnsembleTVSeedPin") }
    static var seedsAppleMusic: Bool { UserDefaults.standard.bool(forKey: "EnsembleTVSeedAppleMusic") }
    static var seedsAccount: Bool { UserDefaults.standard.bool(forKey: "EnsembleTVSeedAccount") }
    static var seedsSharedPlaylist: Bool { UserDefaults.standard.bool(forKey: "EnsembleTVSeedSharedPlaylist") }
    static var openTab: String? {
        UserDefaults.standard.string(forKey: "EnsembleTVOpenTab")
    }

    struct SeedTone {
        var hz: Double
        var channel: String
        var dBFS: Double
    }

    static var seedTone: SeedTone? {
        guard let value = UserDefaults.standard.string(forKey: "EnsembleTVSeedTone") else { return nil }
        let parts = value.split(separator: ":").map(String.init)
        let channel = parts.count > 1 ? parts[1] : "both"
        guard let hz = parts.first.flatMap(Double.init), hz > 0, hz < 22_050,
              ["both", "left", "right"].contains(channel),
              let dBFS = parts.count > 2 ? Double(parts[2]) : -20, dBFS <= 0 else {
            TVRoot.logger.error("Ignoring an unreadable -EnsembleTVSeedTone value")
            return nil
        }
        return SeedTone(hz: hz, channel: channel, dBFS: dBFS)
    }

    /// True when a scripted run launched the app, so destructive actions can be confined to seeded data.
    static var isActive: Bool { seedsQueue || seedsLibrary || seedsPins || seedsAccount || seedsAppleMusic || seedsSharedPlaylist || openTab != nil }
    static let seedAccountId = "seed"
    private static let seedSource = MusicSourceIdentifier(type: .plex, accountId: "seed", serverId: "seed", libraryId: "1")

    /// Applies the seeding options once the launch sequence has loaded the accounts.
    @MainActor
    static func run(container: DependencyContainer) async {
        // Never seed over, or sign out of, a TV that holds a real account.
        guard !container.accountManager.plexAccounts.contains(where: { $0.id != seedAccountId }) else {
            TVRoot.logger.error("Automation skipped: a real Plex account is signed in")
            return
        }
        if seedsLibrary || seedsQueue { await seedSourceRecord(container) }
        if seedsLibrary { await seedLibrary(container) }
        await syncSeedAppleMusic(container)
        if seedsPins {
            container.pinManager.pinAll(items: [
                (id: "al2", sourceKey: seedSource.compositeKey, type: .album, title: "Slow Tide"),
                (id: "p0", sourceKey: seedSource.compositeKey, type: .playlist, title: "Evening Mix")
            ])
        }
        await syncSeedAccount(container)
        if seedsSharedPlaylist {
            let link = URL(string: "ensemble://debug/cloud-playlists?action=memoryseedlibrary&user=user-a&title=Zz%20TV%20Playlist&count=3")!
            if !CloudPlaylistDebugRoute.handleLibrarySeed(link, container: container) {
                TVRoot.logger.error("Seeding the Shared Playlist failed: the route was not accepted")
            }
        }
        if seedsQueue { await container.playbackService.play(tracks: seededTracks(), startingAt: 0) }
    }

    @MainActor
    private static func syncSeedAccount(_ container: DependencyContainer) async {
        let manager = container.accountManager
        let hasAccount = manager.plexAccounts.contains { $0.id == seedAccountId }
        if seedsAccount, !hasAccount {
            // Port 1 on the loopback refuses at once, so sync fails fast and offline.
            let server = PlexServerConfig(
                id: "seed", name: "Seed Server", url: "http://127.0.0.1:1", token: "seed-token",
                libraries: [PlexLibraryConfig(id: "1", key: "1", title: "Music")]
            )
            manager.addPlexAccount(PlexAccountConfig(id: seedAccountId, email: "seed@example.com", authToken: "seed-token", servers: [server]))
            container.syncCoordinator.refreshProviders()
        } else if !seedsAccount, hasAccount {
            manager.removePlexAccount(id: seedAccountId)
            container.syncCoordinator.refreshProviders()
        }
    }

    /// Apple Music on, with one album of library-only songs, or off again so later runs start clean.
    @MainActor
    private static func syncSeedAppleMusic(_ container: DependencyContainer) async {
        let manager = container.accountManager
        guard seedsAppleMusic else {
            #if targetEnvironment(simulator)
            if manager.isAppleMusicEnabled {
                manager.setAppleMusicEnabled(false)
                container.syncCoordinator.refreshProviders()
            }
            #endif
            return
        }
        let source = MusicSourceIdentifier.appleMusic
        let key = source.compositeKey
        let now = Date()
        do {
            let repository = container.libraryRepository
            _ = try await repository.upsertMusicSource(
                compositeKey: key, type: "appleMusic", accountId: source.accountId, serverId: source.serverId,
                libraryId: source.libraryId, displayName: "Apple Music", accountName: "Apple Music"
            )
            try await repository.batchUpsertArtists([
                ArtistUpsertInput(ratingKey: "i.seed-artist", key: "apple-library:i.seed-artist", name: "Library Only Artist", summary: nil, thumbPath: nil, artPath: nil, dateAdded: now, dateModified: now)
            ], sourceCompositeKey: key)
            try await repository.batchUpsertAlbums([
                AlbumUpsertInput(
                    ratingKey: "i.seed-album", key: "apple-library:i.seed-album", title: "Library Only", artistName: "Library Only Artist",
                    albumArtist: "Library Only Artist", artistRatingKey: "i.seed-artist", summary: nil, thumbPath: nil, artPath: nil,
                    year: 2020, trackCount: 2, dateAdded: now, dateModified: now, rating: nil, genreNames: "Ambient"
                )
            ], sourceCompositeKey: key)
            try await repository.batchUpsertTracks([1, 2].map { (number: Int) -> TrackUpsertInput in
                TrackUpsertInput(
                    ratingKey: "i.seed-\(number)", key: "apple-library:i.seed-\(number)", title: "Library Only \(number)",
                    artistName: "Library Only Artist", albumName: "Library Only", albumRatingKey: "i.seed-album", trackNumber: number, discNumber: 1,
                    duration: 180_000, thumbPath: nil, streamKey: nil, dateAdded: now, dateModified: now, lastPlayed: nil, rating: nil,
                    isFavorite: false, playCount: 0, genreNames: "Ambient"
                )
            }, sourceCompositeKey: key)
        } catch {
            TVRoot.logger.error("Seeding Apple Music failed: \(error.localizedDescription, privacy: .public)")
        }
        if !manager.isAppleMusicEnabled {
            manager.setAppleMusicEnabled(true)
            container.syncCoordinator.refreshProviders()
        }
    }

    /// The cached source the seeded rows belong to, so the launch sync does not prune a queue or library with no known source.
    @MainActor
    private static func seedSourceRecord(_ container: DependencyContainer) async {
        do {
            _ = try await container.libraryRepository.upsertMusicSource(
                compositeKey: seedSource.compositeKey, type: "plex", accountId: "seed", serverId: "seed", libraryId: "1",
                displayName: "Seed Library", accountName: "Seed"
            )
        } catch {
            TVRoot.logger.error("Seeding the source failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Six albums by three artists, three songs each, plus three playlists. The songs point at generated tones in the
    /// downloads folder, so playing one works with no server.
    @MainActor
    private static func seedLibrary(_ container: DependencyContainer) async {
        let repository = container.libraryRepository
        let playlists = container.playlistRepository
        let key = seedSource.compositeKey
        let now = Date()
        let artists = ["Alder Vale", "Moss and Ember", "The Lanterns"]
        let albums: [(title: String, artist: Int, genre: String, year: Int)] = [
            ("Morning Light", 0, "Ambient", 2019), ("Field Notes", 0, "Folk", 2021), ("Slow Tide", 1, "Ambient", 2020),
            ("Paper Boats", 1, "Folk", 2022), ("Night Market", 2, "Electronic", 2018), ("Glass Hours", 2, "Electronic", 2023)
        ]
        do {
            try await repository.batchUpsertArtists(artists.enumerated().map { index, name in
                ArtistUpsertInput(ratingKey: "a\(index)", key: "/library/metadata/a\(index)", name: name, summary: nil, thumbPath: nil, artPath: nil, dateAdded: now, dateModified: now)
            }, sourceCompositeKey: key)
            try await repository.batchUpsertAlbums(albums.enumerated().map { index, album in
                AlbumUpsertInput(
                    ratingKey: "al\(index)", key: "/library/metadata/al\(index)", title: album.title, artistName: artists[album.artist],
                    albumArtist: artists[album.artist], artistRatingKey: "a\(album.artist)", summary: nil, thumbPath: nil, artPath: nil,
                    year: album.year, trackCount: 3, dateAdded: now, dateModified: now, rating: nil, genreNames: album.genre
                )
            }, sourceCompositeKey: key)
            var tracks: [TrackUpsertInput] = []
            for (index, album) in albums.enumerated() {
                for number in 1...3 {
                    tracks.append(TrackUpsertInput(
                        ratingKey: "t\(index)-\(number)", key: "/library/metadata/t\(index)-\(number)", title: "\(album.title) \(number)",
                        artistName: artists[album.artist], albumName: album.title, albumRatingKey: "al\(index)", trackNumber: number, discNumber: 1,
                        duration: 180_000, thumbPath: nil, streamKey: nil, dateAdded: now, dateModified: now, lastPlayed: nil, rating: nil,
                        isFavorite: index == 0 && number == 1, playCount: 0, genreNames: album.genre
                    ))
                }
            }
            try await repository.batchUpsertTracks(tracks, sourceCompositeKey: key)
            for genre in Set(albums.map(\.genre)) {
                _ = try await repository.upsertGenre(ratingKey: genre, key: "/genre/\(genre)", title: genre, sourceCompositeKey: key)
            }
            let playlistSeeds: [(title: String, isSmart: Bool, tracks: [String])] = [
                ("Evening Mix", false, ["t0-1", "t2-2", "t4-3", "t1-1"]),
                ("Road Trip", false, ["t3-1", "t5-2", "t1-3"]),
                ("Recently Added", true, ["t5-1", "t5-2", "t5-3"])
            ]
            for (index, seed) in playlistSeeds.enumerated() {
                _ = try await playlists.upsertPlaylist(
                    ratingKey: "p\(index)", key: "/playlists/p\(index)", title: seed.title, summary: nil, compositePath: nil,
                    isSmart: seed.isSmart, duration: seed.tracks.count * 180_000, trackCount: seed.tracks.count,
                    dateAdded: now, dateModified: now, lastPlayed: nil, sourceCompositeKey: key
                )
                try await playlists.setPlaylistTracks(seed.tracks, forPlaylist: "p\(index)", sourceCompositeKey: key)
            }
            try await attachTones(container, sourceKey: key)
            try await container.hubRepository.saveHubs(seedHubs(albums: albums, artists: artists, sourceKey: key))
            await TVRoot.screens.home.loadHubs()
            TVRoot.logger.info("Seeded the automation library")
        } catch {
            TVRoot.logger.error("Seeding the library failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Home shelves for the seeded library, saved as the cached feed.
    private static func seedHubs(
        albums: [(title: String, artist: Int, genre: String, year: Int)], artists: [String], sourceKey: String
    ) -> [Hub] {
        let albumItems = albums.enumerated().map { index, seed in
            let album = Album(
                id: "al\(index)", key: "/library/metadata/al\(index)", title: seed.title, artistName: artists[seed.artist],
                albumArtist: artists[seed.artist], artistRatingKey: "a\(seed.artist)", year: seed.year, trackCount: 3, sourceCompositeKey: sourceKey
            )
            return HubItem(id: album.id, type: "album", title: album.title, subtitle: album.artistName, thumbPath: nil, year: album.year, sourceCompositeKey: sourceKey, album: album)
        }
        let artistItems = artists.enumerated().map { index, name in
            let artist = Artist(id: "a\(index)", key: "/library/metadata/a\(index)", name: name, sourceCompositeKey: sourceKey)
            return HubItem(id: artist.id, type: "artist", title: name, subtitle: nil, thumbPath: nil, year: nil, sourceCompositeKey: sourceKey, artist: artist)
        }
        return [
            Hub(id: "seed.recent", title: "Recently Added", type: "album", items: albumItems),
            Hub(id: "seed.rediscover", title: "Rediscover", type: "album", items: albumItems.reversed()),
            Hub(id: "seed.artists", title: "Artists", type: "artist", items: artistItems)
        ]
    }

    /// Writes three tone files into the downloads folder and points each seeded song at one, by track number.
    private static func attachTones(_ container: DependencyContainer, sourceKey: String) async throws {
        for number in 1...3 {
            let url = URL(fileURLWithPath: DownloadManager.absolutePath(forFilename: "seed-\(number).wav"))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                try tone(rootHz: 220 * pow(1.122, Double(number - 1)), seconds: 180).write(to: url)
            }
        }
        let context = container.coreDataStack.persistentContainer.newBackgroundContext()
        try await context.perform {
            let request = CDTrack.fetchRequest()
            request.predicate = NSPredicate(format: "sourceCompositeKey == %@", sourceKey)
            for track in try context.fetch(request) { track.localFilePath = "seed-\(track.trackNumber).wav" }
            try context.save()
        }
    }

    /// Three 3-minute local tracks. Each is a slow arpeggio, quiet enough to leave running,
    /// or the `-EnsembleTVSeedTone` sine.
    static func seededTracks() -> [Track] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("EnsembleTVSeed", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let titles = ["Sample Track One", "Sample Track Two", "Sample Track Three"]
        let seedTone = seedTone
        return titles.enumerated().map { index, title in
            let url = directory.appendingPathComponent(
                seedTone.map { "tone-\($0.hz)-\($0.channel)-\($0.dBFS).wav" } ?? "seed-\(index + 1).wav"
            )
            if !FileManager.default.fileExists(atPath: url.path) {
                try? (seedTone.map { sine($0, seconds: 180) } ?? tone(rootHz: 220 * pow(1.122, Double(index)), seconds: 180))
                    .write(to: url)
            }
            return Track(
                id: "seed-\(index + 1)", key: "/seed/\(index + 1)", title: title,
                artistName: "Ensemble Test", albumArtistName: "Ensemble Test", albumName: "Seeded Queue",
                trackNumber: index + 1, duration: 180, localFilePath: url.path,
                // A Plex source key, so the track carries Plex capabilities (visualizer, favorites).
                sourceCompositeKey: seedSource.compositeKey
            )
        }
    }

    /// 16-bit mono PCM WAV at 22.05 kHz.
    private static func tone(rootHz: Double, seconds: Int) -> Data {
        let rate = 22_050
        let count = rate * seconds
        let ratios = [1.0, 1.25, 1.5, 2.0]
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(rate)
            let note = Int(t * 2) % ratios.count
            let envelope = max(0, 1 - (t * 2).truncatingRemainder(dividingBy: 1))
            samples[i] = Int16(sin(2 * .pi * rootHz * ratios[note] * t) * envelope * 0.12 * Double(Int16.max))
        }
        return wav(samples, rate: rate, channels: 1)
    }

    /// 16-bit stereo PCM WAV at 44.1 kHz: a steady sine on the chosen channels, silence on the other.
    private static func sine(_ tone: SeedTone, seconds: Int) -> Data {
        let rate = 44_100
        let amplitude = pow(10, tone.dBFS / 20) * Double(Int16.max)
        var samples = [Int16](repeating: 0, count: rate * seconds * 2)
        for frame in 0..<(rate * seconds) {
            let value = Int16(sin(2 * .pi * tone.hz * Double(frame) / Double(rate)) * amplitude)
            if tone.channel != "right" { samples[frame * 2] = value }
            if tone.channel != "left" { samples[frame * 2 + 1] = value }
        }
        return wav(samples, rate: rate, channels: 2)
    }

    /// Interleaved 16-bit PCM samples as a WAV file.
    private static func wav(_ samples: [Int16], rate: Int, channels: Int) -> Data {
        let byteCount = samples.count * 2
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + byteCount))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(channels))
        append(UInt32(rate)); append(UInt32(rate * channels * 2)); append(UInt16(channels * 2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(byteCount))
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
#endif
