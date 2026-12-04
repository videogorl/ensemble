#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

// The reel's pages, its covers, and the story-sized still a page is shared as.

extension StatsRankingKind {
    init(_ kind: StatsEntry.Kind) {
        switch kind {
        case .song: self = .songs
        case .artist: self = .artists
        case .album: self = .albums
        }
    }
}

/// The reel's covers, resolved ahead of its pages at two bounded sizes. Pages draw them inside a fixed frame and
/// shape, so artwork never arrives inside an entrance and moves with it as one; a page's shared still is drawn from
/// the same images.
struct ReelCovers {
    enum Size: String {
        /// A page's hero and the orbit's centre.
        case lead
        /// Runners-up, orbit circles, part tiles and the first page's mosaic.
        case small

        var artworkSize: ArtworkSize { self == .lead ? .large : .card }
    }

    private var images: [String: PlatformImage] = [:]

    private static func key(_ entry: StatsEntry, _ size: Size) -> String { "\(size.rawValue)|\(entry.id)" }

    func image(_ entry: StatsEntry, _ size: Size) -> PlatformImage? { images[Self.key(entry, size)] }

    mutating func set(_ image: PlatformImage, for entry: StatsEntry, _ size: Size) {
        images[Self.key(entry, size)] = image
    }

    /// The covers a page draws, its hero first; only entries with a library row to draw from.
    static func wanted(for page: HighlightReel.Page, in reel: HighlightReel) -> [(entry: StatsEntry, size: Size)] {
        func lead(_ entries: [StatsEntry]) -> [(entry: StatsEntry, size: Size)] {
            entries.prefix(1).map { ($0, .lead) } + entries.dropFirst().map { ($0, .small) }
        }
        let entries: [(entry: StatsEntry, size: Size)]
        switch page {
        case .total: entries = HighlightsMosaic.entries(in: reel).map { ($0, .small) }
        case .artist: entries = lead(reel.orbitArtists)
        case .song: entries = lead(reel.songs)
        case .album: entries = lead(reel.albums)
        case .byPart(let kind): entries = (reel.partTiles[kind] ?? []).compactMap(\.entry).map { ($0, .small) }
        case .insight(let card): entries = card.featuredEntry.map { [($0, .lead)] } ?? []
        case .busiestParts, .summary: entries = []
        }
        return entries.filter { reelHasCover(StatsRankingKind($0.entry.kind), $0.entry, in: reel) }
    }
}

/// Whether an entry has a cover to show: a library row that is not hidden.
func reelHasCover(_ kind: StatsRankingKind, _ entry: StatsEntry, in reel: HighlightReel) -> Bool {
    let items = reel.items
    guard !items.hidden.contains(entry.id) else { return false }
    switch kind {
    case .songs: return items.tracks[entry.id] != nil
    case .artists: return items.artists[entry.id] != nil
    case .albums: return items.albums[entry.id] != nil || items.tracks[entry.id] != nil
    }
}

/// One cover in a fixed frame and shape (a circle for an artist): a placeholder until its image is in, which then
/// fades in in place.
struct ReelCover: View {
    let entry: StatsEntry
    let image: PlatformImage?
    let dimension: CGFloat

    private var radius: CGFloat {
        entry.kind == .artist ? dimension / 2 : ArtworkCornerRadius.square(for: dimension)
    }

    private var placeholderIcon: String {
        switch entry.kind {
        case .song: return EnsembleDesign.Icon.musicNote
        case .artist: return EnsembleDesign.Icon.artist
        case .album: return EnsembleDesign.Icon.album
        }
    }

    var body: some View {
        ZStack {
            EnsembleDesign.Color.placeholderArtwork
            Image(systemName: placeholderIcon)
                .font(.system(size: dimension * 0.3))
                .foregroundColor(EnsembleDesign.Color.placeholderArtworkIcon)
            if let image {
                Image(platformImage: image).resizable().scaledToFill().transition(.opacity)
            }
        }
        .frame(width: dimension, height: dimension)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .animation(.easeOut(duration: 0.3), value: image != nil)
    }
}

/// Brings a piece of a page in when `on` turns true: a fade with, unless Reduce Motion is on, a slide up or a scale,
/// each piece a little after the one before it (or after `delay`). `quick` is a fade of 0.15 s with no movement, for a
/// number that is about to count and so must not also slide.
struct Reveal: ViewModifier {
    let on: Bool
    let order: Int
    let slides: Bool
    var scales = false
    var quick = false
    var delay: Double?

    func body(content: Content) -> some View {
        content
            .opacity(on ? 1 : 0)
            .offset(y: on || !slides || scales || quick ? 0 : 18)
            .scaleEffect(on || !slides || !scales || quick ? 1 : 0.85)
            .animation(quick ? .easeOut(duration: 0.15) : .easeOut(duration: 0.55).delay(delay ?? Double(order) * 0.12), value: on)
    }
}

/// A whole number that counts up in place. Its width is fixed by the final value (monospaced digits, a size chosen
/// from the digit count and the room), so nothing jitters or clips while the digits roll.
private struct CountingNumber: View {
    let value: Int
    let target: Int
    let width: CGFloat
    let base: CGFloat

    private var size: CGFloat {
        min(base, width / (CGFloat(max(target.formatted().count, 1)) * 0.62))
    }

    /// The shown digits right-aligned in the final value's layout, the leading places transparent, so the text is
    /// always as wide as the final number and growing digits never shift it sideways.
    private var text: AttributedString {
        let template = Array(target.formatted())
        let shown = Array(value.formatted())
        var result = AttributedString()
        for character in template.prefix(max(template.count - shown.count, 0)) {
            var pad = AttributedString(character.isNumber ? "0" : String(character))
            pad.foregroundColor = .clear
            result += pad
        }
        return result + AttributedString(String(shown))
    }

    var body: some View {
        Text(text)
            .contentTransition(.numericText(value: Double(value)))
            .font(.system(size: size, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity)
    }
}

/// A mosaic of the period's covers behind the total page, drifting slowly (still under Reduce Motion and in a shared
/// still), darkened so the number stays legible over it. Small covers, up to `HighlightReel.mosaicCoverCount` distinct
/// ones before any repeats, each row shifted so a repeat never sits under itself. It is a layer of the reel itself,
/// not part of the page view: its rotated, scaled grid is wider than the screen by design, and anything inside the
/// page's view hierarchy (even hidden from accessibility, even as a background) was reported as part of the page
/// element's frame, 594 pt wide on a 402 pt screen. The reel's background is clipped.
struct HighlightsMosaic: View {
    let reel: HighlightReel
    let covers: ReelCovers
    var still = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    @State private var drifting = false

    private static let columns = 7
    private static let spacing: CGFloat = 8

    private var drifts: Bool { !still && !reduceMotion }

    /// The covers the mosaic draws, albums first, then artists.
    static func entries(in reel: HighlightReel) -> [StatsEntry] {
        reel.mosaicEntries.filter { reelHasCover(StatsRankingKind($0.kind), $0, in: reel) }
    }

    var body: some View {
        let entries = Self.entries(in: reel)
        if entries.count >= 3 {
            GeometryReader { proxy in
                // About five covers across once the grid is scaled up; seven columns leave room for the drift.
                let tile = proxy.size.width / 5.6
                let rows = Int((proxy.size.height / (tile + Self.spacing)).rounded(.up)) + 2
                VStack(spacing: Self.spacing) {
                    ForEach(0..<rows, id: \.self) { row in
                        HStack(spacing: Self.spacing) {
                            ForEach(0..<Self.columns, id: \.self) { column in
                                let entry = entries[(row * (Self.columns + 2) + column) % entries.count]
                                ReelCover(entry: entry, image: covers.image(entry, .small), dimension: tile)
                            }
                        }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                // The endless drift animates this offset and nothing else. Started with `withAnimation`, it also took
                // hold of the covers' sizes as they were laid out, so each image crept towards its frame for 18 s
                // while its shape stood still.
                .animation(drifts ? .easeInOut(duration: 18).repeatForever(autoreverses: true) : nil) { grid in
                    grid.offset(x: drifting ? -tile * 0.3 : tile * 0.3, y: drifting ? tile * 0.15 : -tile * 0.15)
                }
                .rotationEffect(.degrees(-8))
                .scaleEffect(1.25)
                .brightness(-0.2)
                .opacity(still || revealed ? 0.3 : 0)
                .blur(radius: 1.5)
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                guard !still else { return }
                withAnimation(.easeOut(duration: 0.8)) { revealed = true }
                drifting = drifts
            }
        }
    }
}

/// The top artist in the middle of the orbit and the next ones around it, sized by their share of the period, drawn
/// with the Insights orbit's layout. Not interactive; it turns slowly unless Reduce Motion is on or it is a still.
private struct ReelOrbit: View {
    let artists: [StatsEntry]
    let total: TimeInterval
    let covers: ReelCovers
    let still: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = 0.0

    var body: some View {
        OrbitDiagram(
            ids: artists.map(\.id), fractions: artists.map { $0.seconds / max(total, 1) }, labelHeight: 0, gap: 6,
            centreFraction: 0.32, phase: phase, ringColor: .white.opacity(0.2)
        ) { placement in
            let entry = artists[placement.index]
            let isCentre = placement.index == 0
            ReelCover(entry: entry, image: covers.image(entry, isCentre ? .lead : .small), dimension: placement.diameter)
                .overlay(Circle().stroke(.white.opacity(isCentre ? 0.9 : 0.45), lineWidth: isCentre ? 2 : 1))
                .shadow(color: .black.opacity(isCentre ? 0.35 : 0.2), radius: isCentre ? 12 : 4, y: isCentre ? 6 : 2)
        }
        .onAppear {
            guard !still, !reduceMotion else { return }
            withAnimation(.linear(duration: 240).repeatForever(autoreverses: false)) { phase = 360 }
        }
    }
}

/// How a page names a part of its period.
enum ReelPartName {
    /// "Jan", "Nov 2 – 8", "Wed": a tile's label.
    static func short(_ part: StatsPeriodPart, unit: StatsPeriodParts.Unit) -> String {
        switch unit {
        case .month: return part.interval.start.formatted(.dateTime.month(.abbreviated))
        case .week: return weekRange(part)
        case .day: return part.interval.start.formatted(.dateTime.weekday(.abbreviated))
        }
    }

    /// "January", "Nov 2 – 8", "Wednesday": a list row or a page's title.
    static func long(_ part: StatsPeriodPart, unit: StatsPeriodParts.Unit) -> String {
        switch unit {
        case .month: return part.interval.start.formatted(.dateTime.month(.wide))
        case .week: return weekRange(part)
        case .day: return part.interval.start.formatted(.dateTime.weekday(.wide))
        }
    }

    /// "March", "Week of November 2", "Wednesday": what VoiceOver says.
    static func spoken(_ part: StatsPeriodPart, unit: StatsPeriodParts.Unit) -> String {
        unit == .week ? StatsFormat.barName(part.interval.start, unit: .weekOfYear) : long(part, unit: unit)
    }

    private static func weekRange(_ part: StatsPeriodPart) -> String {
        let last = part.interval.end.addingTimeInterval(-1)
        return Calendar.current.isDate(part.interval.start, inSameDayAs: last)
            ? part.interval.start.formatted(.dateTime.month(.abbreviated).day())
            : (part.interval.start..<last).formatted(.interval.month(.abbreviated).day())
    }

    static func unitTitle(_ unit: StatsPeriodParts.Unit) -> String {
        switch unit {
        case .month: return "Month"
        case .week: return "Week"
        case .day: return "Day"
        }
    }

    /// "Top Months", the busiest-parts page's title.
    static func busiestTitle(_ unit: StatsPeriodParts.Unit) -> String { "Top \(unitTitle(unit))s" }

    /// "Top Artist Each Month", a by-part page's title.
    static func byPartTitle(_ kind: StatsEntry.Kind, unit: StatsPeriodParts.Unit) -> String {
        let noun = switch kind {
        case .artist: "Artist"
        case .song: "Song"
        case .album: "Album"
        }
        return "Top \(noun) Each \(unitTitle(unit))"
    }
}

/// One page: a single accessibility element that reads as a sentence. Its parts come in when the page appears:
/// numbers count up in place, lines slide in one after another, artwork scales in. Nothing moves while VoiceOver is
/// on; with Reduce Motion the parts only fade and numbers do not count. A page is rebuilt each time it becomes
/// current, so its entrance runs again when the user taps back to it. As a still it is drawn at rest.
struct HighlightsPageView: View {
    let page: HighlightReel.Page
    let reel: HighlightReel
    /// The summary's card, once drawn for this reel.
    let card: HighlightsRenderedCard?
    /// At accessibility text sizes: one scrolling column of words, without artwork or runners-up.
    let scrolls: Bool
    let covers: ReelCovers
    /// Drawn once for a shared still: every piece in, numbers at their value, nothing moving.
    var still = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverOn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    @State private var counter = 0

    private var snapshot: StatsSnapshot { reel.snapshot }
    private var periodTitle: String { StatsFormat.periodTitle(for: snapshot, period: snapshot.period) }
    private var minutesCount: Int { StatsFormat.minuteCount(snapshot.totalSeconds) }
    private var minutesText: String { minutesCount.formatted() }
    private var minutesNoun: String { minutesCount == 1 ? "minute" : "minutes" }
    private var isRevealed: Bool { still || revealed }

    /// The whole number the page counts up to, when it has one.
    private var countTarget: Int? {
        switch page {
        case .total: return minutesCount
        case .insight(let card): return Int(card.number.replacingOccurrences(of: ",", with: ""))
        default: return nil
        }
    }
    private var counts: Bool { !still && !voiceOverOn && !reduceMotion }
    private var shownCount: Int { counts ? counter : (countTarget ?? 0) }

    var body: some View {
        Group {
            if page == .summary {
                summaryCard
            } else {
                // One centred column, inside the room the reel's bars leave, sized from the width it is given so no
                // piece can be wider than the screen. It tries the full page first, then fewer runners-up, then
                // smaller artwork, then the words alone, at the user's own text size. At accessibility sizes the
                // words scroll.
                GeometryReader { proxy in
                    if scrolls {
                        ScrollView {
                            column(width: proxy.size.width, artwork: 0, runners: 0)
                                .frame(minHeight: proxy.size.height)
                        }
                    } else {
                        ViewThatFits(in: .vertical) {
                            column(width: proxy.size.width, artwork: 220, runners: 4)
                            column(width: proxy.size.width, artwork: 180, runners: 3)
                            column(width: proxy.size.width, artwork: 150, runners: 2)
                            column(width: proxy.size.width, artwork: 150, runners: 0)
                            column(width: proxy.size.width, artwork: 96, runners: 0)
                            column(width: proxy.size.width, artwork: 0, runners: 0)
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                }
                .padding(.horizontal, EnsembleDesign.Spacing.xl)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, EnsembleDesign.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundColor(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenText)
        .accessibilityIdentifier(StatsIdentifiers.highlightsPage(page.name))
        .onAppear(perform: reveal)
    }

    private func reveal() {
        guard !still else { return }
        guard !voiceOverOn else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { revealed = true }
            return
        }
        revealed = true
        if counts, let target = countTarget {
            withAnimation(.easeOut(duration: 1.1).delay(0.25)) { counter = target }
        }
    }

    private func piece(_ order: Int, scales: Bool = false, delay: Double? = nil) -> Reveal {
        Reveal(on: isRevealed, order: order, slides: !reduceMotion, scales: scales, delay: delay)
    }

    /// A number that counts in place: it only fades in, so it does not slide while it counts.
    private var numberPiece: Reveal { Reveal(on: isRevealed, order: 1, slides: false, quick: true) }

    // MARK: Content

    private func column(width: CGFloat, artwork artworkSize: CGFloat, runners: Int) -> some View {
        VStack(alignment: .center, spacing: EnsembleDesign.Spacing.lg) {
            content(width: width, artwork: artworkSize, runners: runners)
        }
        .frame(width: width)
    }

    @ViewBuilder
    private func content(width: CGFloat, artwork artworkSize: CGFloat, runners: Int) -> some View {
        let size = min(artworkSize, width)
        switch page {
        case .total:
            eyebrow(periodTitle).modifier(piece(0))
            // Inset from the page's sides, where the first viewing's chevrons appear, so a long total never meets them.
            CountingNumber(value: shownCount, target: minutesCount, width: max(width - 2 * Self.edgeHintInset, 0), base: 104)
                .modifier(numberPiece)
            Text("\(minutesNoun) listened \(StatsFormat.phrase(for: snapshot.period))")
                .font(.title2.weight(.bold))
                .modifier(piece(2))
            // What the number is as long as says most about it, so it comes next; the comparison with the last
            // period, or the breadth, follows as the quieter line.
            if let timeComparison {
                Text(timeComparison)
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(piece(3))
            }
            if let comparison = StatsFormat.comparison(for: snapshot) {
                StatsTrendLabel(comparison, color: .white.opacity(0.75)).font(.body.weight(.semibold)).modifier(piece(4))
            } else if let breadth {
                Text(breadth).font(.body.weight(.semibold)).foregroundColor(.white.opacity(0.75)).modifier(piece(4))
            }
        case .busiestParts:
            if let unit = reel.partUnit, let lead = reel.busiestParts.first {
                pageName(ReelPartName.busiestTitle(unit)).modifier(piece(0))
                title(ReelPartName.long(lead, unit: unit)).modifier(piece(1))
                detail(Self.minutes(lead.seconds)).modifier(piece(2))
                if runners > 0 { partBars(unit: unit, width: width).modifier(piece(3)) }
            }
        case .artist:
            if let lead = reel.topArtist {
                pageName("Top Artist").modifier(piece(0))
                if size > 0 {
                    let side = min(size * 1.3, width)
                    ReelOrbit(artists: reel.orbitArtists, total: snapshot.totalSeconds, covers: covers, still: still)
                        .frame(width: side, height: side)
                        .modifier(piece(1, scales: true))
                }
                title(lead.title).modifier(piece(2))
                detail("\(Self.minutes(lead.seconds)) · \(StatsFormat.songPlays(lead.plays))").modifier(piece(3))
                if runners > 0 { runnersUp(reel.artists.dropFirst().prefix(runners)).modifier(piece(4)) }
            }
        case .song:
            if let lead = reel.topSong {
                pageName("Top Song").modifier(piece(0))
                if size > 0 { artwork(lead, dimension: size).modifier(piece(1, scales: true)) }
                title(lead.title).modifier(piece(2))
                detail("\(lead.subtitle ?? StatsService.unknownArtistName) · \(StatsFormat.plays(lead.plays)) · \(Self.minutes(lead.seconds))")
                    .modifier(piece(3))
                if runners > 0 { runnersUp(reel.songs.dropFirst().prefix(runners)).modifier(piece(4)) }
            }
        case .album:
            if let lead = reel.topAlbum {
                pageName("Top Album").modifier(piece(0))
                if size > 0 { artwork(lead, dimension: size).modifier(piece(1, scales: true)) }
                title(lead.title).modifier(piece(2))
                detail("\(lead.subtitle ?? StatsService.unknownArtistName) · \(Self.minutes(lead.seconds))").modifier(piece(3))
                if runners > 0 { runnersUp(reel.albums.dropFirst().prefix(runners)).modifier(piece(4)) }
            }
        case .byPart(let kind):
            if let unit = reel.partUnit, let tiles = reel.partTiles[kind] {
                pageName(ReelPartName.byPartTitle(kind, unit: unit)).modifier(piece(0))
                if artworkSize > 0 {
                    partGrid(tiles, kind: kind, unit: unit, width: width, maxArtwork: artworkSize * 0.55)
                } else {
                    partList(tiles, unit: unit).modifier(piece(1))
                }
            }
        case .insight(let card):
            // The big number has one job; the caption says what it counts unless the line says so, and the line
            // under them is the payoff: who or when.
            let line = Self.payoff(of: card)
            pageName(card.kind.label).modifier(piece(0))
            if runners > 0, size > 0, let entry = card.featuredEntry, hasCover(entry) {
                artwork(entry, dimension: min(size * 0.6, width)).modifier(piece(1, scales: true))
            }
            if let target = countTarget {
                CountingNumber(value: shownCount, target: target, width: width, base: 96).modifier(numberPiece)
            } else {
                Text(card.number)
                    .font(.system(size: 96, weight: .heavy, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .modifier(piece(2))
            }
            if line.map({ !Self.repeats(card.numberCaption, in: $0) }) ?? true {
                Text(card.numberCaption).font(.title3.weight(.semibold)).foregroundColor(.white.opacity(0.9)).modifier(piece(3))
            }
            if let line {
                Text(line).font(.title2.weight(.bold)).fixedSize(horizontal: false, vertical: true).modifier(piece(4))
            }
        case .summary:
            EmptyView()
        }
    }

    /// The card Share sends, as the very picture it sends, fitted to the room. Until it is drawn, its place holds
    /// a spinner; if it could not be drawn, the words Share sends instead.
    private var summaryCard: some View {
        GeometryReader { proxy in
            let size = HighlightsShareContent.size
            let fit = min(proxy.size.width / size.width, proxy.size.height / size.height)
            let shape = RoundedRectangle(cornerRadius: EnsembleDesign.Spacing.lg, style: .continuous)
            Group {
                if let image = card?.image {
                    Image(platformImage: image).resizable().interpolation(.high)
                } else {
                    shape.fill(.white.opacity(0.1)).overlay {
                        if let card {
                            Text(card.content.text).font(.callout).padding()
                        } else {
                            ProgressView().tint(.white)
                        }
                    }
                }
            }
            .frame(width: size.width * fit, height: size.height * fit)
            .clipShape(shape)
            .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
            .modifier(piece(0, scales: true))
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .padding(.horizontal, EnsembleDesign.Spacing.lg)
    }

    /// Room kept clear on each side of the first page's number, for the chevrons at the screen edges.
    private static let edgeHintInset: CGFloat = 28

    /// "2,145 songs · 252 artists", for the first page when there is no comparison to show.
    private var breadth: String? {
        guard snapshot.songCount > 0 else { return nil }
        return "\(StatsFormat.counted(snapshot.songCount, "song", "songs")) · \(StatsFormat.counted(snapshot.artistCount, "artist", "artists"))"
    }

    /// "That’s about 330 feature films.", chosen once per period.
    private var timeComparison: String? { reel.timeComparison(periodPhrase: StatsFormat.phrase(for: snapshot.period)) }

    /// Minutes spelled out, as a celebratory page says them.
    static func minutes(_ seconds: TimeInterval) -> String {
        StatsFormat.counted(StatsFormat.minuteCount(seconds), "minute", "minutes")
    }

    /// The line under an insight's number: the card's own reel line, else its headline unless that says the number
    /// again ("5 PM", then "Your peak hour is 5 PM on Wednesdays.").
    static func payoff(of card: InsightCard) -> String? {
        if let line = card.reelLine { return line.isEmpty ? nil : line }
        return StatsFormat.mentions(card.number, in: card.headline) ? nil : card.headline
    }

    /// True when the caption's notable words all appear in the line.
    private static func repeats(_ caption: String, in line: String) -> Bool {
        let words = caption.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 }
        let line = line.lowercased()
        return !words.isEmpty && words.allSatisfy { line.contains($0) }
    }

    private func hasCover(_ entry: StatsEntry) -> Bool {
        reelHasCover(StatsRankingKind(entry.kind), entry, in: reel)
    }

    // MARK: Pieces

    /// A page's name. The live reel shows it in the top bar beside the buttons, so only a shared still draws it here.
    @ViewBuilder
    private func pageName(_ text: String) -> some View {
        if still { eyebrow(text) }
    }

    private func eyebrow(_ text: String) -> some View {
        Text(text)
            .font(.headline.weight(.bold))
            .textCase(.uppercase)
            .foregroundColor(.white.opacity(0.9))
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.largeTitle.weight(.heavy))
            .lineLimit(scrolls ? nil : 3)
            .minimumScaleFactor(scrolls ? 1 : 0.6)
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.title3.weight(.semibold)).foregroundColor(.white.opacity(0.85))
    }

    private func artwork(_ entry: StatsEntry, dimension: CGFloat) -> some View {
        ReelCover(entry: entry, image: covers.image(entry, .lead), dimension: dimension)
            .shadow(color: .black.opacity(0.4), radius: dimension > 120 ? 24 : 10, y: dimension > 120 ? 12 : 5)
    }

    /// The next entries as a list: rank, a small cover, the name (two lines before it truncates) and, for a song or
    /// an album, its artist.
    private func runnersUp(_ entries: ArraySlice<StatsEntry>) -> some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { offset, entry in
                HStack(spacing: EnsembleDesign.Spacing.md) {
                    Text("\(offset + 2)")
                        .font(EnsembleDesign.Typography.rowPrimary.weight(.bold).monospacedDigit())
                        .foregroundColor(.white.opacity(0.85))
                        .frame(width: 22)
                    ReelCover(entry: entry, image: covers.image(entry, .small), dimension: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(EnsembleDesign.Typography.rowPrimary)
                            .foregroundColor(.white)
                            .lineLimit(2)
                        if entry.kind != .artist, let artist = entry.subtitle {
                            Text(artist)
                                .font(EnsembleDesign.Typography.rowSecondary)
                                .foregroundColor(.white.opacity(0.8))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The busiest parts as bars against the first: name and minutes over a bar, the first in full white.
    private func partBars(unit: StatsPeriodParts.Unit, width: CGFloat) -> some View {
        let most = max(reel.busiestParts.first?.seconds ?? 1, 1)
        return VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.md) {
            ForEach(Array(reel.busiestParts.enumerated()), id: \.element.id) { offset, part in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(ReelPartName.long(part, unit: unit))
                            .font(EnsembleDesign.Typography.rowPrimary.weight(offset == 0 ? .bold : .regular))
                            .lineLimit(1)
                        Spacer(minLength: EnsembleDesign.Spacing.sm)
                        Text(StatsFormat.minutes(part.seconds))
                            .font(EnsembleDesign.Typography.rowSecondary.monospacedDigit())
                            .foregroundColor(.white.opacity(0.85))
                    }
                    Capsule()
                        .fill(.white.opacity(offset == 0 ? 1 : 0.5))
                        .frame(width: max(width * part.seconds / most, 6), height: 6)
                }
            }
        }
        .frame(width: width, alignment: .leading)
        .multilineTextAlignment(.leading)
    }

    /// Every part's leader as a tile, in order: label, cover, name. A part with no one to name is a quiet empty tile.
    private func partGrid(
        _ tiles: [HighlightReel.PartTile], kind: StatsEntry.Kind, unit: StatsPeriodParts.Unit, width: CGFloat, maxArtwork: CGFloat
    ) -> some View {
        let columnCount = tiles.count <= 4 ? 2 : tiles.count <= 6 ? 3 : 4
        let spacing = EnsembleDesign.Spacing.md
        let tileWidth = (width - spacing * CGFloat(columnCount - 1)) / CGFloat(columnCount)
        let cover = min(tileWidth, maxArtwork)
        let columns = Array(repeating: GridItem(.fixed(tileWidth), spacing: spacing, alignment: .top), count: columnCount)
        return LazyVGrid(columns: columns, spacing: EnsembleDesign.Spacing.lg) {
            ForEach(Array(tiles.enumerated()), id: \.element.id) { offset, tile in
                VStack(spacing: EnsembleDesign.Spacing.xs) {
                    Text(ReelPartName.short(tile.part, unit: unit))
                        .font(.caption.weight(.bold))
                        .textCase(.uppercase)
                        .foregroundColor(.white.opacity(0.8))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let entry = tile.entry {
                        ReelCover(entry: entry, image: covers.image(entry, .small), dimension: cover)
                            .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                    } else {
                        // Quiet: an outline in the leaders' own shape.
                        RoundedRectangle(cornerRadius: kind == .artist ? cover / 2 : ArtworkCornerRadius.square(for: cover), style: .continuous)
                            .strokeBorder(.white.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .frame(width: cover, height: cover)
                    }
                    Text(tile.entry?.title ?? " ")
                        .font(.caption.weight(.semibold))
                        .lineLimit(2, reservesSpace: true)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: tileWidth)
                .modifier(piece(1, scales: true, delay: 0.12 + Double(offset) * 0.04))
            }
        }
        .frame(width: width)
    }

    /// The tiles as words, at accessibility text sizes.
    private func partList(_ tiles: [HighlightReel.PartTile], unit: StatsPeriodParts.Unit) -> some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
            ForEach(tiles) { tile in
                Text("\(ReelPartName.long(tile.part, unit: unit)): \(tile.entry?.title ?? Self.emptyReason(tile))")
                    .font(EnsembleDesign.Typography.rowPrimary)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Why a tile is empty, in words.
    private static func emptyReason(_ tile: HighlightReel.PartTile) -> String {
        tile.part.seconds < 60 ? "no listening" : "too little listening to name one"
    }

    // MARK: Accessibility

    /// The page as a sentence: what VoiceOver reads, and what a page's Share sends when its still cannot be drawn.
    var spokenText: String {
        func names(_ entries: ArraySlice<StatsEntry>) -> String {
            entries.isEmpty ? "" : " Next: \(entries.map(\.title).joined(separator: ", "))."
        }
        switch page {
        case .total:
            let more = [timeComparison, StatsFormat.comparison(for: snapshot)?.text ?? breadth].compactMap { $0 }.joined(separator: " ")
            return "\(periodTitle). \(minutesText) \(minutesNoun) listened \(StatsFormat.phrase(for: snapshot.period)). \(more)"
        case .busiestParts:
            guard let unit = reel.partUnit else { return "" }
            let rows = reel.busiestParts.map { "\(ReelPartName.spoken($0, unit: unit)), \(Self.minutes($0.seconds))" }
            return "\(ReelPartName.busiestTitle(unit)): \(rows.joined(separator: "; "))."
        case .artist:
            guard let lead = reel.topArtist else { return "" }
            return "Top artist: \(lead.title), \(Self.minutes(lead.seconds)), \(StatsFormat.songPlays(lead.plays)).\(names(reel.artists.dropFirst()))"
        case .song:
            guard let lead = reel.topSong else { return "" }
            return "Top song: \(lead.title) by \(lead.subtitle ?? StatsService.unknownArtistName), \(StatsFormat.plays(lead.plays)), \(Self.minutes(lead.seconds)).\(names(reel.songs.dropFirst()))"
        case .album:
            guard let lead = reel.topAlbum else { return "" }
            return "Top album: \(lead.title) by \(lead.subtitle ?? StatsService.unknownArtistName), \(Self.minutes(lead.seconds)).\(names(reel.albums.dropFirst()))"
        case .byPart(let kind):
            guard let unit = reel.partUnit, let tiles = reel.partTiles[kind] else { return "" }
            let rows = tiles.map { "\(ReelPartName.spoken($0.part, unit: unit)): \($0.entry?.title ?? Self.emptyReason($0))" }
            return "\(ReelPartName.byPartTitle(kind, unit: unit)). \(rows.joined(separator: ". "))."
        case .insight(let card):
            return "\(card.kind.label): \(card.number) \(card.numberCaption). \(Self.payoff(of: card) ?? "")"
        case .summary:
            let parts = [
                reel.topArtist.map { "top artist \($0.title)" },
                reel.topSong.map { "top song \($0.title)" },
                reel.topAlbum.map { "top album \($0.title)" },
            ].compactMap { $0 }
            return "Your highlights, \(periodTitle): \(minutesText) \(minutesNoun); \(parts.joined(separator: ", ")). This card is the picture Share sends."
        }
    }
}

/// One reel page as a story-sized still for its toolbar Share: the page at rest, every piece in and its covers drawn,
/// over the page's own backdrop (its hero's artwork or the accent colour, never the profile photo), with the app's
/// name and the period at the top. No toolbar, progress bars, chevrons or hints.
struct HighlightsPageStill: View {
    /// 1080 × 1920 pixels at `scale`.
    static let size = CGSize(width: 360, height: 640)
    static let scale: CGFloat = 3

    let page: HighlightReel.Page
    let index: Int
    let reel: HighlightReel
    let covers: ReelCovers
    let heroImage: PlatformImage?

    var body: some View {
        ZStack {
            HighlightsBackdrop(photo: heroImage, variant: index, timeOfDay: HighlightsBackdropPlanner.timeOfDay(for: page))
            if page == .total { HighlightsMosaic(reel: reel, covers: covers, still: true) }
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ensemble").font(.system(size: 15, weight: .heavy, design: .rounded)).opacity(0.9)
                    // The first page names its period already.
                    if page != .total {
                        Text(StatsFormat.periodTitle(for: reel.snapshot, period: reel.snapshot.period))
                            .font(.system(size: 12, weight: .bold))
                            .textCase(.uppercase)
                            .opacity(0.75)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, EnsembleDesign.Spacing.lg)
                .padding(.top, EnsembleDesign.Spacing.xl)
                HighlightsPageView(page: page, reel: reel, card: nil, scrolls: false, covers: covers, still: true)
                    .padding(.bottom, EnsembleDesign.Spacing.lg)
            }
        }
        .foregroundColor(.white)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, .large)
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
    }

    @MainActor
    static func render(_ still: HighlightsPageStill) -> PlatformImage? {
        let renderer = ImageRenderer(content: still)
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = scale
        #if canImport(UIKit)
        let image = renderer.uiImage
        #elseif canImport(AppKit)
        let image = renderer.nsImage
        #endif
        if image == nil { EnsembleLogger.info("Highlights: a page's still could not be drawn; sharing it as text") }
        return image
    }

    /// The page in words, shared when the picture cannot be drawn.
    var text: String {
        "My Ensemble Highlights. " + HighlightsPageView(page: page, reel: reel, card: nil, scrolls: false, covers: covers, still: true).spokenText
    }
}
#endif
