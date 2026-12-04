import Foundation
#if os(iOS) || os(tvOS)
import MusicKit
#endif

/// Apple's own ranking of the user's most played songs for a year ("Apple Music Replay").
public struct AppleMusicReplay: Hashable, Sendable {
    public let year: Int?
    /// Apple's ranking, best first, as playable catalog tracks.
    public let tracks: [Track]

    public init(year: Int?, tracks: [Track]) {
        self.year = year
        self.tracks = tracks
    }

    /// The ranking without hidden media, in Apple's order. A song that is in the library is judged by
    /// its library row too, because that is where a hidden artist or album is named. Ranks follow the
    /// remaining order, as on the Stats ranked pages.
    public func visible(hidden: HiddenMediaSnapshot, library: LibraryRepositoryProtocol) async -> AppleMusicReplay {
        guard !hidden.identities.isEmpty else { return self }
        let wanted = Set(tracks.map(\.id))
        let rows: [Track] = (try? await library.mapTracks(
            forSources: [MusicSourceIdentifier.appleMusic.compositeKey], batchSize: 500
        ) { row in
            let track = Track(from: row)
            return track.appleMusicCatalogID.map(wanted.contains) == true ? track : nil
        }) ?? []
        let inLibrary = Dictionary(rows.compactMap { row in row.appleMusicCatalogID.map { ($0, row) } }) { first, _ in first }
        return AppleMusicReplay(year: year, tracks: Self.visible(tracks, inLibrary: inLibrary, hidden: hidden))
    }

    static func visible(_ tracks: [Track], inLibrary: [String: Track], hidden: HiddenMediaSnapshot) -> [Track] {
        tracks.filter { track in
            !hidden.isHidden(track) && !(inLibrary[track.id].map(hidden.isHidden) ?? false)
        }
    }
}

/// The `music-summaries` response, decoded defensively: Apple does not document it, so every field is
/// optional and anything unexpected reads as "no songs".
struct AppleMusicSummaries: Decodable {
    let data: [Summary]?

    struct Summary: Decodable {
        let attributes: Attributes?
        let views: Views?
    }

    struct Attributes: Decodable { let year: Int? }

    struct Views: Decodable {
        let topSongs: View?
        enum CodingKeys: String, CodingKey { case topSongs = "top-songs" }
    }

    struct View: Decodable { let data: [Item]? }

    struct Item: Decodable { let relationships: Relationships? }

    struct Relationships: Decodable { let song: Songs? }

    struct Songs: Decodable { let data: [Song]? }

    struct Song: Decodable { let id: String? }

    /// The year and the catalog song ids of the first summary, in rank order without repeats.
    var topSongs: (year: Int?, ids: [String]) {
        guard let summary = data?.first else { return (nil, []) }
        var seen = Set<String>()
        let ids = (summary.views?.topSongs?.data ?? [])
            .compactMap { $0.relationships?.song?.data?.first?.id }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        return (summary.attributes?.year, ids)
    }
}

/// Loads the Replay shelf's songs once per session. It never throws: any failure, an empty ranking,
/// an unexpected shape or missing authorization is the same answer, nil, and the shelf stays hidden.
public actor AppleMusicReplayLoader {
    private var loaded: AppleMusicReplay?
    private var attempted = false

    public init() {}

    public func replay() async -> AppleMusicReplay? {
        if attempted { return loaded }
        #if os(iOS) || os(tvOS)
        guard #available(iOS 18, *), MusicAuthorization.currentStatus == .authorized else { return nil }
        do {
            loaded = try await Self.fetch()
            attempted = true
        } catch {
            EnsembleLogger.info("Apple Music Replay unavailable: \(error.localizedDescription)")
        }
        #endif
        return loaded
    }

    #if os(iOS) || os(tvOS)
    @available(iOS 18, *)
    private static func fetch() async throws -> AppleMusicReplay? {
        guard let url = URL(string: "https://api.music.apple.com/v1/me/music-summaries?filter[year]=latest&views=top-songs") else { return nil }
        let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
        let status = response.urlResponse.statusCode
        guard (200..<300).contains(status) else {
            EnsembleLogger.info("Apple Music Replay unavailable: HTTP \(status)")
            return nil
        }
        let summaries = try JSONDecoder().decode(AppleMusicSummaries.self, from: response.data)
        let top = summaries.topSongs
        guard !top.ids.isEmpty else {
            EnsembleLogger.info("Apple Music Replay empty: \(summaries.data?.count ?? 0) summaries, no top songs")
            return nil
        }
        let tracks = try await AppleMusicCatalogSearch.tracks(forSongIDs: top.ids)
        EnsembleLogger.info("Apple Music Replay: \(top.ids.count) ranked songs, \(tracks.count) in the catalog")
        return tracks.isEmpty ? nil : AppleMusicReplay(year: top.year, tracks: tracks)
    }
    #endif
}
