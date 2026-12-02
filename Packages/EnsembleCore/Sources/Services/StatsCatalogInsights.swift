import EnsembleDomain
import Foundation

/// A song on an Apple Music chart, in chart order (rank is position + 1).
struct CatalogChartEntry: Equatable, Sendable {
    let title: String
    let artist: String
}

/// One artist's deep-cut share: how much of the listening to their songs went to songs that are not
/// among Apple Music's top songs for them.
struct DeepCutArtist: Equatable {
    let artist: StatsEntry
    let seconds: TimeInterval
    let deepSeconds: TimeInterval
    /// The listener's most played deep cuts, most first.
    let deepSongs: [StatsEntry]

    var share: Double { seconds > 0 ? deepSeconds / seconds : 0 }
}

/// How one chart lines up with the listener's top songs and artists.
struct ChartOverlap: Equatable {
    struct Match: Equatable {
        let song: StatsEntry
        let userRank: Int
        let chartRank: Int
    }

    /// "United States Top 200", "Global Top 100".
    let name: String
    let matches: [Match]
    let artistCount: Int
}

/// The pure parts of the two Apple Music catalog insights, Deep Cuts and Taste vs the Charts: matching
/// by name, the shares and overlaps, and the cards. Nothing here touches MusicKit.
enum StatsCatalogInsights {
    /// Top artists looked up for Deep Cuts, and what makes one worth looking up: ten minutes over at
    /// least three different songs, so a share means something.
    static let deepCutArtistLimit = 8
    static let deepCutMinimumSeconds: TimeInterval = 600
    static let deepCutMinimumSongs = 3
    /// Deep cuts listed under each artist.
    static let deepCutSongsPerArtist = 5
    /// Fewer matched artists than this and there is no card.
    static let deepCutMinimumArtists = 2
    /// How much of the period's ranking the charts are compared with.
    static let chartSongLimit = 50
    static let chartArtistLimit = 25

    // MARK: - Names

    /// A title with what varies between releases of one song removed, folded to letters and digits: case,
    /// accents and punctuation, "(Remastered 2011)", "- Single Version", "(feat. X)". A live or acoustic
    /// recording keeps its mark, because it is another recording.
    static func normalizedTitle(_ title: String) -> String {
        let bracket = #"[\(\[][^\)\]]*"#, close = #"[^\)\]]*[\)\]]"#
        let patterns = [
            #"\s*[\(\[]\s*(feat|featuring|ft)\b"# + close,
            #"\s*"# + bracket + #"\b(remaster(ed)?|version|mono|stereo|deluxe|radio edit|bonus track|expanded)\b"# + close,
            #"\s+[-–—]\s*[^-–—]*\b(remaster(ed)?|version|mono|stereo|radio edit)\b[^-–—]*$"#,
            #"\s+(feat\.?|featuring|ft\.)\s.*$"#,
        ]
        var stripped = title
        for pattern in patterns {
            stripped = stripped.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        func folded(_ text: String) -> String {
            let letters = (EnsembleMergeIdentity.normalized(text) ?? "").unicodeScalars.filter {
                !(CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0))
            }
            return String(String.UnicodeScalarView(letters)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let result = folded(stripped)
        return result.isEmpty ? folded(title) : result
    }

    /// Whether two artist names (as `StatsArtistKey`s) name the same artist, or one names a group the other
    /// takes part in: "Zedd" is on "Zedd, Alessia Cara". Whole words only.
    static func sharesArtist(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        return lhs == rhs || " \(lhs) ".contains(" \(rhs) ") || " \(rhs) ".contains(" \(lhs) ")
    }

    // MARK: - Deep cuts

    /// The share of the artist's listening that went to songs not among Apple's top songs (`topTitles`, normalized).
    static func deepCuts(artist: StatsEntry, songs: [StatsEntry], topTitles: Set<String>) -> DeepCutArtist {
        let deep = songs.filter { !topTitles.contains(normalizedTitle($0.title)) }
            .sorted { ($0.seconds, $1.title) > ($1.seconds, $0.title) }
        return DeepCutArtist(
            artist: artist,
            seconds: songs.reduce(0) { $0 + $1.seconds },
            deepSeconds: deep.reduce(0) { $0 + $1.seconds },
            deepSongs: Array(deep.prefix(deepCutSongsPerArtist))
        )
    }

    /// The Deep Cuts card for the artists that matched Apple's catalog, `considered` being how many were looked up.
    static func deepCutsCard(_ artists: [DeepCutArtist], considered: Int) -> InsightCard? {
        let ranked = artists.filter { $0.seconds > 0 }.sorted { ($0.seconds, $1.artist.title) > ($1.seconds, $0.artist.title) }
        guard ranked.count >= deepCutMinimumArtists else { return nil }
        let total = ranked.reduce(0) { $0 + $1.seconds }
        let deep = ranked.reduce(0) { $0 + $1.deepSeconds }
        let overall = deep / total
        // The standout is the highest share; the one with more time wins a tie.
        let standout = ranked.max { ($0.share, $0.seconds) < ($1.share, $1.seconds) } ?? ranked[0]
        let rows = ranked.flatMap { artist -> [InsightRow] in
            let header = "\(artist.artist.title) · \(StatsService.percent(artist.share)) · \(StatsService.minutes(artist.seconds))"
            guard !artist.deepSongs.isEmpty else {
                return [InsightRow(title: "No deep cuts this period", detail: "", section: header)]
            }
            return artist.deepSongs.enumerated().map { index, song in
                InsightRow(
                    title: song.title,
                    detail: "\(StatsService.count(song.plays, "play")) · \(StatsService.minutes(song.seconds))",
                    entryID: song.id, section: index == 0 ? header : nil
                )
            }
        }
        var facts = [
            "A deep cut is a song you played that is not among Apple Music's top songs for that artist.",
            "Covers \(ranked.count) of your top \(considered) artists.",
        ]
        if ranked.count < considered {
            facts[1] += " The rest had no confident match in Apple Music's catalog."
        }
        return InsightCard(
            kind: .deepCuts,
            headline: "\(StatsService.percent(overall)) deep cuts. Most of all with \(standout.artist.title): \(StatsService.percent(standout.share)).",
            number: StatsService.percent(overall), numberCaption: "of your time with these artists went to deep cuts",
            facts: facts,
            chart: .shares(valueName: "Minutes", [
                InsightShare(label: "Deep cuts", value: deep / 60, fraction: overall),
                InsightShare(label: "Apple Music's top songs", value: (total - deep) / 60, fraction: 1 - overall),
            ]),
            rows: rows
        )
    }

    // MARK: - Charts

    /// How the listener's top songs and artists (best first) line up with `chart`, a ranked chart.
    static func overlap(name: String, chart: [CatalogChartEntry], songs: [StatsEntry], artists: [StatsEntry]) -> ChartOverlap {
        let charted = chart.map { (title: normalizedTitle($0.title), artist: StatsArtistKey.key($0.artist)) }
        var matches: [ChartOverlap.Match] = []
        for (index, song) in songs.enumerated() {
            let title = normalizedTitle(song.title), artist = StatsArtistKey.key(song.subtitle)
            if let rank = charted.firstIndex(where: { $0.title == title && sharesArtist($0.artist, artist) }) {
                matches.append(.init(song: song, userRank: index + 1, chartRank: rank + 1))
            }
        }
        let artistCount = artists.filter { artist in
            let key = StatsArtistKey.key(artist.title)
            return charted.contains { sharesArtist($0.artist, key) }
        }.count
        return ChartOverlap(name: name, matches: matches, artistCount: artistCount)
    }

    /// The Taste vs the Charts card: one line per chart that could be loaded (country, then global).
    static func chartsCard(_ overlaps: [ChartOverlap], songCount: Int, artistCount: Int) -> InsightCard? {
        guard let first = overlaps.first, songCount > 0 else { return nil }
        let lines = overlaps.enumerated().map { index, overlap in
            let count = overlap.matches.count
            if index == 0 {
                if count == 0 { return "None of your top \(songCount) songs are in the \(overlap.name)" }
                return "\(count) of your top \(songCount) songs \(count == 1 ? "is" : "are") in the \(overlap.name)"
            }
            return count == 0 ? "none in the \(overlap.name)" : "\(count) in the \(overlap.name)"
        }
        let anyCharting = overlaps.contains { !$0.matches.isEmpty }
        var rows = overlaps.map {
            InsightRow(
                title: $0.name,
                detail: "\(StatsService.count($0.matches.count, "song")) · \(StatsService.count($0.artistCount, "artist"))"
            )
        }
        for overlap in overlaps {
            rows += overlap.matches.enumerated().map { index, match in
                InsightRow(
                    title: match.song.title, detail: "You #\(match.userRank) · Chart #\(match.chartRank)",
                    subtitle: match.song.subtitle, entryID: match.song.id,
                    section: index == 0 ? "In the \(overlap.name)" : nil
                )
            }
        }
        return InsightCard(
            kind: .charts,
            headline: anyCharting
                ? lines.joined(separator: " · ") + "."
                : "None of your top songs are charting right now.",
            number: "\(first.matches.count)", numberCaption: "of your top \(songCount) songs in the \(first.name)",
            facts: [
                "Charts are today's, not this period's.",
                "\(StatsService.count(first.artistCount, "artist")) of your top \(artistCount) have a song in the \(first.name).",
            ],
            chart: .shares(valueName: "Songs", overlaps.map {
                InsightShare(label: $0.name, value: Double($0.matches.count), fraction: Double($0.matches.count) / Double(songCount))
            }),
            rows: rows, compactRowCount: overlaps.count
        )
    }
}
