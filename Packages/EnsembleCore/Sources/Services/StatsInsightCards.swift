import EnsembleDomain
import EnsemblePersistence
import Foundation

extension StatsService {
    /// Every insight card with data for the snapshot's period, in the default order. Songs and albums
    /// the user hid are passed over (`hiddenIDs` names them) but still count toward the totals. A period with too
    /// little listening leaves out the pattern and share cards (`StatsInsightMinimums`).
    public func insights(
        for snapshot: StatsSnapshot,
        sources: Set<String>? = nil,
        sourceLabels: [String: String] = [:],
        now: Date = Date(),
        playlists: @Sendable (Set<String>) async -> [String: StatsPlaylist] = { _ in [:] },
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String> = { _ in [] }
    ) async throws -> [InsightCard] {
        let cards = try await allInsights(
            for: snapshot, sources: sources, sourceLabels: sourceLabels, now: now, playlists: playlists, hiddenIDs: hiddenIDs
        )
        guard StatsInsightMinimums.isThin(snapshot) else { return cards }
        return cards.filter { !StatsInsightMinimums.patternKinds.contains($0.kind) }
    }

    /// Every card with data, before the period's total is weighed.
    func allInsights(
        for snapshot: StatsSnapshot,
        sources: Set<String>?,
        sourceLabels: [String: String],
        now: Date,
        playlists: @Sendable (Set<String>) async -> [String: StatsPlaylist],
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> [InsightCard] {
        guard let interval = snapshot.interval, !snapshot.isEmpty else { return [] }
        let profile = try await reader.timeProfile(in: interval, sources: sources, calendar: calendar)
        let total = snapshot.totalSeconds
        var cards: [InsightCard?] = []

        cards.append(listeningTime(snapshot, profile: profile, interval: interval, now: now))
        cards.append(listeningClock(profile))
        try Task.checkCancellation()
        cards.append(try await discovery(snapshot, interval: interval, sources: sources))
        cards.append(try await devices(interval: interval, sources: sources, total: total))
        try Task.checkCancellation()
        cards.append(try await genres(interval: interval, sources: sources, overall: total))
        cards.append(try await decades(interval: interval, sources: sources, overall: total))
        cards.append(try await sourceShares(interval: interval, sources: sources, labels: sourceLabels))
        try Task.checkCancellation()
        cards.append(try await onRepeat(snapshot, interval: interval, sources: sources, hiddenIDs: hiddenIDs))
        cards.append(await topAlbum(snapshot, hiddenIDs: hiddenIDs))
        cards.append(try await mostSkipped(snapshot, interval: interval, sources: sources, hiddenIDs: hiddenIDs))
        try Task.checkCancellation()
        cards.append(await artistOrbit(snapshot, hiddenIDs: hiddenIDs))
        cards.append(try await milestones(snapshot, interval: interval, sources: sources, profile: profile))
        cards.append(try await playlistsAndStations(snapshot, interval: interval, sources: sources, playlists: playlists))
        return cards.compactMap { $0 }
    }

    // MARK: - Helpers

    static func percent(_ fraction: Double) -> String {
        // A share that exists but rounds to nothing reads "<1%", not "0%".
        let rounded = Int((fraction * 100).rounded())
        return rounded == 0 && fraction > 0 ? "<1%" : "\(rounded)%"
    }

    static func count(_ n: Int, _ noun: String) -> String {
        "\(n.formatted()) \(noun)\(n == 1 ? "" : "s")"
    }

    /// "1,234 min", for dense rows and facts.
    static func minutes(_ seconds: TimeInterval) -> String {
        "\(minuteCount(seconds)) min"
    }

    /// "1,234 minutes", for sentences where the number is the subject.
    static func spelledMinutes(_ seconds: TimeInterval) -> String {
        count(roundedMinutes(seconds), "minute")
    }

    static func minuteCount(_ seconds: TimeInterval) -> String {
        roundedMinutes(seconds).formatted()
    }

    private static func roundedMinutes(_ seconds: TimeInterval) -> Int {
        seconds > 0 ? max(1, Int((seconds / 60).rounded())) : 0
    }

    func dayName(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day().year())
    }

    func hourName(_ hour: Int) -> String { Self.hourName(hour, calendar: calendar) }

    /// "5 PM": the one way Stats writes a clock hour, on cards, charts and the reel. The narrow space the system puts
    /// before AM/PM vanishes at display sizes (the reel's "5PM" beside the card's "5 PM"), so it becomes a full one.
    public static func hourName(_ hour: Int, calendar: Calendar = .current) -> String {
        guard let date = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour)) else { return "\(hour):00" }
        return date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).hour())
            .replacingOccurrences(of: "\u{202F}", with: "\u{00A0}")
    }

    // MARK: - Cards

    private func listeningTime(_ snapshot: StatsSnapshot, profile: ListenTimeProfile, interval: DateInterval, now: Date) -> InsightCard? {
        // All time pads its chart with empty earlier years; those are drawn but not averaged. Bars not begun yet are
        // room on the chart, not listening, and the bar still filling (today, this month) is drawn as "so far" but
        // left out of the averages, so a month a few days old never reads as a drop.
        let drawn = snapshot.buckets
        let padding = drawn.prefix { $0.start < interval.start }.count
        let started = drawn[padding...].prefix { $0.start <= now }
        guard !started.isEmpty else { return nil }
        let current = snapshot.inProgressBucket(at: now)
        let complete = current == nil ? started : started.dropLast()
        let range = snapshot.period.range
        let (noun, unit): (String, Calendar.Component) = switch range {
        case .week, .month: ("day", .day)
        case .sixMonths: ("week", .weekOfYear)
        case .year: ("month", .month)
        case .allTime: ("year", .year)
        }
        func average(_ bars: ArraySlice<StatsBucket>) -> Double {
            guard !bars.isEmpty else { return 0 }
            let clippedWeeks = Double(spanDays(bars, range: range, interval: interval)) / 7
            let barsCovered = range == .sixMonths ? clippedWeeks : Double(bars.count)
            return bars.reduce(0) { $0 + $1.minutes } / barsCovered
        }
        // The finished bars in two halves, set against each other only when each half spans a week or more.
        let split = complete.startIndex + complete.count / 2
        let earlier = complete[..<split], recent = complete[split...]
        let earlierAverage = average(earlier), recentAverage = average(recent)
        let halfDays = min(spanDays(earlier, range: range, interval: interval), spanDays(recent, range: range, interval: interval))
        let comparable = !earlier.isEmpty && halfDays >= Self.comparisonMinimumDays
        let change = comparable ? Self.notableChange(current: recentAverage, previous: earlierAverage, days: halfDays) : nil
        let earlierName = spanName(earlier, range: range, interval: interval)
        let recentName = spanName(recent, range: range, interval: interval)

        let headline = if let change {
            "On average, you listened \(change > 0 ? "more" : "less") during \(recentName) than during \(earlierName)."
        } else if current != nil {
            "You have listened for \(Self.spelledMinutes(snapshot.totalSeconds)) so far."
        } else {
            "You listened for \(Self.spelledMinutes(snapshot.totalSeconds))."
        }
        var facts: [String] = []
        if let streak = streakSummary(interval: interval, profile: profile, now: now) {
            facts.append(streak.current > 0
                ? "Current streak \(Self.count(streak.current, "day")) · longest \(Self.count(streak.longest, "day"))"
                : "Longest streak \(Self.count(streak.longest, "day")) · no current streak")
        }
        if comparable {
            facts += [
                "\(earlierName): \(Int(earlierAverage.rounded()).formatted()) min a \(noun) on average.",
                "\(recentName): \(Int(recentAverage.rounded()).formatted()) min a \(noun) on average.",
            ]
        }
        if current != nil, !complete.isEmpty {
            facts.append("\(noun == "day" ? "Today" : "This \(noun)") is still going, so it is left out of the averages.")
        }
        if let busiest = profile.daySeconds.max(by: { $0.value < $1.value }) {
            facts.append("Busiest day: \(dayName(busiest.key)), \(Self.minutes(busiest.value)).")
        }
        let byMonth = Dictionary(grouping: profile.daySeconds, by: { calendar.dateInterval(of: .month, for: $0.key)?.start ?? $0.key })
            .mapValues { $0.reduce(0) { $0 + $1.value } }
        if byMonth.count > 1, let month = byMonth.max(by: { $0.value < $1.value }) {
            facts.append("Busiest month: \(month.key.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.wide).year())), \(Self.minutes(month.value)).")
        }
        let points = drawn.map { InsightPoint(date: $0.start, value: $0.minutes, isPartial: $0.start == current?.start) }
        return InsightCard(
            kind: .listeningTime, headline: headline,
            number: complete.isEmpty ? StatsService.minuteCount(snapshot.totalSeconds) : "\(Int(average(complete).rounded()).formatted())",
            numberCaption: complete.isEmpty ? "minutes so far" : "minutes a \(noun), on average",
            facts: facts,
            chart: comparable
                // The trend stops at the bar still filling: its average lines cover finished bars only.
                ? .trend(
                    points: Array(points[..<started.endIndex]),
                    splitIndex: split, earlierAverage: earlierAverage, recentAverage: recentAverage, unit: unit
                )
                : .series(points: points, unit: unit, valueName: "Minutes"),
            trend: change.map { $0 > 0 ? .up : .down },
            // The reel's first page already says the total; this page adds the average and, when there is one, the trend.
            reelLine: change == nil ? "" : headline
        )
    }

    /// Where a chart bar of `range` that starts at `start` ends, as `buckets(for:in:)` cut it.
    private func bucketEnd(_ start: Date, range: StatsRange, interval: DateInterval) -> Date {
        min(calendar.dateInterval(of: range.barUnit, for: start)?.end ?? interval.end, interval.end)
    }

    /// Calendar days from the first bar's start to the last bar's end; 0 for no bars.
    private func spanDays(_ bars: ArraySlice<StatsBucket>, range: StatsRange, interval: DateInterval) -> Int {
        guard let first = bars.first, let last = bars.last else { return 0 }
        return calendar.dateComponents([.day], from: first.start, to: bucketEnd(last.start, range: range, interval: interval)).day ?? 0
    }

    /// The dates some bars cover, at the bars' own grain: "Nov 1 – 14", "Jan – Jun", "2021 – 2023".
    private func spanName(_ bars: ArraySlice<StatsBucket>, range: StatsRange, interval: DateInterval) -> String {
        guard let first = bars.first, let last = bars.last else { return "" }
        let end = bucketEnd(last.start, range: range, interval: interval).addingTimeInterval(-1)
        let style = Date.IntervalFormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        let grained = switch range {
        case .week, .month, .sixMonths: style.month(.abbreviated).day()
        case .year: style.month(.abbreviated)
        case .allTime: style.year()
        }
        return (first.start..<max(first.start, end)).formatted(grained)
    }

    private func listeningClock(_ profile: ListenTimeProfile) -> InsightCard? {
        guard let peak = profile.clockSeconds.enumerated().max(by: { $0.element < $1.element }), peak.element > 0 else { return nil }
        let weekday = peak.offset / 24 + 1, hour = peak.offset % 24
        let dayName = calendar.weekdaySymbols[weekday - 1]
        let byHour = (0..<24).map { hour in (0..<7).reduce(0.0) { $0 + profile.clockSeconds[$1 * 24 + hour] } }
        let byWeekday = (0..<7).map { day in (0..<24).reduce(0.0) { $0 + profile.clockSeconds[day * 24 + $1] } }
        // "On Wednesdays" is a habit only when Wednesday came round more than once; one Wednesday is a day.
        func recurs(_ weekday: Int) -> Bool {
            profile.daySeconds.filter { $0.value > 0 && calendar.component(.weekday, from: $0.key) == weekday }.count
                >= StatsInsightMinimums.recurringWeekdayMinimumDates
        }
        let recurring = recurs(weekday)
        var facts: [String] = []
        if let busiestWeekday = byWeekday.enumerated().max(by: { $0.element < $1.element }) {
            let name = calendar.weekdaySymbols[busiestWeekday.offset]
            facts.append(recurs(busiestWeekday.offset + 1) ? "Your busiest day of the week is \(name)." : "Your busiest day was \(name).")
        }
        if let busiestHour = byHour.enumerated().max(by: { $0.element < $1.element }) {
            facts.append("Across all days, you listen most around \(hourName(busiestHour.offset)).")
        }
        return InsightCard(
            kind: .listeningClock,
            headline: recurring ? "Your peak hour is \(hourName(hour)) on \(dayName)s." : "Your peak hour was \(hourName(hour)) on \(dayName).",
            number: hourName(hour), numberCaption: recurring ? "peak hour, \(dayName)s" : "peak hour, \(dayName)",
            facts: facts,
            chart: .clock(minutes: profile.clockSeconds.map { $0 / 60 }, firstWeekday: calendar.firstWeekday)
        )
    }

    /// The longest run of consecutive local days in `days` (sorted, start-of-day, not empty), the day it
    /// ended, and the length of the last run. Steps are calendar days from the start of a day: a day
    /// skipped at midnight by a clock change starts at 01:00, and adding 24 hours would miss the next day.
    func streakRuns(of days: [Date]) -> (longest: Int, longestEnd: Date, last: Int) {
        var longest = 0, longestEnd = days[0], run = 0
        var previous: Date?
        for day in days {
            run = previous.flatMap { shifted($0, .day, 1) } == day ? run + 1 : 1
            if run > longest { longest = run; longestEnd = day }
            previous = day
        }
        return (longest, longestEnd, run)
    }

    /// The run still going (0 once it has ended), the longest run, and when it ended, for the days with listening.
    func streakSummary(interval: DateInterval, profile: ListenTimeProfile, now: Date) -> (current: Int, longest: Int, longestEnd: Date)? {
        let days = profile.daySeconds.filter { $0.value > 0 }.keys.sorted()
        guard !days.isEmpty else { return nil }
        let (longest, longestEnd, run) = streakRuns(of: days)
        // The run that is still going: it ends today or yesterday, in a period that reaches today.
        let today = calendar.startOfDay(for: now)
        var current = 0
        if interval.contains(today) || interval.end == today {
            let yesterday = shifted(today, .day, -1)
            if let last = days.last, last == today || last == yesterday { current = run }
        }
        return (current, longest, longestEnd)
    }

    private func discovery(_ snapshot: StatsSnapshot, interval: DateInterval, sources: Set<String>?) async throws -> InsightCard? {
        guard let (newArtists, _) = try await firstHeard(snapshot, interval: interval, sources: sources) else { return nil }
        let newSeconds = newArtists.reduce(0) { $0 + $1.seconds }
        let featured = newArtists.filter { $0.title != Self.unknownArtistName }.max { $0.seconds < $1.seconds }
        let total = max(snapshot.totalSeconds, 1)
        let fraction = min(newSeconds / total, 1)
        return InsightCard(
            kind: .discovery,
            headline: "You discovered \(Self.count(newArtists.count, "new artist")), \(Self.percent(fraction)) of your listening time.",
            number: "\(newArtists.count.formatted())", numberCaption: newArtists.count == 1 ? "artist first heard in this period" : "artists first heard in this period",
            facts: [
                "New artists took \(Self.minutes(newSeconds)) of \(Self.minutes(snapshot.totalSeconds)).",
                "A new artist is one you had not played before this period began.",
            ],
            chart: .shares(valueName: "Minutes", [
                InsightShare(label: "New artists", value: newSeconds / 60, fraction: fraction),
                InsightShare(label: "Familiar artists", value: (total - newSeconds) / 60, fraction: 1 - fraction),
            ]),
            featuredEntry: featured,
            reelLine: featured.map { "Led by \($0.title), \(Self.percent(fraction)) of your listening time" }
                ?? "\(Self.percent(fraction)) of your listening time"
        )
    }

    /// The artists first heard in the snapshot's period, and when each artist (by entry id) was first heard.
    /// Nil when nothing earlier exists to compare with or no artist is new.
    func firstHeard(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?
    ) async throws -> (newArtists: [StatsEntry], firstByEntry: [String: Date])? {
        let firsts = try await reader.firstListens(before: interval.end, sources: sources)
        guard let earliest = firsts.values.min(), earliest < interval.start else { return nil }
        let resolver = snapshot.artistNames
        var firstByArtist: [String: Date] = [:]
        for (name, date) in firsts {
            let key = StatsArtistKey.key(resolver.resolve(name))
            firstByArtist[key] = min(firstByArtist[key] ?? date, date)
        }
        let prefix = "\(StatsEntry.Kind.artist.rawValue):"
        var firstByEntry: [String: Date] = [:]
        for entry in snapshot.artists {
            if let first = firstByArtist[String(entry.id.dropFirst(prefix.count))] { firstByEntry[entry.id] = first }
        }
        let newArtists = snapshot.artists.filter { (firstByEntry[$0.id] ?? .distantPast) >= interval.start }
        return newArtists.isEmpty ? nil : (newArtists, firstByEntry)
    }

    private func devices(interval: DateInterval, sources: Set<String>?, total: TimeInterval) async throws -> InsightCard? {
        let groups = try await reader.groups(by: ["devicePlatform", "deviceName"], matching: .all, in: interval, sources: sources)
        var byKind: [String: TimeInterval] = [:]
        for group in groups {
            guard let kind = Self.deviceKind(platform: group.values["devicePlatform"], name: group.values["deviceName"]) else { continue }
            byKind[kind, default: 0] += group.seconds
        }
        let known = byKind.values.reduce(0, +)
        guard known > 0, byKind.count >= StatsInsightMinimums.shareMinimumGroups,
              let top = byKind.max(by: { $0.value < $1.value }) else { return nil }
        let shares = byKind.sorted { $0.value > $1.value }.prefix(6).map {
            InsightShare(label: $0.key, value: $0.value / 60, fraction: $0.value / known)
        }
        let coverage = min(known / max(total, 1), 1)
        // Say how much is covered only when some listening has no device recorded.
        let facts = coverage < 0.995
            ? ["Device information covers \(Self.percent(coverage)) of your listening time."]
            : []
        return InsightCard(
            kind: .devices,
            headline: "\(Self.percent(top.value / known)) of \(Self.whole(known: known, overall: total, qualifier: "with a known device")) was on \(Self.deviceKindInSentence(top.key)).",
            number: "\(byKind.count)", numberCaption: byKind.count == 1 ? "kind of device" : "kinds of device",
            facts: facts,
            chart: .shares(valueName: "Minutes", Array(shares))
        )
    }

    /// The kind of device a listen was heard on (iPhone, iPad, Mac, Apple TV, Apple Watch, Web), from the platform a
    /// source recorded; device names, which can be a person's or a host's, are left to the breakdown. Nil when
    /// neither is known.
    static func deviceKind(platform: String?, name: String?) -> String? {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let platform = platform?.trimmingCharacters(in: .whitespacesAndNewlines), !platform.isEmpty else {
            return name.isEmpty ? nil : "Other"
        }
        switch platform.lowercased().replacingOccurrences(of: " ", with: "") {
        // Plex reports iPads as iOS too; their names usually say so.
        case "ios": return name.localizedCaseInsensitiveContains("iPad") ? "iPad" : "iPhone"
        case "ipados": return "iPad"
        case "macos", "macosx", "osx": return "Mac"
        case "tvos": return "Apple TV"
        case "watchos": return "Apple Watch"
        case "chrome", "safari", "firefox", "edge", "microsoftedge", "opera", "web": return "Web"
        default: return platform
        }
    }

    /// A device kind as a sentence names it: "on iPhone", "on the web", "on other devices".
    private static func deviceKindInSentence(_ kind: String) -> String {
        switch kind {
        case "Web": return "the web"
        case "Other": return "other devices"
        default: return kind
        }
    }

    /// What a share is a share of: all listening when the attribute covers it, else only the listening that has it,
    /// so "80% of your listening" is never said of a part.
    static func whole(known: TimeInterval, overall: TimeInterval?, qualifier: String) -> String {
        overall.map { known < $0 * 0.995 } == true ? "your listening \(qualifier)" : "your listening time"
    }

    private func genres(interval: DateInterval, sources: Set<String>?, overall: TimeInterval) async throws -> InsightCard? {
        let groups = try await reader.groups(by: ["genreNames"], matching: .all, in: interval, sources: sources)
        var byGenre: [String: TimeInterval] = [:]
        for group in groups {
            let names = (group.values["genreNames"] ?? "").components(separatedBy: ", ").filter { !$0.isEmpty }
            // A listen with several genres splits its time between them.
            for name in names { byGenre[name, default: 0] += group.seconds / Double(names.count) }
        }
        return shareCard(.genres, from: byGenre, noun: "genre", overall: overall, qualifier: "with a known genre", sentence: { "\($0) made up \($1) of \($2)." })
    }

    private func decades(interval: DateInterval, sources: Set<String>?, overall: TimeInterval) async throws -> InsightCard? {
        let groups = try await reader.groups(by: ["year"], matching: .withYear, in: interval, sources: sources)
        var byDecade: [Int: TimeInterval] = [:]
        for group in groups {
            guard let year = group.values["year"].flatMap(Int.init), year > 0 else { continue }
            byDecade[year / 10 * 10, default: 0] += group.seconds
        }
        let labelled = Dictionary(uniqueKeysWithValues: byDecade.map { ("\($0.key)s", $0.value) })
        return shareCard(.decades, from: labelled, noun: "decade", chronological: true, maxRows: 12, overall: overall, qualifier: "with a known year",
                         sentence: { "Music from the \($0) made up \($1) of \($2)." })
    }

    /// What the Sources card calls the user's own (Plex) music when it sits beside Apple Music: one share, however many
    /// libraries and servers it spans, since a listener need not know what those are.
    public static let ownLibraryLabel = "Your library"

    /// The share each source's listening counts toward: with Apple Music beside other sources, Apple Music and
    /// `ownLibraryLabel`; otherwise each source by its label. Keyed by source key.
    static func sourceShareNames(_ keys: Set<String>, labels: [String: String]) -> [String: String] {
        let appleMusic = MusicSourceIdentifier.appleMusic.compositeKey
        let rollsUp = keys.contains(appleMusic) && keys.contains { $0 != appleMusic }
        return Dictionary(uniqueKeysWithValues: keys.map { key in
            (key, rollsUp && key != appleMusic ? ownLibraryLabel : labels[key] ?? key)
        })
    }

    /// Needs two or more shares (see `sourceShareNames`) with listening. The big number is the largest share, so
    /// the reel leads with it rather than a count of sources.
    private func sourceShares(
        interval: DateInterval,
        sources: Set<String>?,
        labels: [String: String]
    ) async throws -> InsightCard? {
        let groups = try await reader.groups(by: ["sourceCompositeKey"], matching: .all, in: interval, sources: sources)
        var byKey: [String: TimeInterval] = [:]
        for group in groups {
            guard let key = group.values["sourceCompositeKey"], group.seconds > 0 else { continue }
            byKey[key, default: 0] += group.seconds
        }
        let names = Self.sourceShareNames(Set(byKey.keys), labels: labels)
        var byShare: [String: TimeInterval] = [:]
        for (key, seconds) in byKey { byShare[names[key] ?? key, default: 0] += seconds }
        guard var card = shareCard(.sources, from: byShare, noun: "source", sentence: { "\($0) accounted for \($1) of \($2)." }),
              case let .shares(_, shares) = card.chart else { return nil }
        let ranked = shares.sorted { $0.fraction > $1.fraction }
        func from(_ share: InsightShare) -> String {
            "from \(share.label == Self.ownLibraryLabel ? "your library" : share.label)"
        }
        card.number = Self.percent(ranked[0].fraction)
        card.numberCaption = from(ranked[0])
        card.reelLine = "\(Self.percent(ranked[1].fraction)) \(from(ranked[1]))" + (ranked.count > 2 ? ", and the rest from others" : "")
        return card
    }

    /// A card of horizontal bars: the shares of `values`, the largest named in the sentence.
    private func shareCard(
        _ kind: InsightKind,
        from values: [String: TimeInterval],
        noun: String,
        chronological: Bool = false,
        maxRows: Int = 6,
        overall: TimeInterval? = nil,
        qualifier: String = "",
        sentence: (_ top: String, _ percent: String, _ whole: String) -> String
    ) -> InsightCard? {
        let total = values.values.reduce(0, +)
        guard total > 0, values.count >= StatsInsightMinimums.shareMinimumGroups,
              let top = values.max(by: { $0.value < $1.value }) else { return nil }
        var ranked = values.sorted { $0.value > $1.value }.prefix(maxRows).map { $0 }
        if chronological { ranked.sort { $0.key < $1.key } }
        return InsightCard(
            kind: kind,
            headline: sentence(top.key, Self.percent(top.value / total), Self.whole(known: total, overall: overall, qualifier: qualifier)),
            number: "\(values.count.formatted())", numberCaption: values.count == 1 ? noun : "\(noun)s",
            // Say so when only part of the listening has this attribute, so the total agrees with the others.
            facts: ["\(top.key) led with \(Self.minutes(top.value)) of \(Self.minutes(total))\(overall.map { total < $0 * 0.995 } == true ? " \(qualifier)" : "")."],
            chart: .shares(valueName: "Minutes", ranked.map {
                InsightShare(label: $0.key, value: $0.value / 60, fraction: $0.value / total)
            })
        )
    }

    /// The best single day of one song across every copy of it.
    private struct RepeatDay: Sendable {
        let songKey: String
        let day: Date
        let plays: Int
        let entryID: String
    }

    /// The song with the most completed plays on one local day, counting every copy of a merged song.
    /// One paged pass over completed listens in time order, holding a single day's songs at a time.
    private func onRepeat(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightCard? {
        let resolver = snapshot.artistNames
        let best = try await reader.reduceCompletedDays(
            in: interval, sources: sources, calendar: calendar, initial: [String: RepeatDay]()
        ) { best, day, counts in
            var plays: [String: Int] = [:]
            for count in counts { plays[Self.songKey(count.key, resolver: resolver), default: 0] += count.plays }
            for (key, total) in plays where total >= 2 {
                if let known = best[key], known.plays >= total { continue }
                best[key] = RepeatDay(songKey: key, day: day, plays: total, entryID: "\(StatsEntry.Kind.song.rawValue):\(key)")
            }
        }
        guard !best.isEmpty else { return nil }
        let entries = Dictionary(uniqueKeysWithValues: snapshot.songs.map { ($0.id, $0) })
        let ranked = best.values.sorted { ($0.plays, $1.day) > ($1.plays, $0.day) }.filter { entries[$0.entryID] != nil }
        // Only the days whose songs were checked can win; when all of them are hidden there is no card.
        let candidates = Array(ranked.prefix(100))
        let hidden = await hiddenIDs(candidates.compactMap { entries[$0.entryID] })
        guard let winner = candidates.first(where: { !hidden.contains($0.entryID) }), let entry = entries[winner.entryID] else { return nil }
        let key = winner.songKey
        let perDay = try await reader.reduceCompletedDays(
            in: interval, sources: sources, calendar: calendar, initial: [Date: Int]()
        ) { perDay, day, counts in
            let plays = counts.filter { Self.songKey($0.key, resolver: resolver) == key }.reduce(0) { $0 + $1.plays }
            if plays > 0 { perDay[day] = plays }
        }
        return InsightCard(
            kind: .onRepeat,
            headline: "You played \(entry.title) \(Self.count(winner.plays, "time")) on \(dayName(winner.day)).",
            number: "\(winner.plays.formatted())", numberCaption: "plays in one day",
            facts: [
                "\(entry.title) by \(entry.subtitle ?? StatsService.unknownArtistName).",
                "\(entry.title) had \(Self.count(entry.plays, "play")) in all this period.",
            ],
            // Plays per bar of the period's natural unit (days, weeks or months), empty ones included.
            chart: .series(
                points: snapshot.buckets.enumerated().map { index, bucket in
                    let end = index + 1 < snapshot.buckets.count ? snapshot.buckets[index + 1].start : interval.end
                    let plays = perDay.filter { $0.key >= bucket.start && $0.key < end }.reduce(0) { $0 + $1.value }
                    return InsightPoint(date: bucket.start, value: Double(plays))
                },
                unit: snapshot.period.range.barUnit, valueName: "Plays"
            ),
            featuredEntry: entry,
            reelLine: "\(entry.title) by \(entry.subtitle ?? StatsService.unknownArtistName), on \(dayName(winner.day))"
        )
    }

    func visibleTopAlbums(
        _ snapshot: StatsSnapshot,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async -> [StatsEntry] {
        let candidates = snapshot.topAlbums(by: .minutes, limit: 20)
        let hidden = await hiddenIDs(candidates)
        return candidates.filter { !hidden.contains($0.id) }
    }

    private func topAlbum(
        _ snapshot: StatsSnapshot,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async -> InsightCard? {
        let visible = await visibleTopAlbums(snapshot, hiddenIDs: hiddenIDs)
        // One album is not a top album, and its share would be all of the listening.
        guard visible.count >= StatsInsightMinimums.shareMinimumGroups, let top = visible.first else { return nil }
        let shown = visible.prefix(5)
        let total = max(snapshot.totalSeconds, 1)
        return InsightCard(
            kind: .topAlbum,
            headline: "\(top.title) by \(top.subtitle ?? StatsService.unknownArtistName) was your top album.",
            number: "\(Int((top.seconds / 60).rounded()).formatted())", numberCaption: "minutes",
            facts: [
                "\(Self.percent(top.seconds / total)) of your listening time.",
                "\(Self.count(top.plays, "completed play")) across its songs.",
            ],
            chart: .shares(valueName: "Minutes", shown.map {
                InsightShare(label: $0.title, value: $0.seconds / 60, fraction: $0.seconds / total)
            })
        )
    }

    /// The songs skipped most, each with its skip count, hidden ones passed over. Copies of one song on
    /// two sources count together.
    func skippedSongs(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        limit: Int,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> [(entry: StatsEntry, skips: Int)] {
        let fetched = try await reader.groups(
            by: ["sourceCompositeKey", "trackKey", "title", "artistName", "albumName"], matching: .skippedOnly,
            in: interval, sources: sources
        )
        let groups = snapshot.artistNames.resolving(fetched)
        var bySong: [String: (entry: StatsEntry, skips: Int)] = [:]
        for group in groups {
            guard let sourceKey = group.values["sourceCompositeKey"], let trackKey = group.values["trackKey"],
                  let title = group.values["title"],
                  let key = Self.songKey(title: title, artist: group.values["artistName"], album: group.values["albumName"]) else { continue }
            let entry = StatsEntry(
                kind: .song, id: "song:\(key)", title: title, subtitle: group.values["artistName"],
                seconds: 0, plays: 0, sourceCompositeKey: sourceKey, trackKey: trackKey
            )
            bySong[key] = (bySong[key]?.entry ?? entry, (bySong[key]?.skips ?? 0) + group.listens)
        }
        let ranked = Array(
            bySong.values.sorted { lhs, rhs in
                if lhs.skips != rhs.skips { return lhs.skips > rhs.skips }
                let titleOrder = lhs.entry.title.localizedStandardCompare(rhs.entry.title)
                if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
                return lhs.entry.id < rhs.entry.id
            }.prefix(limit))
        let hidden = await hiddenIDs(ranked.map(\.entry))
        return ranked.filter { !hidden.contains($0.entry.id) }
    }

    private func mostSkipped(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        sources: Set<String>?,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightCard? {
        let visible = try await skippedSongs(snapshot, interval: interval, sources: sources, limit: 15, hiddenIDs: hiddenIDs)
        guard let top = visible.first else { return nil }
        let total = Double(visible.prefix(5).reduce(0) { $0 + $1.skips })
        return InsightCard(
            kind: .mostSkipped,
            headline: "\(top.entry.title) is the song you skipped most, \(Self.count(top.skips, "time")).",
            number: "\(top.skips.formatted())", numberCaption: top.skips == 1 ? "skip" : "skips",
            facts: [
                "By \(top.entry.subtitle ?? StatsService.unknownArtistName).",
                "A skip is moving on after at least two seconds but before 90% of the song.",
            ],
            chart: .shares(valueName: "Skips", visible.prefix(5).map {
                InsightShare(label: $0.entry.title, value: Double($0.skips), fraction: Double($0.skips) / max(total, 1))
            }),
            reelLine: "\(top.entry.title) by \(top.entry.subtitle ?? StatsService.unknownArtistName)"
        )
    }
}
