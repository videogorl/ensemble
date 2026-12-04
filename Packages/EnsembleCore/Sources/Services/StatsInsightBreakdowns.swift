import EnsembleDomain
import EnsemblePersistence
import Foundation

/// Time, plays and the artists behind one row of a breakdown (a device, a genre, a decade or a source).
private struct BreakdownTally {
    /// Artists by `StatsArtistKey`, with the time heard under each spelling of the name.
    var artists: [String: (seconds: TimeInterval, spellings: [String: TimeInterval])] = [:]
    var seconds: TimeInterval = 0
    var plays = 0

    /// Adds a group's listening; `scale` splits a listen that counts toward several rows.
    mutating func add(_ group: ListenGroup, scale: Double = 1) {
        seconds += group.seconds * scale
        plays += group.plays
        let name = StatsService.artistLabel(group.values["artistName"])
        guard name != StatsService.unknownArtistName else { return }
        let key = StatsArtistKey.key(name)
        var entry = artists[key] ?? (0, [:])
        entry.seconds += group.seconds * scale
        entry.spellings[name, default: 0] += group.seconds * scale
        artists[key] = entry
    }

    /// The `count` most-heard artists not in `hidden` (by entry id), each under its most-heard spelling. Only
    /// the first `StatsService.artistCandidates` are ever considered, the ones `hiddenArtists` checks.
    func topArtists(_ count: Int, excluding hidden: Set<String> = []) -> [(id: String, name: String, seconds: TimeInterval)] {
        let named = artists.compactMap { key, entry -> (id: String, name: String, seconds: TimeInterval)? in
            StatsService.topSpelling(entry.spellings).map { ("\(StatsEntry.Kind.artist.rawValue):\(key)", $0, entry.seconds) }
        }
        let ranked = named.sorted { ($0.seconds, $1.name) > ($1.seconds, $0.name) }
        return ranked.prefix(StatsService.artistCandidates).filter { !hidden.contains($0.id) }.prefix(count).map { ($0.id, $0.name, $0.seconds) }
    }
}

extension StatsService {
    /// What made up a card's number, for its detail page. Computed when the page opens, from grouped
    /// fetches over the period, so the card list itself stays as quick as before. Cards whose own rows
    /// already list their contents (Artist Orbit, Milestones, Playlists & Stations) have no breakdown.
    public func breakdown(
        for kind: InsightKind,
        snapshot: StatsSnapshot,
        sources: Set<String>? = nil,
        sourceLabels: [String: String] = [:],
        now: Date = Date(),
        artistID: String? = nil,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String> = { _ in [] }
    ) async throws -> InsightBreakdown {
        guard let interval = snapshot.interval, !snapshot.isEmpty else { return InsightBreakdown() }
        switch kind {
        case .listeningTime: return try await timeBreakdown(snapshot, interval: interval, sources: sources, now: now)
        case .listeningClock: return try await clockBreakdown(interval: interval, sources: sources)
        case .discovery: return try await discoveryBreakdown(snapshot, interval: interval, sources: sources, hiddenIDs: hiddenIDs)
        case .devices: return try await devicesBreakdown(snapshot, interval: interval, sources: sources, hiddenIDs: hiddenIDs)
        case .genres: return try await genresBreakdown(snapshot, interval: interval, sources: sources, hiddenIDs: hiddenIDs)
        case .decades: return try await decadesBreakdown(snapshot, interval: interval, sources: sources, hiddenIDs: hiddenIDs)
        case .sources: return try await sourcesBreakdown(snapshot, interval: interval, sources: sources, labels: sourceLabels, hiddenIDs: hiddenIDs)
        case .onRepeat: return try await repeatBreakdown(snapshot, interval: interval, sources: sources, hiddenIDs: hiddenIDs)
        case .mostSkipped: return try await skippedBreakdown(snapshot, interval: interval, sources: sources, hiddenIDs: hiddenIDs)
        case .topAlbum: return try await albumBreakdown(snapshot, interval: interval, sources: sources, hiddenIDs: hiddenIDs)
        case .artistOrbit:
            guard let artistID else { return InsightBreakdown() }
            return await orbitBreakdown(snapshot, artistID: artistID, hiddenIDs: hiddenIDs)
        case .streak, .milestones, .playlists, .deepCuts, .charts: return InsightBreakdown()
        }
    }

    // MARK: - Time and clock

    private func timeBreakdown(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        now: Date
    ) async throws -> InsightBreakdown {
        // No list of the bars: the chart above already gives each one (select a bar for its minutes), and the calendar
        // gives the days.
        let profile = try await reader.timeProfile(in: interval, sources: sources, calendar: calendar)

        // The grid stops at today, and all time shows only the last 53 weeks.
        let today = calendar.startOfDay(for: now)
        var span = DateInterval(start: interval.start, end: max(min(interval.end, shifted(today, .day, 1) ?? interval.end), interval.start))
        var note: String?
        if snapshot.period.range == .allTime,
           let weekStart = calendar.dateInterval(of: .weekOfYear, for: today)?.start,
           let start = shifted(weekStart, .weekOfYear, -52), start > span.start, start < span.end {
            span = DateInterval(start: start, end: span.end)
            note = "Showing the last 53 weeks."
        }
        let streak = streakSummary(interval: interval, profile: profile, now: now)
        return InsightBreakdown(
            calendar: InsightCalendar(
                minutes: profile.daySeconds.filter { $0.value > 0 }.mapValues { $0 / 60 },
                span: span,
                firstWeekday: calendar.firstWeekday,
                currentStreak: streak?.current ?? 0,
                longestStreak: streak?.longest ?? 0,
                note: note
            )
        )
    }

    private func clockBreakdown(interval: DateInterval, sources: Set<String>?) async throws -> InsightBreakdown {
        let profile = try await reader.timeProfile(in: interval, sources: sources, calendar: calendar)
        let top = profile.clockSeconds.enumerated()
            .filter { $0.element > 0 }
            .sorted { ($0.element, $1.offset) > ($1.element, $0.offset) }
            .prefix(8)
        var rows = top.enumerated().map { index, slot in
            InsightRow(
                title: "\(hourName(slot.offset % 24)), \(calendar.weekdaySymbols[slot.offset / 24])s",
                detail: Self.minutes(slot.element),
                section: index == 0 ? "Top Hours" : nil
            )
        }
        for position in 0..<7 {
            let weekday = (calendar.firstWeekday - 1 + position) % 7
            let seconds = (0..<24).reduce(0.0) { $0 + profile.clockSeconds[weekday * 24 + $1] }
            rows.append(InsightRow(
                title: calendar.weekdaySymbols[weekday], detail: Self.minutes(seconds),
                section: position == 0 ? "By Weekday" : nil
            ))
        }
        return InsightBreakdown(rows: rows)
    }

    // MARK: - Discovery

    private func discoveryBreakdown(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightBreakdown {
        guard let found = try await firstHeard(snapshot, interval: interval, sources: sources) else { return InsightBreakdown() }
        func byTime(_ entries: [StatsEntry]) -> [StatsEntry] {
            entries.filter { $0.title != Self.unknownArtistName }
                .sorted { ($0.seconds, $1.title) > ($1.seconds, $0.title) }
        }
        let newIDs = Set(found.newArtists.map(\.id))
        let newCandidates = Array(byTime(found.newArtists).prefix(120))
        let familiarCandidates = Array(byTime(snapshot.artists.filter { !newIDs.contains($0.id) }).prefix(40))
        let hidden = await hiddenIDs(newCandidates + familiarCandidates)
        let newArtists = newCandidates.filter { !hidden.contains($0.id) }.prefix(100)
        let familiar = familiarCandidates.filter { !hidden.contains($0.id) }.prefix(20)

        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).year()
        var rows: [InsightRow] = []
        for (index, artist) in newArtists.enumerated() {
            rows.append(InsightRow(
                title: artist.title,
                detail: Self.minutes(artist.seconds),
                subtitle: found.firstByEntry[artist.id].map { "First heard \(dayName($0))" },
                entryID: artist.id,
                section: index == 0 ? "New Artists" : nil
            ))
        }
        for (index, artist) in familiar.enumerated() {
            rows.append(InsightRow(
                title: artist.title,
                detail: Self.minutes(artist.seconds),
                subtitle: found.firstByEntry[artist.id].map { "Since \($0.formatted(style))" },
                entryID: artist.id,
                section: index == 0 ? "Familiar Artists" : nil
            ))
        }
        return InsightBreakdown(rows: rows, entries: Array(newArtists) + Array(familiar))
    }

    // MARK: - Shares

    /// Grouped listening with damaged artist spellings folded into their clean ones, by the load's identities.
    private func resolvedGroups(
        _ snapshot: StatsSnapshot,
        by keys: [String],
        matching filter: ListenFilter,
        in interval: DateInterval,
        sources: Set<String>?
    ) async throws -> [ListenGroup] {
        let groups = try await reader.groups(by: keys, matching: filter, in: interval, sources: sources)
        return snapshot.artistNames.resolving(groups)
    }

    /// The artists a row may name that the user has hidden, so no row names them. The listening stays in the numbers.
    private func hiddenArtists(
        _ tallies: [BreakdownTally],
        in snapshot: StatsSnapshot,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async -> Set<String> {
        let ids = Set(tallies.flatMap { $0.topArtists(Self.artistCandidates).map(\.id) })
        return await hiddenIDs(snapshot.artists.filter { ids.contains($0.id) })
    }

    /// Artists considered per row, enough to find three that are not hidden.
    fileprivate static let artistCandidates = 8
    /// Songs an album page lists at most.
    private static let breakdownRowLimit = 50
    /// Sections (devices, genres, sources) a breakdown lists at most; genres can number in the hundreds.
    private static let breakdownGroupLimit = 8

    /// One section per group (a device, genre, decade or source) headed by its minutes, plays and share, listing
    /// its most-heard artists with their minutes in it: the level below the card's bars, which already name the groups.
    ///
    /// `members` names what a group gathers (the devices of one kind), listed above its artists when it says more
    /// than the group's own name.
    private func artistSections(
        _ groups: [(title: String, tally: BreakdownTally)],
        total: TimeInterval,
        showsPlays: Bool,
        members: [String: [String: TimeInterval]] = [:],
        groupNames: [String: String] = [:],
        snapshot: StatsSnapshot,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async -> InsightBreakdown {
        let hidden = await hiddenArtists(groups.map(\.tally), in: snapshot, hiddenIDs: hiddenIDs)
        let byID = Dictionary(snapshot.artists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var rows: [InsightRow] = []
        var entries: [StatsEntry] = []
        var listed = Set<String>()
        for (title, tally) in groups {
            // The card's bar this section belongs to; several sections can share one (the libraries of "Your library").
            let group = groupNames[title] ?? title
            let measures = ([Self.minutes(tally.seconds)] + (showsPlays ? [Self.count(tally.plays, "play")] : [])
                + [Self.percent(tally.seconds / max(total, 1))]).joined(separator: " · ")
            let artists = tally.topArtists(Self.artistsPerSection, excluding: hidden)
            let named = (members[title] ?? [:]).sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            let listsMembers = named.count > 1 || named.first.map { $0.key != title } == true
            if artists.isEmpty && !listsMembers {
                rows.append(InsightRow(title: title, detail: measures, group: group))
                continue
            }
            let header = "\(title) · \(measures)"
            if listsMembers {
                for (index, member) in named.enumerated() {
                    rows.append(InsightRow(
                        title: member.key, detail: Self.minutes(member.value), section: index == 0 ? header : nil, group: group
                    ))
                }
            }
            for (index, artist) in artists.enumerated() {
                rows.append(InsightRow(
                    title: artist.name, detail: Self.minutes(artist.seconds), entryID: artist.id,
                    section: index == 0 && !listsMembers ? header : nil, group: group
                ))
                if let entry = byID[artist.id], listed.insert(artist.id).inserted { entries.append(entry) }
            }
        }
        return InsightBreakdown(rows: rows, entries: entries)
    }

    private static let artistsPerSection = 5

    private func devicesBreakdown(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightBreakdown {
        let groups = try await resolvedGroups(snapshot, by: ["devicePlatform", "deviceName", "artistName"], matching: .all, in: interval, sources: sources)
        // Grouped by kind of device, as the card's bars are; each kind lists the devices it gathers.
        var byKind: [String: BreakdownTally] = [:]
        var devices: [String: [String: TimeInterval]] = [:]
        for group in groups {
            let name = group.values["deviceName"]
            guard let kind = Self.deviceKind(platform: group.values["devicePlatform"], name: name) else { continue }
            byKind[kind, default: BreakdownTally()].add(group)
            if let name, !name.isEmpty { devices[kind, default: [:]][name, default: 0] += group.seconds }
        }
        let total = byKind.values.reduce(0) { $0 + $1.seconds }
        let ranked = byKind.sorted { ($0.value.seconds, $1.key) > ($1.value.seconds, $0.key) }.prefix(Self.breakdownGroupLimit)
        return await artistSections(
            ranked.map { ($0.key, $0.value) }, total: total, showsPlays: true, members: devices, snapshot: snapshot, hiddenIDs: hiddenIDs
        )
    }

    private func genresBreakdown(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightBreakdown {
        let groups = try await resolvedGroups(snapshot, by: ["genreNames", "artistName"], matching: .all, in: interval, sources: sources)
        var byGenre: [String: BreakdownTally] = [:]
        for group in groups {
            let names = (group.values["genreNames"] ?? "").components(separatedBy: ", ").filter { !$0.isEmpty }
            // A listen with several genres splits its time between them.
            for name in names { byGenre[name, default: BreakdownTally()].add(group, scale: 1 / Double(names.count)) }
        }
        let total = byGenre.values.reduce(0) { $0 + $1.seconds }
        let ranked = byGenre.sorted { ($0.value.seconds, $1.key) > ($1.value.seconds, $0.key) }.prefix(Self.breakdownGroupLimit)
        return await artistSections(ranked.map { ($0.key, $0.value) }, total: total, showsPlays: false, snapshot: snapshot, hiddenIDs: hiddenIDs)
    }

    private func decadesBreakdown(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightBreakdown {
        let groups = try await resolvedGroups(snapshot, by: ["year", "artistName"], matching: .withYear, in: interval, sources: sources)
        var byDecade: [Int: BreakdownTally] = [:]
        for group in groups {
            guard let year = group.values["year"].flatMap(Int.init), year > 0 else { continue }
            byDecade[year / 10 * 10, default: BreakdownTally()].add(group)
        }
        let total = byDecade.values.reduce(0) { $0 + $1.seconds }
        // Largest first, like the other breakdowns: the card's bars stay chronological, but the list leads with the
        // decade the headline names, not the 1950s at under 1%.
        return await artistSections(
            byDecade.sorted { ($0.value.seconds, $1.key) > ($1.value.seconds, $0.key) }.map { ("\($0.key)s", $0.value) },
            total: total, showsPlays: false, snapshot: snapshot, hiddenIDs: hiddenIDs
        )
    }

    private func sourcesBreakdown(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        labels: [String: String],
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightBreakdown {
        let groups = try await resolvedGroups(snapshot, by: ["sourceCompositeKey", "artistName"], matching: .all, in: interval, sources: sources)
        var bySource: [String: BreakdownTally] = [:]
        for group in groups {
            guard let key = group.values["sourceCompositeKey"] else { continue }
            bySource[key, default: BreakdownTally()].add(group)
        }
        // A section per source, by its own label, under the card's share it counts toward ("Your library").
        let shareNames = Self.sourceShareNames(Set(bySource.keys), labels: labels)
        let total = bySource.values.reduce(0) { $0 + $1.seconds }
        let ranked = bySource.map { (key: $0.key, title: labels[$0.key] ?? $0.key, tally: $0.value) }
            .sorted { ($0.tally.seconds, $1.title) > ($1.tally.seconds, $0.title) }.prefix(Self.breakdownGroupLimit)
        return await artistSections(
            ranked.map { ($0.title, $0.tally) }, total: total, showsPlays: true,
            groupNames: Dictionary(ranked.map { ($0.title, shareNames[$0.key] ?? $0.title) }, uniquingKeysWith: { first, _ in first }),
            snapshot: snapshot, hiddenIDs: hiddenIDs
        )
    }

    // MARK: - Artist Orbit

    /// The songs of one artist of the orbit: the level below the artists the orbit already shows.
    private func orbitBreakdown(
        _ snapshot: StatsSnapshot,
        artistID: String,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async -> InsightBreakdown {
        let name = snapshot.artists.first { $0.id == artistID }?.title ?? ""
        let candidates = snapshot.songs
            .filter { "\(StatsEntry.Kind.artist.rawValue):\(StatsArtistKey.key($0.subtitle))" == artistID }
            .sorted { ($0.seconds, $1.title) > ($1.seconds, $0.title) }
            .prefix(Self.artistsPerSection * 4)
        let hidden = await hiddenIDs(Array(candidates))
        let shown = candidates.filter { !hidden.contains($0.id) }.prefix(Self.artistsPerSection * 2)
        let rows = shown.enumerated().map { index, song in
            InsightRow(
                title: song.title,
                detail: "\(Self.count(song.plays, "play")) · \(Self.minutes(song.seconds))",
                entryID: song.id,
                section: index == 0 ? "Top Songs by \(name)" : nil
            )
        }
        return InsightBreakdown(rows: rows, entries: Array(shown))
    }

    // MARK: - Songs

    private struct RepeatPair: Sendable {
        let key: String
        let day: Date
        let plays: Int
    }

    private func repeatBreakdown(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightBreakdown {
        // One paged pass; only the best few hundred song-days are kept while it runs.
        let resolver = snapshot.artistNames
        let pairs = try await reader.reduceCompletedDays(
            in: interval, sources: sources, calendar: calendar, initial: [RepeatPair]()
        ) { pairs, day, counts in
            var plays: [String: Int] = [:]
            for count in counts { plays[Self.songKey(count.key, resolver: resolver), default: 0] += count.plays }
            for (key, total) in plays where total >= 2 { pairs.append(RepeatPair(key: key, day: day, plays: total)) }
            if pairs.count > 400 {
                pairs.sort { ($0.plays, $1.day) > ($1.plays, $0.day) }
                pairs.removeLast(pairs.count - 100)
            }
        }
        let entries = Dictionary(uniqueKeysWithValues: snapshot.songs.map { ($0.id, $0) })
        let ranked = pairs.sorted { ($0.plays, $1.day) > ($1.plays, $0.day) }
            .compactMap { pair in entries["\(StatsEntry.Kind.song.rawValue):\(pair.key)"].map { (pair, $0) } }
            .prefix(60)
        let hidden = await hiddenIDs(ranked.map(\.1))
        let shown = ranked.filter { !hidden.contains($0.1.id) }.prefix(20)
        let rows = shown.enumerated().map { index, item in
            InsightRow(
                title: item.1.title,
                detail: Self.count(item.0.plays, "play"),
                subtitle: "\(item.1.subtitle ?? Self.unknownArtistName) · \(dayName(item.0.day))",
                entryID: item.1.id,
                section: index == 0 ? "Biggest Repeat Days" : nil
            )
        }
        return InsightBreakdown(rows: rows, entries: shown.map(\.1))
    }

    private func skippedBreakdown(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightBreakdown {
        let skipped = try await skippedSongs(snapshot, interval: interval, sources: sources, limit: 40, hiddenIDs: hiddenIDs)
        let plays = Dictionary(uniqueKeysWithValues: snapshot.songs.map { ($0.id, $0.plays) })
        let rows = skipped.enumerated().map { index, item in
            InsightRow(
                title: item.entry.title,
                detail: [Self.count(item.skips, "skip"), plays[item.entry.id].map { Self.count($0, "play") }]
                    .compactMap { $0 }.joined(separator: " · "),
                subtitle: item.entry.subtitle,
                entryID: item.entry.id,
                section: index == 0 ? "Most Skipped" : nil
            )
        }
        return InsightBreakdown(rows: rows, entries: skipped.map(\.entry))
    }

    private func albumBreakdown(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightBreakdown {
        guard let album = await visibleTopAlbums(snapshot, hiddenIDs: hiddenIDs).first else { return InsightBreakdown() }
        let albumID = album.id
        let fetched = try await reader.trackTotals(in: interval, sources: sources)
        let totals = snapshot.artistNames.resolving(fetched).filter {
            Self.albumKey(album: $0.albumName, artist: $0.artistName).map { "\(StatsEntry.Kind.album.rawValue):\($0)" } == albumID
        }
        // Only the most-heard songs are listed, and only those are looked up in the library.
        let songs = Self.songs(from: totals).sorted { ($0.seconds, $1.title) > ($1.seconds, $0.title) }.prefix(Self.breakdownRowLimit)
        let hidden = await hiddenIDs(Array(songs))
        let shown = songs.filter { !hidden.contains($0.id) }
        let rows = shown.enumerated().map { index, song in
            InsightRow(
                title: song.title,
                detail: "\(Self.count(song.plays, "play")) · \(Self.minutes(song.seconds))",
                entryID: song.id,
                section: index == 0 ? "Songs on \(album.title)" : nil
            )
        }
        return InsightBreakdown(rows: rows, entries: shown)
    }
}
