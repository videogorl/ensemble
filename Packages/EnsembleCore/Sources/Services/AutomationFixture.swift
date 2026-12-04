import EnsemblePersistence
import Foundation

#if DEBUG && targetEnvironment(simulator)
/// A seeded data set for simulator runs: `-EnsembleAutomationFixture stats` (or `stats-empty`,
/// `stats-sparse`), with `ENSEMBLE_AUTOMATION_MODE=1` in the environment, opens Stats, Insights and the reel within
/// seconds of launch, with no account, network or secret.
///
/// Safe by construction: it exists only in DEBUG builds for the Simulator (the whole file is compiled out
/// otherwise), the library and listening log live in a throwaway temporary SQLite store (see `CoreDataStack.shared`), the
/// network is simulated offline, CloudKit, iCloud settings and sources sync and listening iCloud sync are off for the
/// process, scrobbling is off, and the single fake Plex account replaces the saved accounts in memory only and points
/// at a server that does not exist.
/// It never touches a real store, a real account or a real server.
public enum AutomationFixture {
    public static let argument = "-EnsembleAutomationFixture"

    /// The named data set this launch asked for.
    public static var name: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    public static var isActive: Bool { name != nil }

    static let plexSource = MusicSourceIdentifier(type: .plex, accountId: "fixture", serverId: "fixture-server", libraryId: "1")
    static let appleSource = MusicSourceIdentifier.appleMusic
    /// A second Plex library the fixture hides with the visibility profile: Stats must leave its listens out.
    static let hiddenLibrary = MusicSourceIdentifier(type: .plex, accountId: "fixture", serverId: "fixture-server", libraryId: "2")

    private struct Artist {
        let id: String
        let name: String
        let genre: String
        /// Relative weight in what is played.
        let weight: Int
    }

    private static let plexArtists = [
        Artist(id: "p1", name: "Aurora Vale", genre: "Indie", weight: 9),
        Artist(id: "p2", name: "Neon Harbor", genre: "Electronic", weight: 8),
        Artist(id: "p3", name: "Moon Harbor", genre: "Folk", weight: 6),
        Artist(id: "p4", name: "The Quiet Parade", genre: "Rock", weight: 5),
        Artist(id: "p5", name: "Velvet Static", genre: "Pop", weight: 4),
        Artist(id: "p6", name: "Copper Lane", genre: "Folk", weight: 3),
        Artist(id: "p7", name: "Glass Orchard", genre: "Indie", weight: 3),
        Artist(id: "p8", name: "Delta Skies", genre: "Rock", weight: 2),
        Artist(id: "p9", name: "The Extraordinarily Long Named Orchestra of Imaginary Instruments and Friends", genre: "Classical", weight: 2),
    ]
    /// "Aurora Vale" is in both sources, so the two merge on one name.
    private static let appleArtists = [
        Artist(id: "a1", name: "Aurora Vale", genre: "Indie", weight: 5),
        Artist(id: "a2", name: "Sunday Static", genre: "Pop", weight: 4),
        Artist(id: "a3", name: "Paper Boats", genre: "Folk", weight: 3),
        Artist(id: "a4", name: "Lumen", genre: "Electronic", weight: 2),
    ]
    private static let longSongTitle = "A Song Title That Goes On And On Far Beyond What Any Reasonable Layout Expects To Fit On One Line"
    /// Listens whose song, and one whose artist, are in no library.
    private static let logOnlyArtist = "Ghost Signal"
    /// Hidden from every Stats list.
    private static let hiddenArtistID = "p8"

    private struct Song {
        let source: MusicSourceIdentifier
        let key: String
        let title: String
        let artist: Artist
        let album: String
        let year: Int
        let seconds: Int
    }

    /// A small deterministic generator, so every run seeds the same listens.
    private struct Generator {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
    }

    private static func songs() -> [Song] {
        let words = ["Lanterns", "Static", "Harbor", "Echoes", "Orchard", "Signal", "Weather", "Paper", "Glass", "Morning"]
        var result: [Song] = []
        for (source, artists) in [(plexSource, plexArtists), (appleSource, appleArtists)] {
            for (index, artist) in artists.enumerated() {
                for albumNumber in 1...2 {
                    let album = "\(artist.name.prefix(12)) \(albumNumber == 1 ? "I" : "II")"
                    for track in 1...5 {
                        let title = words[(index * 3 + albumNumber * 2 + track) % words.count] + " \(track)"
                        result.append(Song(
                            source: source, key: "\(artist.id)-\(albumNumber)-\(track)", title: title, artist: artist, album: album,
                            year: 2004 + ((index * 5 + albumNumber * 7) % 20), seconds: 170 + (index * 13 + track * 17) % 120
                        ))
                    }
                }
            }
        }
        // The first artist's first song carries the very long title.
        let first = result[0]
        result[0] = Song(source: first.source, key: first.key, title: longSongTitle, artist: first.artist, album: first.album, year: first.year, seconds: first.seconds)
        return result
    }

    private static func listens(for songs: [Song], variant: String, now: Date) -> [ListenRecord] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        func at(day: Int, hour: Int, minute: Int) -> Date {
            let date = calendar.date(byAdding: .day, value: -day, to: today) ?? today
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date) ?? date
        }
        if variant == "stats-empty" { return [] }
        if variant == "stats-sparse" {
            return (0..<3).map { index in
                let song = songs[index]
                return record(song, id: "fixture-sparse-\(index)", at: at(day: 1, hour: 19 + index, minute: 5), listened: Double(song.seconds), completed: true, device: 0)
            }
        }
        // Weighted picks: an artist's weight, and earlier songs of it a little more often.
        var pool: [Song] = []
        for song in songs {
            let number = Int(song.key.split(separator: "-").last ?? "1") ?? 1
            pool += Array(repeating: song, count: max(song.artist.weight * (6 - number) / 2, 1))
        }
        var generator = Generator()
        var result: [ListenRecord] = []
        for day in 0..<420 {
            // An empty week: nothing between 7 and 13 days back.
            if (7..<14).contains(day) { continue }
            let perDay = 2 + generator.next(6) + (day < 60 ? 3 : 0)
            for slot in 0..<perDay {
                let song = pool[generator.next(pool.count)]
                // Mostly evenings, some mornings, a few at lunch.
                let roll = generator.next(10)
                let hour = roll < 6 ? 20 + generator.next(4) : roll < 8 ? 7 + generator.next(3) : 12 + generator.next(2)
                let skipped = generator.next(8) == 0
                let listened = skipped ? Double(5 + generator.next(20)) : Double(song.seconds)
                result.append(record(
                    song, id: "fixture-\(day)-\(slot)", at: at(day: day, hour: hour, minute: generator.next(60)),
                    listened: listened, completed: !skipped, device: day % 3 == 0 ? 1 : 0
                ))
            }
        }
        // A renamed artist: the log keeps the name it was played under.
        result = result.map { listen in
            guard listen.artistName == "Moon Harbor" else { return listen }
            return ListenRecord(
                id: listen.id, sourceCompositeKey: listen.sourceCompositeKey, trackKey: listen.trackKey, title: listen.title,
                artistName: "Moon Harbour", albumName: listen.albumName, genreNames: listen.genreNames, year: listen.year,
                duration: listen.duration, startedAt: listen.startedAt, secondsListened: listen.secondsListened,
                completed: listen.completed, skipped: listen.skipped, deviceName: listen.deviceName,
                devicePlatform: listen.devicePlatform, origin: .ensemble
            )
        }
        result = featuringOtherArtists(result, calendar: calendar)
        // Songs the library does not have, and an artist only the log knows.
        for index in 0..<40 {
            result.append(ListenRecord(
                id: "fixture-gone-\(index)", sourceCompositeKey: plexSource.compositeKey,
                trackKey: index < 20 ? "gone-1" : "gone-2", title: index < 20 ? "Vanished Song" : "Another Vanished Song",
                artistName: index < 30 ? logOnlyArtist : "Aurora Vale", albumName: "Lost Album", genreNames: ["Ambient"], year: 2011,
                duration: 200, startedAt: at(day: index % 30, hour: 18, minute: index), secondsListened: 200,
                completed: true, deviceName: "Fixture iPhone", devicePlatform: "iOS", origin: .ensemble
            ))
        }
        // A hidden library's listens, enough that counting them would change every top list.
        for index in 0..<120 {
            result.append(ListenRecord(
                id: "fixture-hidden-\(index)", sourceCompositeKey: hiddenLibrary.compositeKey, trackKey: "hidden-1",
                title: "Hidden Library Song", artistName: "Hidden Library Artist", albumName: "Hidden Library Album",
                genreNames: ["Jazz"], year: 2020, duration: 300, startedAt: at(day: index % 60, hour: 9 + index / 60 * 2, minute: index % 60),
                secondsListened: 300, completed: true, deviceName: "Fixture iPhone", devicePlatform: "iOS", origin: .ensemble
            ))
        }
        return result
    }

    /// The artists that lead every other month, so the reel's month-by-month pages show more than one name.
    private static let featuredArtists = ["Neon Harbor", "Velvet Static", "Paper Boats", "The Quiet Parade", "Sunday Static", "Glass Orchard", "Copper Lane"]

    /// Every other calendar month, swaps the dates of most of the top artist's listens there with listens of a featured
    /// artist from the plain months, so that artist leads the month. Only dates move: every song's plays, minutes and
    /// all-time ranks stay what they were.
    private static func featuringOtherArtists(_ listens: [ListenRecord], calendar: Calendar) -> [ListenRecord] {
        var result = listens
        func month(_ index: Int) -> Int {
            let parts = calendar.dateComponents([.year, .month], from: result[index].startedAt)
            return (parts.year ?? 0) * 12 + (parts.month ?? 0)
        }
        let months = Array(Set(result.indices.map(month))).sorted()
        let featured = Set(months.enumerated().filter { $0.offset % 2 == 1 }.map(\.element))
        for (number, target) in months.filter(featured.contains).enumerated() {
            let artist = featuredArtists[number % featuredArtists.count]
            let leaders = result.indices.filter { result[$0].artistName == "Aurora Vale" && month($0) == target }
            let donors = result.indices.filter { result[$0].artistName == artist && !featured.contains(month($0)) }
            for (leader, donor) in zip(leaders.prefix(leaders.count * 3 / 4), donors) {
                let date = result[leader].startedAt
                result[leader] = result[leader].moved(to: result[donor].startedAt)
                result[donor] = result[donor].moved(to: date)
            }
        }
        return result
    }

    private static func record(_ song: Song, id: String, at date: Date, listened: Double, completed: Bool, device: Int) -> ListenRecord {
        ListenRecord(
            id: id, sourceCompositeKey: song.source.compositeKey, trackKey: song.key, title: song.title,
            artistName: song.artist.name, albumName: song.album, genreNames: [song.artist.genre], year: song.year,
            duration: Double(song.seconds), startedAt: date, secondsListened: listened, completed: completed, skipped: !completed,
            deviceName: device == 0 ? "Fixture iPhone" : "Fixture iPad", devicePlatform: device == 0 ? "iOS" : "iPadOS", origin: .ensemble
        )
    }

    /// Fills the throwaway store and switches the app into its offline, no-sync state. Called once at launch,
    /// after accounts load.
    @MainActor
    public static func seed(into dependencies: DependencyContainer) async {
        guard let variant = name else { return }
        // Nothing may reach a network or a person's accounts.
        UserDefaults.standard.set(false, forKey: "scrobblingEnabled")
        dependencies.networkMonitor.simulateOffline(true)
        dependencies.accountManager.installFixtureSources(plex: PlexAccountConfig(
            id: "fixture", displayTitle: "Fixture", authToken: "fixture-token",
            servers: [PlexServerConfig(
                id: "fixture-server", name: "Fixture", url: "http://127.0.0.1:9", token: "fixture-token",
                libraries: [
                    PlexLibraryConfig(id: "1", key: "1", title: "Music"),
                    PlexLibraryConfig(id: "2", key: "2", title: "Hidden Music"),
                ]
            )]
        ))

        // The active visibility profile hides library 2. (A Focus filter would be cleared by the app at launch.) The
        // profile persists in the Simulator's defaults, naming a library no real account has.
        dependencies.libraryVisibilityStore.setHiddenSourceCompositeKeys([hiddenLibrary.compositeKey])
        let library = dependencies.libraryRepository
        let all = songs()
        do {
            for source in [plexSource, appleSource] {
                _ = try await library.upsertMusicSource(
                    compositeKey: source.compositeKey, type: source.type.rawValue, accountId: source.accountId,
                    serverId: source.serverId, libraryId: source.libraryId, displayName: "Fixture", accountName: nil
                )
                let own = all.filter { $0.source == source }
                let artists = Dictionary(grouping: own, by: \.artist.id)
                try await library.batchUpsertArtists(
                    artists.keys.sorted().map { id in
                        let artist = own.first { $0.artist.id == id }!.artist
                        return ArtistUpsertInput(ratingKey: id, key: "/artist/\(id)", name: artist.name, summary: nil, thumbPath: nil, artPath: nil, dateAdded: nil, dateModified: nil)
                    },
                    sourceCompositeKey: source.compositeKey
                )
                let albums = Dictionary(grouping: own, by: { "\($0.artist.id)-\($0.album)" })
                try await library.batchUpsertAlbums(
                    albums.keys.sorted().map { key in
                        let first = albums[key]![0]
                        return AlbumUpsertInput(
                            ratingKey: "album-\(key)", key: "/album/\(key)", title: first.album, artistName: first.artist.name,
                            albumArtist: first.artist.name, artistRatingKey: first.artist.id, summary: nil, thumbPath: nil, artPath: nil,
                            year: first.year, trackCount: albums[key]!.count, dateAdded: nil, dateModified: nil, rating: nil,
                            genreNames: first.artist.genre
                        )
                    },
                    sourceCompositeKey: source.compositeKey
                )
                try await library.batchUpsertTracks(
                    own.enumerated().map { number, song in
                        TrackUpsertInput(
                            ratingKey: song.key, key: "/track/\(song.key)", title: song.title, artistName: song.artist.name,
                            albumName: song.album, albumRatingKey: "album-\(song.artist.id)-\(song.album)", trackNumber: number % 5 + 1,
                            discNumber: 1, duration: song.seconds * 1000, thumbPath: nil, streamKey: "/library/parts/\(song.key)/file.mp3",
                            dateAdded: nil, dateModified: nil, lastPlayed: nil, rating: nil, playCount: nil, genreNames: song.artist.genre
                        )
                    },
                    sourceCompositeKey: source.compositeKey
                )
            }
            _ = try await dependencies.listeningHistoryRepository.importListens(
                listens(for: all, variant: variant, now: Date()), clearedAt: { nil }
            )
        } catch {
            EnsembleLogger.error("Automation fixture could not be seeded: \(error)")
        }
        dependencies.hiddenMediaStore.setHidden(
            true, identity: HiddenMediaIdentity(kind: .artist, itemID: hiddenArtistID, sourceCompositeKey: plexSource.compositeKey)
        )
        EnsembleLogger.info("Automation fixture '\(variant)' seeded")
    }
}

private extension ListenRecord {
    func moved(to date: Date) -> ListenRecord {
        ListenRecord(
            id: id, sourceCompositeKey: sourceCompositeKey, trackKey: trackKey, title: title,
            artistName: artistName, albumName: albumName, genreNames: genreNames, year: year,
            duration: duration, startedAt: date, secondsListened: secondsListened,
            completed: completed, skipped: skipped, contextKind: contextKind, contextID: contextID, deviceName: deviceName,
            devicePlatform: devicePlatform, origin: origin
        )
    }
}
#endif
