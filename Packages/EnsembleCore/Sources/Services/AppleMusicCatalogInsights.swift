import Foundation
#if os(iOS) || os(tvOS)
import MusicKit
#endif

/// An artist in Apple's catalog, as a search returned it.
struct CatalogArtist: Equatable, Sendable {
    let id: String
    let name: String
}

enum CatalogChartKind: Sendable {
    /// The user's storefront's most played songs.
    case country
    /// Apple's daily global top.
    case global
}

/// The Apple Music catalog calls behind Deep Cuts and Taste vs the Charts, as closures so the matching
/// and the numbers can be tested without MusicKit. Each closure is one bounded request (or a few pages).
struct AppleMusicCatalogInsightsClient: Sendable {
    /// Apple Music is authorized for catalog requests.
    var isAvailable: @Sendable () -> Bool
    var searchArtists: @Sendable (String) async throws -> [CatalogArtist]
    /// Titles of Apple's top songs for the catalog artist, best first, at most `StatsCatalogInsights.deepCutTopSongLimit`.
    var topSongTitles: @Sendable (String) async throws -> [String]
    /// The user's storefront country code.
    var storefront: @Sendable () async throws -> String
    var chart: @Sendable (CatalogChartKind) async throws -> [CatalogChartEntry]
}

/// Loads the Deep Cuts and Taste vs the Charts cards for the Stats period on screen. Both cover all the
/// listening of the period, Plex plays included, and are matched to Apple's catalog by name. What goes to
/// Apple is the names of up to eight top artists (a search each); no counts, minutes or song titles
/// leave the device, and a hidden artist is never looked up. Nothing here throws: a failure of any
/// kind, no authorization or too little to compare is the same answer, nil, and the card stays absent.
///
/// Apple's answers are kept for the session: an artist's top songs by name, a chart for six hours. The
/// cards are worked out again from them every time, so a new period only looks up artists it has not seen.
public actor AppleMusicCatalogInsightsLoader {
    private let client: AppleMusicCatalogInsightsClient
    /// Apple's top songs by `StatsArtistKey`; `count` 0 when the artist had no confident match. A lookup
    /// that failed is not stored, so the next load tries it again.
    private var topSongs: [String: TopSongs] = [:]
    private var countryChart: CachedChart?
    private var globalChart: CachedChart?

    private struct TopSongs {
        /// `StatsCatalogInsights.baseTitle`s of the songs Apple returned.
        let titles: Set<String>
        /// How many songs Apple returned (at most the limit).
        let count: Int
    }

    private struct CachedChart {
        let storefront: String
        let entries: [CatalogChartEntry]
        let loadedAt: Date
    }

    private static let chartLifetime: TimeInterval = 6 * 3_600

    public init() { self.init(client: .live) }

    init(client: AppleMusicCatalogInsightsClient) { self.client = client }

    // MARK: - Deep Cuts

    /// `hiddenIDs` names the entries the user hid, as for the other cards.
    public func deepCuts(
        for snapshot: StatsSnapshot,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async -> InsightCard? {
        guard client.isAvailable(), !snapshot.isEmpty else { return nil }
        let songsByArtist = Dictionary(grouping: snapshot.songs) {
            "\(StatsEntry.Kind.artist.rawValue):\(StatsArtistKey.key($0.subtitle))"
        }
        let candidates = snapshot.topArtists(by: .minutes, limit: 20).filter {
            $0.title != StatsService.unknownArtistName
                && $0.seconds >= StatsCatalogInsights.deepCutMinimumSeconds
                && (songsByArtist[$0.id]?.count ?? 0) >= StatsCatalogInsights.deepCutMinimumSongs
        }
        let hiddenArtists = await hiddenIDs(candidates)
        let artists = Array(candidates.filter { !hiddenArtists.contains($0.id) }.prefix(StatsCatalogInsights.deepCutArtistLimit))
        // The longest-heard songs of each artist stand for the rest.
        let songs = artists.map { artist in
            Array((songsByArtist[artist.id] ?? []).sorted { ($0.seconds, $1.title) > ($1.seconds, $0.title) }.prefix(60))
        }
        let hiddenSongs = await hiddenIDs(songs.flatMap { $0 })

        var results: [DeepCutArtist] = []
        var listLengths: [Int] = []
        var unmatched = 0, failed = 0
        var firstFailure: Error?
        for (artist, artistSongs) in zip(artists, songs) {
            do {
                let top = try await topSongs(of: artist)
                guard top.count > 0 else { unmatched += 1; continue }
                listLengths.append(top.count)
                results.append(StatsCatalogInsights.deepCuts(
                    artist: artist, songs: artistSongs.filter { !hiddenSongs.contains($0.id) },
                    topTitles: top.titles, topCount: top.count
                ))
            } catch is CancellationError {
                return nil
            } catch {
                failed += 1
                firstFailure = firstFailure ?? error
            }
        }
        guard !Task.isCancelled else { return nil }
        let card = StatsCatalogInsights.deepCutsCard(results, considered: artists.count)
        EnsembleLogger.info(
            "Apple catalog deep cuts: \(artists.count) artists looked up, \(results.count) matched, \(unmatched) unmatched, "
                + "\(failed) failed\(Self.reason(firstFailure)), top songs returned min/median/max "
                + "\(Self.spread(listLengths)), card \(card == nil ? "absent" : "shown")"
        )
        return card
    }

    /// Apple's top songs for `artist`, from the session's cache or one search and the client's fetches.
    private func topSongs(of artist: StatsEntry) async throws -> TopSongs {
        let key = StatsArtistKey.key(artist.title)
        if let known = topSongs[key] { return known }
        let match = try await client.searchArtists(artist.title).first { StatsArtistKey.key($0.name) == key }
        var titles: [String] = []
        if let match { titles = try await client.topSongTitles(match.id) }
        let top = TopSongs(titles: Set(titles.map(StatsCatalogInsights.baseTitle)), count: titles.count)
        topSongs[key] = top
        return top
    }

    // MARK: - Charts

    public func charts(
        for snapshot: StatsSnapshot,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async -> InsightCard? {
        guard client.isAvailable() else { return nil }
        let songCandidates = snapshot.topSongs(by: .minutes, limit: StatsCatalogInsights.chartSongLimit + 10)
        let artistCandidates = snapshot.topArtists(by: .minutes, limit: StatsCatalogInsights.chartArtistLimit + 15)
            .filter { $0.title != StatsService.unknownArtistName }
        let hidden = await hiddenIDs(songCandidates + artistCandidates)
        let songs = Array(songCandidates.filter { !hidden.contains($0.id) }.prefix(StatsCatalogInsights.chartSongLimit))
        let artists = Array(artistCandidates.filter { !hidden.contains($0.id) }.prefix(StatsCatalogInsights.chartArtistLimit))

        var overlaps: [ChartOverlap] = []
        var failures: [String] = []
        do {
            let chart = try await loadChart(.country)
            let country = Self.countryName(chart.storefront)
            overlaps.append(StatsCatalogInsights.overlap(
                name: "\(country) Top \(chart.entries.count)", chart: chart.entries, songs: songs, artists: artists
            ))
        } catch is CancellationError {
            return nil
        } catch {
            failures.append("country\(Self.reason(error))")
        }
        do {
            let chart = try await loadChart(.global)
            overlaps.append(StatsCatalogInsights.overlap(
                name: "Global Top \(chart.entries.count)", chart: chart.entries, songs: songs, artists: artists
            ))
        } catch is CancellationError {
            return nil
        } catch {
            failures.append("global\(Self.reason(error))")
        }
        guard !Task.isCancelled else { return nil }
        let card = StatsCatalogInsights.chartsCard(overlaps, songCount: songs.count, artistCount: artists.count)
        EnsembleLogger.info(
            "Apple catalog charts: \(overlaps.count) of 2 loaded, matches \(overlaps.map { String($0.matches.count) }.joined(separator: "/")), "
                + "failed [\(failures.joined(separator: ", "))], card \(card == nil ? "absent" : "shown")"
        )
        return card
    }

    /// A chart from the session's cache, or loaded. Apple's answer for the storefront the user is in now.
    private func loadChart(_ kind: CatalogChartKind) async throws -> CachedChart {
        let storefront = try await client.storefront()
        let cached = kind == .country ? countryChart : globalChart
        if let cached, cached.storefront == storefront, Date().timeIntervalSince(cached.loadedAt) < Self.chartLifetime {
            return cached
        }
        let entries = try await client.chart(kind)
        guard !entries.isEmpty else { throw CatalogInsightsError.emptyChart }
        let loaded = CachedChart(storefront: storefront, entries: entries, loadedAt: Date())
        if kind == .country { countryChart = loaded } else { globalChart = loaded }
        return loaded
    }

    // MARK: - Helpers

    /// "United States" for "us" (or "US"); the code itself when the system does not know it.
    static func countryName(_ storefront: String) -> String {
        let code = storefront.uppercased()
        return Locale.current.localizedString(forRegionCode: code) ?? code
    }

    /// "min/median/max" of list lengths, "none" for no lists.
    private static func spread(_ lengths: [Int]) -> String {
        let sorted = lengths.sorted()
        guard let low = sorted.first, let high = sorted.last else { return "none" }
        return "\(low)/\(sorted[sorted.count / 2])/\(high)"
    }

    /// A privacy-safe reason for a log line: the error's domain and code, never its message.
    private static func reason(_ error: Error?) -> String {
        guard let error else { return "" }
        let ns = error as NSError
        return " (\(ns.domain)#\(ns.code))"
    }
}

private enum CatalogInsightsError: Error {
    case emptyChart
}

#if os(iOS) || os(tvOS)
extension AppleMusicCatalogInsightsClient {
    private static let requestTimeoutNanoseconds: UInt64 = 15_000_000_000
    /// Apple's charts take at most 50 songs a page; four pages reach the 200 a country chart holds.
    private static let chartPageSize = 50
    private static let chartMaxPages = 4
    /// Batches read after the first for an artist's top songs.
    private static let topSongMaxExtraBatches = 4

    private static func bounded<Value: Sendable>(_ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try await AppleMusicCatalogRequestBoundary.run(timeoutNanoseconds: requestTimeoutNanoseconds, operation: operation)
    }

    static let live = Self(
        isAvailable: { MusicAuthorization.currentStatus == .authorized },
        searchArtists: { name in
            var request = MusicCatalogSearchRequest(term: name, types: [MusicKit.Artist.self])
            request.limit = 5
            let configured = request
            let response = try await bounded { try await configured.response() }
            return response.artists.map { CatalogArtist(id: $0.id.rawValue, name: $0.name) }
        },
        topSongTitles: { id in
            var request = MusicCatalogResourceRequest<MusicKit.Artist>(matching: \.id, equalTo: MusicItemID(id))
            request.properties = [.topSongs]
            let configured = request
            let response = try await bounded { try await configured.response() }
            guard var page = response.items.first?.topSongs else { return [] }
            var titles = page.map(\.title)
            // Apple pages the list; read on until the limit, a few batches at most.
            for _ in 0..<topSongMaxExtraBatches where titles.count < StatsCatalogInsights.deepCutTopSongLimit && page.hasNextBatch {
                let current = page
                guard let more = try await bounded({ try await current.nextBatch() }) else { break }
                titles += more.map(\.title)
                page = more
            }
            return Array(titles.prefix(StatsCatalogInsights.deepCutTopSongLimit))
        },
        storefront: { try await bounded { try await MusicDataRequest.currentCountryCode } },
        chart: { kind in try await chartSongs(kind == .country ? .mostPlayed : .dailyGlobalTop) }
    )

    /// The ranked songs of a chart, a page at a time until Apple returns a short one. The daily global top
    /// may come back as a playlist chart instead of a song chart (Apple's "Top 100: Global" playlist); then
    /// the first playlist's songs, in order, are the ranking.
    private static func chartSongs(_ kind: MusicCatalogChartKind) async throws -> [CatalogChartEntry] {
        var entries: [CatalogChartEntry] = []
        var playlist: MusicKit.Playlist?
        for page in 0..<chartMaxPages {
            var request = MusicCatalogChartsRequest(
                kinds: [kind], types: kind == .mostPlayed ? [Song.self] : [Song.self, MusicKit.Playlist.self]
            )
            request.limit = chartPageSize
            request.offset = page * chartPageSize
            let configured = request
            let response = try await bounded { try await configured.response() }
            let songs = response.songCharts.first { $0.kind == kind }?.items ?? []
            if page == 0, songs.isEmpty { playlist = response.playlistCharts.first { $0.kind == kind }?.items.first }
            entries += songs.map { CatalogChartEntry(title: $0.title, artist: $0.artistName) }
            if songs.count < chartPageSize { break }
        }
        if entries.isEmpty, let playlist {
            var request = MusicCatalogResourceRequest<MusicKit.Playlist>(matching: \.id, equalTo: playlist.id)
            request.properties = [.tracks]
            let configured = request
            let response = try await bounded { try await configured.response() }
            entries = (response.items.first?.tracks ?? []).compactMap { track in
                guard case .song(let song) = track else { return nil }
                return CatalogChartEntry(title: song.title, artist: song.artistName)
            }
        }
        return entries
    }
}
#else
extension AppleMusicCatalogInsightsClient {
    /// MusicKit catalog requests are only made on iOS, as for the rest of the Apple Music catalog code.
    static let live = Self(
        isAvailable: { false },
        searchArtists: { _ in [] },
        topSongTitles: { _ in [] },
        storefront: { "" },
        chart: { _ in [] }
    )
}
#endif
