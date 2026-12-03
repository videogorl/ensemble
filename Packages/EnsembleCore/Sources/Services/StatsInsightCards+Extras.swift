import EnsembleDomain
import EnsemblePersistence
import Foundation

extension StatsService {
    /// Total minutes a milestone marks.
    static let milestoneMinutes = [1_000, 5_000, 10_000, 25_000, 50_000, 100_000]
    /// Artists in the orbit: the centre and the ring circles.
    static let orbitArtistLimit = 9
    /// The share of listening at which the top artist is called the center of it.
    static let orbitCentreShare = 0.15

    // MARK: - Artist Orbit

    /// The top artist at the centre and up to eight more around it, sized by their share of the period.
    /// Needs three artists with listening; hidden artists are passed over.
    func artistOrbit(
        _ snapshot: StatsSnapshot,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async -> InsightCard? {
        // An artist-less listen groups under an empty name; it is not someone to put in the middle.
        let candidates = snapshot.topArtists(by: .minutes, limit: 20).filter { $0.title != Self.unknownArtistName }
        let hidden = await hiddenIDs(candidates)
        let artists = Array(candidates.filter { !hidden.contains($0.id) }.prefix(Self.orbitArtistLimit))
        guard artists.count >= 3, let top = artists.first else { return nil }
        let total = max(snapshot.totalSeconds, 1)
        let shares = artists.map {
            InsightShare(label: $0.title, value: $0.minutes, fraction: $0.seconds / total, entryID: $0.id)
        }
        let shown = artists.reduce(0) { $0 + $1.seconds }
        // "Center" only for a clear lead: at least 15% of the time and half again the runner-up's. A top artist at 7%
        // is the most played, not the center of anything.
        let share = top.seconds / total
        let isCentre = share >= Self.orbitCentreShare && top.seconds >= artists[1].seconds * 1.5
        return InsightCard(
            kind: .artistOrbit,
            headline: isCentre
                ? "\(top.title) is at the center of your listening, \(Self.percent(share)) of your time."
                : "\(top.title) is your most-played artist out of \(snapshot.artistCount.formatted()), with \(Self.percent(share)) of your time.",
            number: "\(Int((top.seconds / 60).rounded()).formatted())", numberCaption: "minutes with \(top.title)",
            facts: ["These \(artists.count) artists made up \(Self.percent(shown / total)) of your listening time."],
            chart: .orbit(shares),
            rows: artists.enumerated().map { index, artist in
                InsightRow(title: "\(index + 1). \(artist.title)", detail: "\(Self.minutes(artist.seconds)) · \(Self.percent(artist.seconds / total))", entryID: artist.id)
            }
        )
    }

    // MARK: - Milestones

    /// Facts about the period that are cheap to know: total-minute thresholds passed (counted over all
    /// earlier listening too), the biggest day, the longest streak, how many artists and songs, and
    /// for All Time the first listen. Everything comes from the day totals the card set already loaded,
    /// one sum over the earlier history and, for All Time, one fetch of the earliest listen.
    func milestones(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        profile: ListenTimeProfile
    ) async throws -> InsightCard? {
        let days = profile.daySeconds.filter { $0.value > 0 }.sorted { $0.key < $1.key }
        guard !days.isEmpty else { return nil }
        let earlier = try await reader.secondsTotals(
            in: [DateInterval(start: .distantPast, end: interval.start)], sources: sources
        ).first ?? 0

        var running = earlier
        var points: [InsightPoint] = []
        var crossed: [(minutes: Int, day: Date)] = []
        var thresholds = Self.milestoneMinutes.filter { Double($0) * 60 > earlier }[...]
        var marks: [InsightPoint] = []
        for (day, seconds) in days {
            running += seconds
            let point = InsightPoint(date: day, value: running / 60)
            points.append(point)
            while let next = thresholds.first, Double(next) * 60 <= running {
                crossed.append((next, day))
                marks.append(point)
                thresholds = thresholds.dropFirst()
            }
        }

        var rows = crossed.reversed().map {
            InsightRow(title: "\($0.minutes.formatted()) minutes", detail: "Passed \(dayName($0.day))")
        }
        guard let busiest = days.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { return nil }
        rows.append(InsightRow(title: "Biggest listening day", detail: "\(dayName(busiest.key)), \(Self.minutes(busiest.value))"))
        let streak = streakRuns(of: days.map(\.key))
        rows.append(InsightRow(
            title: "Longest streak",
            detail: "\(Self.count(streak.longest, "day")), ending \(dayName(streak.longestEnd))"
        ))
        rows.append(InsightRow(
            title: "Variety",
            detail: "\(Self.count(snapshot.artistCount, "artist")) and \(Self.count(snapshot.songCount, "song"))"
        ))
        if snapshot.period.range == .allTime, let first = try await reader.earliestListen(sources: sources) {
            rows.append(InsightRow(title: "Your first listen", detail: dayName(first)))
        }

        var facts = crossed.isEmpty ? [] : ["A milestone counts all your listening, not only this period."]
        facts.append("Total so far: \(Self.minutes(running)).")
        let headline: String
        let number: String
        let caption: String
        if let latest = crossed.last {
            headline = "You passed \(latest.minutes.formatted()) minutes of listening on \(dayName(latest.day))."
            number = latest.minutes.formatted()
            caption = "minutes passed"
        } else {
            headline = "Your biggest listening day was \(dayName(busiest.key)), \(Self.spelledMinutes(busiest.value))."
            number = "\(Int((busiest.value / 60).rounded()).formatted())"
            caption = "minutes on your biggest day"
        }
        return InsightCard(
            kind: .milestones, headline: headline, number: number, numberCaption: caption, facts: facts,
            chart: .cumulative(points: points, marks: marks),
            rows: rows, compactRowCount: 3
        )
    }

    // MARK: - Playlists & Stations

    /// A row of the Playlists card before it is sorted.
    private struct ContextTotal {
        var title: String
        var seconds: TimeInterval = 0
        var plays = 0
        var playlist: StatsPlaylist?

        var detail: String { "\(StatsService.minutes(seconds)) · \(StatsService.count(plays, "play"))" }
    }

    /// Time and plays per playlist, and for all stations together. Only plays started in Ensemble
    /// record where they came from, and a station records no name (nothing in the app has one to
    /// give), so stations are one total. A playlist no longer in the library is "Deleted Playlist".
    func playlistsAndStations(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        playlists: @Sendable (Set<String>) async -> [String: StatsPlaylist]
    ) async throws -> InsightCard? {
        let groups = try await reader.groups(by: ["contextKind", "contextID"], matching: .all, in: interval, sources: sources)
        var known: TimeInterval = 0
        var byPlaylist: [String: (seconds: TimeInterval, plays: Int)] = [:]
        var stations = ContextTotal(title: "Stations")
        for group in groups {
            guard let kind = group.values["contextKind"] else { continue }
            known += group.seconds
            switch kind {
            case "playlist":
                guard let id = group.values["contextID"], !id.isEmpty else { continue }
                let previous = byPlaylist[id] ?? (0, 0)
                byPlaylist[id] = (previous.seconds + group.seconds, previous.plays + group.plays)
            case "station":
                stations.seconds += group.seconds
                stations.plays += group.plays
            default:
                break
            }
        }
        guard !byPlaylist.isEmpty || stations.seconds > 0 else { return nil }

        let library = await playlists(Set(byPlaylist.keys))
        var byTitle: [String: ContextTotal] = [:]
        var deleted = ContextTotal(title: "Deleted Playlist")
        var deletedCount = 0
        for (id, total) in byPlaylist {
            guard let playlist = library[id] else {
                deleted.seconds += total.seconds
                deleted.plays += total.plays
                deletedCount += 1
                continue
            }
            // A hidden playlist is not named, though its time stays in the totals.
            guard !playlist.isHidden else { continue }
            // Copies of one playlist on two sources share a title and show as one row.
            var row = byTitle[playlist.title] ?? ContextTotal(title: playlist.title, playlist: playlist)
            row.seconds += total.seconds
            row.plays += total.plays
            byTitle[playlist.title] = row
        }
        var totals = Array(byTitle.values)
        if deletedCount > 0 {
            if deletedCount > 1 { deleted.title = "Deleted Playlists" }
            totals.append(deleted)
        }
        let playlistSeconds = totals.reduce(0) { $0 + $1.seconds }
        let playlistPlays = totals.reduce(0) { $0 + $1.plays }
        if stations.seconds > 0 { totals.append(stations) }
        totals.sort { ($0.seconds, $1.title) > ($1.seconds, $0.title) }
        guard let top = totals.first else { return nil }
        let listed = max(totals.reduce(0) { $0 + $1.seconds }, 1)

        var facts: [String] = []
        if playlistSeconds > 0 {
            facts.append("Playlists: \(Self.minutes(playlistSeconds)) over \(Self.count(playlistPlays, "play")).")
        }
        if stations.seconds > 0 {
            facts.append("Stations: \(stations.detail). They are totalled together because the app does not record which station a play came from.")
        }
        let coverage = min(known / max(snapshot.totalSeconds, 1), 1)
        // Say how much is covered only when some listening has no recorded origin.
        if coverage < 0.995 {
            facts.append("Where a song was played from is recorded for \(Self.percent(coverage)) of your listening time. Only plays made in Ensemble record it.")
        }
        return InsightCard(
            kind: .playlists,
            headline: top.title == stations.title && top.playlist == nil
                ? "You spent \(Self.spelledMinutes(top.seconds)) listening to stations."
                : "You spent \(Self.spelledMinutes(top.seconds)) in \(top.title).",
            number: "\(Int((listed / 60).rounded()).formatted())", numberCaption: "minutes in playlists and stations",
            facts: facts,
            chart: .shares(valueName: "Minutes", totals.prefix(5).map {
                InsightShare(label: $0.title, value: $0.seconds / 60, fraction: $0.seconds / listed)
            }),
            rows: totals.map { InsightRow(title: $0.title, detail: $0.detail, playlist: $0.playlist) }
        )
    }
}

extension InsightCard {
    /// This Artist Orbit card with the artist `entryID` in the middle and the others, in their order, around it,
    /// with the headline and number about that artist. The same card when `entryID` is not in the orbit.
    public func recentred(on entryID: String) -> InsightCard {
        guard kind == .artistOrbit, case let .orbit(shares) = chart,
              let index = shares.firstIndex(where: { $0.entryID == entryID }), index > 0 else { return self }
        let centre = shares[index]
        var copy = self
        copy.chart = .orbit([centre] + shares.enumerated().filter { $0.offset != index }.map(\.element))
        copy.headline = "\(centre.label) is at the center of this orbit, \(StatsService.percent(centre.fraction)) of your time."
        copy.number = "\(Int(centre.value.rounded()).formatted())"
        copy.numberCaption = "minutes with \(centre.label)"
        copy.facts = ["\(centre.label) was your number \(index + 1) artist this period."] + facts
        return copy
    }
}
