#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

extension StatsIdentifiers {
    static let highlightsOpen = "stats.highlights.open"
    static let highlightsReel = "stats.highlights.reel"
    static let highlightsClose = "stats.highlights.close"
    static let highlightsSound = "stats.highlights.sound"
    static let highlightsShare = "stats.highlights.share"
    static func highlightsPage(_ name: String) -> String { "stats.highlights.page.\(name)" }
}

/// A reel opened from Stats, holding what it needs so a reload behind it cannot change its pages.
struct HighlightsSession: Identifiable {
    let reel: HighlightReel
    /// The profile photo, when one is set.
    let backdrop: PlatformImage?
    var id: UUID { reel.id }
}

/// The profile photo behind the hero, the reel and the share card.
enum StatsProfilePhoto {
    @MainActor
    static func load(in deps: DependencyContainer) -> PlatformImage? {
        guard let url = deps.userProfileStore.profileImageURL else { return nil }
        #if canImport(UIKit)
        return UIImage(contentsOfFile: url.path)
        #elseif canImport(AppKit)
        return NSImage(contentsOf: url)
        #endif
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #elseif canImport(AppKit)
        self.init(nsImage: platformImage)
        #endif
    }
}

/// A heavy blur of a photo, the accent colour or a time-of-day sky, under white text. `variant` gives each
/// reel page a gentle shift: the gradient's angle and hue move a little, or, over a photo, only a tint does.
struct HighlightsBackdrop: View {
    let photo: PlatformImage?
    var variant = 0
    var timeOfDay: StatsTimeOfDay?

    private static let hueShifts: [Double] = [0, -16, 14, -28, 22, -8, 30]
    private static let angles: [(UnitPoint, UnitPoint)] = [
        (.topLeading, .bottomTrailing), (.top, .bottom), (.topTrailing, .bottomLeading), (.leading, .trailing),
    ]
    private var hueShift: Angle { .degrees(Self.hueShifts[variant % Self.hueShifts.count]) }

    var body: some View {
        // The photo is laid out inside a clear view of the proposed size. As a plain ZStack child, a filled,
        // resizable photo reports its own (larger) size, and the whole reel was laid out that wide.
        Color.clear.overlay { layers }.clipped()
    }

    private var layers: some View {
        ZStack {
            if let timeOfDay {
                LinearGradient(colors: timeOfDay.gradientColors, startPoint: .top, endPoint: .bottom)
            } else if let photo {
                Color.black
                Image(platformImage: photo)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 70)
                    .scaleEffect(1.3)
                EnsembleDesign.Color.accent.opacity(0.22).hueRotation(hueShift)
            } else {
                let angle = Self.angles[variant % Self.angles.count]
                LinearGradient(
                    colors: [EnsembleDesign.Color.accent, EnsembleDesign.Color.accent.opacity(0.55)],
                    startPoint: angle.0,
                    endPoint: angle.1
                )
                .hueRotation(hueShift)
            }
            // A scrim under the text, for contrast on any backdrop.
            Color.black.opacity(photo == nil ? 0.32 : 0.45)
        }
    }
}

/// One page's timer, apart from the view so a hold can be tested: it only moves while running.
struct ReelPageTimer: Equatable {
    static let pageDuration = 8.0
    private(set) var progress = 0.0

    /// Adds `elapsed` seconds when `isRunning`; true once the page has used its time.
    mutating func advance(by elapsed: TimeInterval, isRunning: Bool) -> Bool {
        guard isRunning else { return false }
        progress += elapsed / Self.pageDuration
        return progress >= 1
    }

    mutating func reset(full: Bool = false) { progress = full ? 1 : 0 }
}

/// The artwork each page's backdrop is made from: the hero item of the page, if it has one.
enum HighlightsBackdropPlanner {
    static func hero(for page: HighlightReel.Page, in reel: HighlightReel) -> (kind: StatsRankingKind, entry: StatsEntry)? {
        let hero: (StatsRankingKind, StatsEntry)?
        switch page {
        case .artist: hero = reel.topArtist.map { (.artists, $0) }
        case .song: hero = reel.topSong.map { (.songs, $0) }
        case .album: hero = reel.topAlbum.map { (.albums, $0) }
        case .insight(let card):
            hero = card.featuredEntry.map { entry in
                (entry.kind == .artist ? .artists : entry.kind == .album ? .albums : .songs, entry)
            }
        case .summary:
            hero = reel.topAlbum.map { (.albums, $0) } ?? reel.topSong.map { (.songs, $0) } ?? reel.topArtist.map { (.artists, $0) }
        case .total: hero = nil
        }
        return hero.flatMap { reel.items.hidden.contains($0.1.id) ? nil : $0 }
    }

    /// The listening clock's sky follows its peak hour.
    static func timeOfDay(for page: HighlightReel.Page) -> StatsTimeOfDay? {
        guard case .insight(let card) = page, card.kind == .listeningClock, let hour = card.peakHour else { return nil }
        return StatsTimeOfDay.part(forHour: hour)
    }
}

/// Where the reel appears: a full-screen cover on iPhone, a sheet on iPad and Mac.
struct HighlightsPresentation: ViewModifier {
    @Binding var session: HighlightsSession?

    func body(content: Content) -> some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            content.fullScreenCover(item: $session) { HighlightsReelView(session: $0) }
        } else {
            content.sheet(item: $session) { HighlightsReelView(session: $0) }
        }
        #else
        content.sheet(item: $session) {
            HighlightsReelView(session: $0).frame(width: 405, height: 720)
        }
        #endif
    }
}

/// The artwork requests for the reel's backdrops.
enum HighlightsHeroArtwork {
    @MainActor
    static func request(_ kind: StatsRankingKind, _ entry: StatsEntry, items: StatsLibraryItems) -> ArtworkRequest? {
        switch kind {
        case .artists:
            return items.artists[entry.id].map { ArtworkView(artist: $0, size: .detail).request }
        case .albums:
            if let album = items.albums[entry.id] { return ArtworkView(album: album, size: .detail).request }
            return items.tracks[entry.id].map { ArtworkView(track: $0, size: .detail).request }
        case .songs:
            return items.tracks[entry.id].map { ArtworkView(track: $0, size: .detail).request }
        }
    }
}

/// A group of reel buttons that Liquid Glass can blend, where the system has it.
private struct ReelGlassGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 26, macOS 26, *) {
            GlassEffectContainer(spacing: EnsembleDesign.Spacing.sm) { content() }
        } else {
            content()
        }
    }
}

/// Full-screen story pages for one period: auto-advancing, tap to move, hold to pause.
struct HighlightsReelView: View {
    let session: HighlightsSession
    @Environment(DependencyContainer.self) private var deps
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverOn
    @State private var index = 0
    @State private var timer = ReelPageTimer()
    @State private var isHolding = false
    /// True exactly while a finger is down; the system clears it if the touch is cancelled, so a hold cannot stick.
    @GestureState private var isTouching = false
    @State private var touchStart: Date?
    /// Each page's hero artwork, for its backdrop, as it loads.
    @State private var heroImages: [Int: PlatformImage] = [:]
    /// The music; created when the reel opens, ended when it closes or the app leaves the foreground.
    @State private var audio: ReelAudioController?
    @FocusState private var hasFocus: Bool

    private var reel: HighlightReel { session.reel }
    /// The songs for each page, chosen once so none repeats while others remain.
    private var clipPlan: [[Track]] { ReelClipPlanner.plan(for: reel) }
    private var pages: [HighlightReel.Page] { reel.pages }
    private var isLastPage: Bool { index == pages.count - 1 }
    private var progress: Double { timer.progress }

    /// Timers run only while the reel is visible, active and nobody is holding or using VoiceOver.
    private var isPlaying: Bool {
        !isHolding && !voiceOverOn && scenePhase == .active && !isLastPage
    }

    /// The photo behind the current page: its hero's artwork; the profile photo for a page without a hero.
    private var backdropPhoto: PlatformImage? {
        HighlightsBackdropPlanner.hero(for: pages[index], in: reel) == nil ? session.backdrop : heroImages[index] ?? session.backdrop
    }

    var body: some View {
        // Content stays inside the safe area; only the backdrop and the touch layer run to the screen's edges.
        ZStack {
            HighlightsPageView(page: pages[index], reel: reel)
                .id(index)
                .transition(.opacity) // one page at a time, cross-faded by `go`
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: go(1)
                    case .decrement: go(-1)
                    @unknown default: break
                    }
                }
            touchLayer
            chrome
        }
        .background {
            ZStack {
                HighlightsBackdrop(
                    photo: backdropPhoto, variant: index, timeOfDay: HighlightsBackdropPlanner.timeOfDay(for: pages[index])
                )
                .id(index)
                .transition(.opacity)
                if pages[index] == .total {
                    HighlightsMosaic(reel: reel).id(index).transition(.opacity)
                }
            }
            .ignoresSafeArea()
            .clipped()
        }
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(StatsIdentifiers.highlightsReel)
        .focusable()
        .focused($hasFocus)
        #if os(macOS)
        .focusEffectDisabled()
        #endif
        .onKeyPress(.leftArrow) { go(-1); return .handled }
        .onKeyPress(.rightArrow) { go(1); return .handled }
        .onKeyPress(.space) { isHolding.toggle(); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        .onAppear { hasFocus = true }
        .task {
            let controller = ReelAudioController.make(playback: deps.playbackService, syncCoordinator: deps.syncCoordinator)
            audio = controller
            controller.begin()
            controller.show(clipPlan[index])
            // The viewing lasts as long as this task: whatever cancels it (closing, navigating away, the view
            // going), the music ends exactly once, in a task of its own so the fade-out is not cancelled too.
            try? await Task.sleep(nanoseconds: .max)
            await Task { await controller.end() }.value
        }
        .task { await loadHeroImages() }
        .onChange(of: index) { audio?.show(clipPlan[index]) }
        .onChange(of: isTouching) {
            if isTouching { touchStart = Date() }
            isHolding = isTouching
        }
        // A short touch is a tap to move on; only a hold pauses the music, with the page.
        .task(id: isHolding) {
            if isHolding {
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { audio?.setHolding(true) }
            } else {
                audio?.setHolding(false)
            }
        }
        // Inactive (Control Center, a call banner) only pauses the clip; the app leaving the screen ends the reel's
        // audio and lets the queue it paused carry on.
        .onChange(of: scenePhase) {
            switch scenePhase {
            case .background: audio?.backgrounded()
            case .inactive: audio?.setSuspended(true)
            default: audio?.setSuspended(false)
            }
        }
        .task(id: isPlaying) {
            guard isPlaying else { return }
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                let now = clock.now
                let elapsed = last.duration(to: now)
                last = now
                // The timer moves only while nothing holds the page, even for a tick that outlives a cancel.
                if timer.advance(
                    by: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18,
                    isRunning: isPlaying
                ) {
                    go(1)
                    if isLastPage { return }
                }
            }
        }
    }

    private func loadHeroImages() async {
        for index in pages.indices {
            guard let hero = HighlightsBackdropPlanner.hero(for: pages[index], in: reel),
                  let request = HighlightsHeroArtwork.request(hero.kind, hero.entry, items: reel.items),
                  let image = await deps.artworkLoader.resolvedImage(for: request)?.image else { continue }
            withAnimation(.easeOut(duration: 0.4)) { heroImages[index] = image }
        }
    }

    private func go(_ step: Int) {
        let next = index + step
        guard pages.indices.contains(next) else {
            // Backwards from the first page restarts it; forwards from the last stays put.
            if step < 0 { timer.reset() }
            return
        }
        withAnimation(.easeOut(duration: 0.4)) { index = next }
        timer.reset(full: next == pages.count - 1)
    }

    /// Taps move, a hold pauses, a swipe down closes. The finger going down pauses at once.
    private var touchLayer: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isTouching) { _, state, _ in state = true }
                        .onEnded { value in
                            let held = Date().timeIntervalSince(touchStart ?? Date())
                            touchStart = nil
                            if value.translation.height > 100, abs(value.translation.width) < value.translation.height {
                                dismiss()
                            } else if held < 0.25, abs(value.translation.width) < 20, abs(value.translation.height) < 20 {
                                go(value.location.x < proxy.size.width / 2 ? -1 : 1)
                            }
                        }
                )
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private var chrome: some View {
        VStack(spacing: EnsembleDesign.Spacing.md) {
            HStack(spacing: 4) {
                ForEach(pages.indices, id: \.self) { page in
                    Capsule()
                        .fill(.white.opacity(0.3))
                        .overlay(alignment: .leading) {
                            GeometryReader { proxy in
                                Capsule()
                                    .fill(.white)
                                    .frame(width: proxy.size.width * fill(of: page))
                            }
                        }
                        .frame(height: 3)
                }
            }
            .accessibilityHidden(true)
            ReelGlassGroup {
                HStack(spacing: EnsembleDesign.Spacing.sm) {
                    Spacer()
                    if let audio {
                        Button { audio.toggleMute() } label: {
                            Image(systemName: audio.canPlaySound && !audio.isMuted && !audio.isSilencedBySwitch ? "speaker.wave.2.fill" : "speaker.slash.fill")
                                .font(.body.weight(.semibold))
                                .foregroundColor(.white.opacity(audio.canPlaySound ? 1 : 0.5))
                        }
                        .reelToolbarButtonStyle()
                        .disabled(!audio.canPlaySound)
                        .accessibilityLabel(!audio.canPlaySound ? "Sound off" : (audio.isMuted || audio.isSilencedBySwitch) ? "Unmute" : "Mute")
                        .accessibilityIdentifier(StatsIdentifiers.highlightsSound)
                    }
                    Button { dismiss() } label: {
                        Image(systemName: EnsembleDesign.Icon.close)
                            .font(.body.weight(.semibold))
                            .foregroundColor(.white)
                    }
                    .reelToolbarButtonStyle()
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier(StatsIdentifiers.highlightsClose)
                }
            }
            Spacer()
            if pages[index] == .summary {
                // White, as the Close button's icon is: under the tinted glass the label took the tint and vanished.
                let label = Label("Share", systemImage: "square.and.arrow.up")
                    .labelStyle(.titleAndIcon)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 44)
                HighlightsShareLink(reel: reel) { label }
                .statsActionButtonStyle(prominent: true)
                .accessibilityIdentifier(StatsIdentifiers.highlightsShare)
            }
        }
        .padding(.horizontal, EnsembleDesign.Spacing.lg)
        .padding(.top, EnsembleDesign.Spacing.sm)
        .padding(.bottom, EnsembleDesign.Spacing.lg)
    }

    private func fill(of page: Int) -> Double {
        page < index ? 1 : page == index ? min(progress, 1) : 0
    }
}

// MARK: - Pages

/// Brings a piece of a page in when `on` turns true: a fade with, unless Reduce Motion is on, a slide up or a scale,
/// each piece a little after the one before it. `quick` is a fade of 0.15 s with no movement, for a number that is
/// about to count and so must not also slide.
private struct Reveal: ViewModifier {
    let on: Bool
    let order: Int
    let slides: Bool
    var scales = false
    var quick = false

    func body(content: Content) -> some View {
        content
            .opacity(on ? 1 : 0)
            .offset(y: on || !slides || scales || quick ? 0 : 18)
            .scaleEffect(on || !slides || !scales || quick ? 1 : 0.85)
            .animation(quick ? .easeOut(duration: 0.15) : .easeOut(duration: 0.55).delay(Double(order) * 0.12), value: on)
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

/// One page: a single accessibility element that reads as a sentence. Its parts come in when the page appears:
/// numbers count up in place, lines slide in one after another, artwork scales in. Nothing moves while VoiceOver is
/// on; with Reduce Motion the parts only fade and numbers do not count. A page is rebuilt each time it becomes
/// current, so its entrance runs again when the user taps back to it.
private func reelHasCover(_ kind: StatsRankingKind, _ entry: StatsEntry, in reel: HighlightReel) -> Bool {
    let items = reel.items
    guard !items.hidden.contains(entry.id) else { return false }
    switch kind {
    case .songs: return items.tracks[entry.id] != nil
    case .artists: return items.artists[entry.id] != nil
    case .albums: return items.albums[entry.id] != nil || items.tracks[entry.id] != nil
    }
}

/// A faint mosaic of the period's covers behind the total page, under the same scrim as the text. It is a layer of
/// the reel itself, not part of the page view: its rotated, scaled grid is wider than the screen by design, and
/// anything inside the page's view hierarchy (even hidden from accessibility, even as a background) was reported
/// as part of the page element's frame, 594 pt wide on a 402 pt screen. The reel's background is clipped.
private struct HighlightsMosaic: View {
    let reel: HighlightReel
    @State private var revealed = false

    var body: some View {
        let covers = (reel.albums.map { (StatsRankingKind.albums, $0) } + reel.artists.map { (StatsRankingKind.artists, $0) })
            .filter { reelHasCover($0.0, $0.1, in: reel) }
            .prefix(6)
        if covers.count >= 3 {
            GeometryReader { proxy in
                let tile = proxy.size.width / 2.6
                VStack(spacing: 12) {
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: 12) {
                            ForEach(Array(covers.dropFirst(row * 3).prefix(3)), id: \.1.id) { cover in
                                StatsEntryArtwork(kind: cover.0, entry: cover.1, items: reel.items, size: .card, dimension: tile)
                            }
                        }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .rotationEffect(.degrees(-8))
                .scaleEffect(1.15)
                .opacity(revealed ? 0.14 : 0)
                .blur(radius: 2)
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { withAnimation(.easeOut(duration: 0.8)) { revealed = true } }
        }
    }
}

private struct HighlightsPageView: View {
    let page: HighlightReel.Page
    let reel: HighlightReel
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverOn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    @State private var counter = 0

    private var snapshot: StatsSnapshot { reel.snapshot }
    private var periodTitle: String { StatsFormat.periodTitle(for: snapshot, period: snapshot.period) }
    private var minutesCount: Int { StatsFormat.minuteCount(snapshot.totalSeconds) }
    private var minutesText: String { minutesCount.formatted() }
    private var minutesNoun: String { minutesCount == 1 ? "minute" : "minutes" }

    /// The whole number the page counts up to, when it has one.
    private var countTarget: Int? {
        switch page {
        case .total: return minutesCount
        case .insight(let card): return Int(card.number.replacingOccurrences(of: ",", with: ""))
        default: return nil
        }
    }
    private var counts: Bool { !voiceOverOn && !reduceMotion }
    private var shownCount: Int { counts ? counter : (countTarget ?? 0) }

    var body: some View {
        // Every page is one centred column, centred in the room between the progress bar and the bottom (the
        // summary keeps room for Share), inside the safe area with a margin on every side. It tries the full page
        // first, then fewer runners-up, then smaller artwork and text, taking the first that fits. Everything is
        // sized from the width the page is given, so no piece can be wider than the screen.
        GeometryReader { proxy in
            ViewThatFits(in: .vertical) {
                column(width: proxy.size.width, artwork: 220, runners: 4)
                column(width: proxy.size.width, artwork: 180, runners: 3)
                column(width: proxy.size.width, artwork: 150, runners: 2)
                column(width: proxy.size.width, artwork: 150, runners: 0)
                column(width: proxy.size.width, artwork: 96, runners: 0).dynamicTypeSize(...DynamicTypeSize.small)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, EnsembleDesign.Spacing.xl)
        // The same region on every page: below the progress bars and buttons, above the bottom controls.
        .padding(.top, 76)
        .padding(.bottom, 84)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundColor(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier(StatsIdentifiers.highlightsPage(page.name))
        .onAppear(perform: reveal)
    }

    private func reveal() {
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

    private func piece(_ order: Int, scales: Bool = false) -> Reveal {
        Reveal(on: revealed, order: order, slides: !reduceMotion, scales: scales)
    }

    /// A number that counts in place: it only fades in, so it does not slide while it counts.
    private var numberPiece: Reveal { Reveal(on: revealed, order: 1, slides: false, quick: true) }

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
            CountingNumber(value: shownCount, target: minutesCount, width: width, base: 104).modifier(numberPiece)
            Text("\(minutesNoun) listened \(StatsFormat.phrase(for: snapshot.period))")
                .font(.title2.weight(.bold))
                .modifier(piece(2))
            if let comparison = StatsFormat.comparison(for: snapshot) {
                StatsTrendLabel(comparison, color: .white.opacity(0.9)).font(.title3).modifier(piece(3))
            }
        case .artist:
            if let lead = reel.topArtist {
                eyebrow("Top Artist").modifier(piece(0))
                artwork(.artists, lead, dimension: size).modifier(piece(1, scales: true))
                title(lead.title).modifier(piece(2))
                detail(StatsFormat.minutes(lead.seconds)).modifier(piece(3))
                if runners > 0 { runnersUp(.artists, reel.artists.dropFirst().prefix(runners)).modifier(piece(4)) }
            }
        case .song:
            if let lead = reel.topSong {
                eyebrow("Top Song").modifier(piece(0))
                artwork(.songs, lead, dimension: size).modifier(piece(1, scales: true))
                title(lead.title).modifier(piece(2))
                detail("\(lead.subtitle ?? StatsService.unknownArtistName) · \(StatsFormat.plays(lead.plays)) · \(StatsFormat.minutes(lead.seconds))")
                    .modifier(piece(3))
                if runners > 0 { runnersUp(.songs, reel.songs.dropFirst().prefix(runners)).modifier(piece(4)) }
            }
        case .album:
            if let lead = reel.topAlbum {
                eyebrow("Top Album").modifier(piece(0))
                artwork(.albums, lead, dimension: size).modifier(piece(1, scales: true))
                title(lead.title).modifier(piece(2))
                detail("\(lead.subtitle ?? StatsService.unknownArtistName) · \(StatsFormat.minutes(lead.seconds))").modifier(piece(3))
                if runners > 0 { runnersUp(.albums, reel.albums.dropFirst().prefix(runners)).modifier(piece(4)) }
            }
        case .insight(let card):
            eyebrow(card.kind.label).modifier(piece(0))
            if runners > 0, let entry = card.featuredEntry, let kind = featuredCoverKind(entry) {
                artwork(kind, entry, dimension: min(size * 0.6, width)).modifier(piece(1, scales: true))
            }
            if let target = countTarget {
                CountingNumber(value: shownCount, target: target, width: width, base: 96).modifier(numberPiece)
                    .accessibilityLabel(target.formatted())
            } else {
                Text(card.number)
                    .font(.system(size: 96, weight: .heavy, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .modifier(piece(2))
            }
            // The caption would only repeat a headline that already names what the number counts.
            if !Self.repeats(card.numberCaption, in: card.headline) {
                Text(card.numberCaption).font(.title3.weight(.semibold)).foregroundColor(.white.opacity(0.9)).modifier(piece(3))
            }
            Text(card.headline).font(.title2.weight(.bold)).fixedSize(horizontal: false, vertical: true).modifier(piece(4))
        case .summary:
            summary(width: width, artwork: size, extras: runners > 0)
        }
    }

    private func summary(width: CGFloat, artwork artworkSize: CGFloat, extras: Bool) -> some View {
        VStack(spacing: EnsembleDesign.Spacing.lg) {
            eyebrow("Your Highlights · \(periodTitle)").modifier(piece(0))
            // The three top picks side by side, each sized from the room there is for all of them.
            let picks = summaryPicks
            if !picks.isEmpty {
                let gap = EnsembleDesign.Spacing.md
                let cover = max(40, min(artworkSize * 0.62, 132, (width - gap * CGFloat(picks.count - 1)) / CGFloat(picks.count)))
                HStack(spacing: gap) {
                    ForEach(picks, id: \.entry.id) { pick in
                        artwork(pick.kind, pick.entry, dimension: cover)
                    }
                }
                .frame(maxWidth: .infinity)
                .modifier(piece(1, scales: true))
            }
            Text("\(minutesText) \(minutesNoun)")
                .font(.system(size: 52, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .modifier(piece(2))
            VStack(spacing: EnsembleDesign.Spacing.md) {
                summaryLine("Top Artist", reel.topArtist?.title)
                summaryLine("Top Song", reel.topSong?.title)
                summaryLine("Top Album", reel.topAlbum?.title)
            }
            .modifier(piece(3))
        }
    }

    private var summaryPicks: [(kind: StatsRankingKind, entry: StatsEntry)] {
        [reel.topArtist.map { (StatsRankingKind.artists, $0) },
         reel.topSong.map { (StatsRankingKind.songs, $0) },
         reel.topAlbum.map { (StatsRankingKind.albums, $0) }]
            .compactMap { $0 }
            .filter { hasCover($0.kind, $0.entry) }
    }

    /// True when the caption's notable words all appear in the headline.
    private static func repeats(_ caption: String, in headline: String) -> Bool {
        let words = caption.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 }
        let headline = headline.lowercased()
        return !words.isEmpty && words.allSatisfy { headline.contains($0) }
    }

    // MARK: Covers

    private func hasCover(_ kind: StatsRankingKind, _ entry: StatsEntry) -> Bool {
        reelHasCover(kind, entry, in: reel)
    }

    private func featuredCoverKind(_ entry: StatsEntry) -> StatsRankingKind? {
        let kind: StatsRankingKind = switch entry.kind {
        case .song: .songs
        case .artist: .artists
        case .album: .albums
        }
        return hasCover(kind, entry) ? kind : nil
    }

    // MARK: Pieces

    private func eyebrow(_ text: String) -> some View {
        Text(text)
            .font(.headline.weight(.bold))
            .textCase(.uppercase)
            .foregroundColor(.white.opacity(0.9))
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.largeTitle.weight(.heavy))
            .lineLimit(3)
            .minimumScaleFactor(0.6)
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.title3.weight(.semibold)).foregroundColor(.white.opacity(0.85))
    }

    private func summaryLine(_ label: String, _ value: String?) -> some View {
        value.map { value in
            VStack(spacing: 2) {
                Text(label).font(.subheadline.weight(.semibold)).foregroundColor(.white.opacity(0.85))
                Text(value).font(.title2.weight(.bold)).lineLimit(1)
            }
        }
    }

    private func artwork(_ kind: StatsRankingKind, _ entry: StatsEntry, dimension: CGFloat) -> some View {
        StatsEntryArtwork(kind: kind, entry: entry, items: reel.items, size: dimension > 120 ? .large : .card, dimension: dimension)
            .shadow(color: .black.opacity(0.4), radius: dimension > 120 ? 24 : 10, y: dimension > 120 ? 12 : 5)
    }

    /// The next entries as a list: rank, a small cover, the name (two lines before it truncates) and, for a song or
    /// an album, its artist.
    private func runnersUp(_ kind: StatsRankingKind, _ entries: ArraySlice<StatsEntry>) -> some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.sm) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { offset, entry in
                HStack(spacing: EnsembleDesign.Spacing.md) {
                    Text("\(offset + 2)")
                        .font(EnsembleDesign.Typography.rowPrimary.weight(.bold).monospacedDigit())
                        .foregroundColor(.white.opacity(0.85))
                        .frame(width: 22)
                    StatsEntryArtwork(kind: kind, entry: entry, items: reel.items, size: .tiny, dimension: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(EnsembleDesign.Typography.rowPrimary)
                            .foregroundColor(.white)
                            .lineLimit(2)
                        if kind != .artists, let artist = entry.subtitle {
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

    // MARK: Accessibility

    private var label: String {
        func names(_ entries: ArraySlice<StatsEntry>) -> String {
            entries.isEmpty ? "" : " Next: \(entries.map(\.title).joined(separator: ", "))."
        }
        switch page {
        case .total:
            return "\(periodTitle). \(minutesText) \(minutesNoun) listened \(StatsFormat.phrase(for: snapshot.period)). \(StatsFormat.comparison(for: snapshot)?.text ?? "")"
        case .artist:
            guard let lead = reel.topArtist else { return "" }
            return "Top artist: \(lead.title), \(StatsFormat.minutes(lead.seconds)).\(names(reel.artists.dropFirst()))"
        case .song:
            guard let lead = reel.topSong else { return "" }
            return "Top song: \(lead.title) by \(lead.subtitle ?? StatsService.unknownArtistName), \(StatsFormat.plays(lead.plays)), \(StatsFormat.minutes(lead.seconds)).\(names(reel.songs.dropFirst()))"
        case .album:
            guard let lead = reel.topAlbum else { return "" }
            return "Top album: \(lead.title) by \(lead.subtitle ?? StatsService.unknownArtistName), \(StatsFormat.minutes(lead.seconds)).\(names(reel.albums.dropFirst()))"
        case .insight(let card):
            return "\(card.kind.label). \(card.headline) \(card.number) \(card.numberCaption)."
        case .summary:
            let parts = [
                reel.topArtist.map { "top artist \($0.title)" },
                reel.topSong.map { "top song \($0.title)" },
                reel.topAlbum.map { "top album \($0.title)" },
            ].compactMap { $0 }
            return "Your highlights, \(periodTitle): \(minutesText) \(minutesNoun); \(parts.joined(separator: ", "))."
        }
    }
}
private extension View {
    /// The reel's round icon buttons at the system's own toolbar-button size: Liquid Glass where there is any, a
    /// bordered circle before it. No fixed frame, so the control size sets the size.
    @ViewBuilder
    func reelToolbarButtonStyle() -> some View {
        if #available(iOS 26, macOS 26, *) {
            buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.circle).tint(.white)
        }
    }
}

#endif
