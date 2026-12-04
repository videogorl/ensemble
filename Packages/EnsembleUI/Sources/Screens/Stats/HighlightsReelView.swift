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
    static let highlightsSharePage = "stats.highlights.sharePage"
    static let highlightsPageTitle = "stats.highlights.pageTitle"
    static let highlightsPause = "stats.highlights.pause"
    static let highlightsPlayTopSongs = "stats.highlights.playTopSongs"
    static func highlightsPage(_ name: String) -> String { "stats.highlights.page.\(name)" }
}

/// A reel opened from Stats, holding what it needs so a reload behind it cannot change its pages.
struct HighlightsSession: Identifiable {
    let reel: HighlightReel
    /// The profile photo, when one is set.
    let backdrop: PlatformImage?
    /// For Play Top Songs, which plays the way the Top Songs page's Play does.
    let nowPlayingVM: NowPlayingViewModel
    var id: UUID { reel.id }
}

/// The profile photo behind the Stats hero and the reel's pages; never on the shared card.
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
        case .byPart(let kind):
            // The leader of the part with the most listening.
            hero = (reel.partTiles[kind] ?? []).filter { $0.entry != nil }.max { $0.part.seconds < $1.part.seconds }?.entry
                .map { (StatsRankingKind(kind), $0) }
        case .summary:
            hero = reel.topAlbum.map { (.albums, $0) } ?? reel.topSong.map { (.songs, $0) } ?? reel.topArtist.map { (.artists, $0) }
        case .total, .busiestParts: hero = nil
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
    static func request(
        _ kind: StatsRankingKind, _ entry: StatsEntry, items: StatsLibraryItems, size: ArtworkSize = .detail
    ) -> ArtworkRequest? {
        switch kind {
        case .artists:
            return items.artists[entry.id].map { ArtworkView(artist: $0, size: size).request }
        case .albums:
            if let album = items.albums[entry.id] { return ArtworkView(album: album, size: size).request }
            return items.tracks[entry.id].map { ArtworkView(track: $0, size: size).request }
        case .songs:
            return items.tracks[entry.id].map { ArtworkView(track: $0, size: size).request }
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

/// A round icon button: a small glass circle (a material circle before Liquid Glass) inside a target of at least
/// 44 pt, so a tap just beside the circle still lands on the button rather than on the page beneath it.
private struct ReelIconButton: View {
    let systemImage: String
    let label: String
    var isDimmed = false
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var circle: CGFloat = 36

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white.opacity(isDimmed ? 0.5 : 1))
                .frame(width: circle, height: circle)
                .reelGlassCircle()
                .frame(width: max(44, circle + 8), height: max(44, circle + 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// The page bars along the top. Only this view reads the page's progress, so the 20-a-second timer redraws the bars
/// and not the buttons beside them.
private struct ReelProgressBars: View {
    let count: Int
    let index: Int
    @Binding var timer: ReelPageTimer

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { page in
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
                    // The spacing above and below is part of the row, which the touch layer reads as the bars' band.
                    .padding(.vertical, EnsembleDesign.Spacing.sm)
            }
        }
        .accessibilityHidden(true)
    }

    private func fill(of page: Int) -> Double {
        page < index ? 1 : page == index ? min(timer.progress, 1) : 0
    }
}

/// Full-screen story pages for one period: auto-advancing, tap to move, hold or Pause to pause.
struct HighlightsReelView: View {
    let session: HighlightsSession
    @Environment(DependencyContainer.self) private var deps
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverOn
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var index = 0
    @State private var timer = ReelPageTimer()
    @State private var isHolding = false
    /// Paused with the Pause button (or the space bar): it stays paused until Play.
    @State private var isPaused = false
    /// A page's share sheet is open (or its still is being drawn): the page and its clip wait until it closes.
    @State private var isSharing = false
    /// True exactly while a finger is down; the system clears it if the touch is cancelled, so a hold cannot stick.
    @GestureState private var isTouching = false
    @State private var touchStart: Date?
    @State private var barsFrame = CGRect.zero
    /// Each page's hero artwork, for its backdrop, as it loads.
    @State private var heroImages: [Int: PlatformImage] = [:]
    /// The pages' covers, loaded ahead of them.
    @State private var covers = ReelCovers()
    /// The music; created when the reel opens, ended when it closes.
    @State private var audio: ReelAudioController?
    /// The top album's artwork for the card, and whether loading it has finished (with or without one).
    @State private var albumArtwork: PlatformImage?
    @State private var artworkSettled = false
    /// The summary's card, drawn once its artwork has settled, a page before the summary.
    @State private var renderedCard: HighlightsRenderedCard?
    /// The drawn card, only if it was drawn for this reel: the page shows it and Share sends it, never one drawn for
    /// another period, source or set of results.
    private var card: HighlightsRenderedCard? { renderedCard?.reelID == reel.id ? renderedCard : nil }
    @AppStorage("stats.highlights.navigationHintShown") private var navigationHintShown = false
    @State private var showsNavigationHint = false
    @FocusState private var hasFocus: Bool

    private var reel: HighlightReel { session.reel }
    /// The songs for each page, chosen once so none repeats while others remain.
    private var clipPlan: [[Track]] { ReelClipPlanner.plan(for: reel) }
    private var pages: [HighlightReel.Page] { reel.pages }
    private var isLastPage: Bool { index == pages.count - 1 }
    /// At accessibility text sizes a page scrolls, is paged by buttons and does not move on by itself.
    private var usesLargeTextLayout: Bool { dynamicTypeSize.isAccessibilitySize }
    /// The songs Play Top Songs queues: the reel's visible top songs by minutes.
    private var topSongTracks: [Track] { reel.songPool.compactMap { reel.items.tracks[$0.id] } }

    /// Timers run only while the reel is visible, active and nobody is holding, pausing, using VoiceOver or reading at
    /// an accessibility text size.
    private var isPlaying: Bool {
        !isHolding && !isPaused && !isSharing && !voiceOverOn && !usesLargeTextLayout && scenePhase == .active && !isLastPage
    }

    /// The photo behind the current page: its hero's artwork; the profile photo for a page without a hero.
    private var backdropPhoto: PlatformImage? {
        HighlightsBackdropPlanner.hero(for: pages[index], in: reel) == nil ? session.backdrop : heroImages[index] ?? session.backdrop
    }

    var body: some View {
        // The touch layer lies under everything: the page lets touches through to it (unless large text makes the
        // page scroll), and the buttons above take their own. The bars take real space, so the page has what is left.
        ZStack {
            touchLayer
            VStack(spacing: 0) {
                topBar
                page
                bottomBar
            }
            if showsNavigationHint && index == 0 { navigationHint }
        }
        .coordinateSpace(.named(Self.touchSpace))
        .background { backdrop }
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
        .onKeyPress(.space) { isPaused.toggle(); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        .alert("Replace Queue?", isPresented: queueReplacementQuestion) {
            Button("Cancel", role: .cancel) { session.nowPlayingVM.cancelQueueReplacement() }
            Button("Clear Queue and Play", role: .destructive) {
                session.nowPlayingVM.confirmQueueReplacement()
                handOver()
            }
        } message: {
            Text("This will replace the songs you added to the current queue.")
        }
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
        .task { for page in pages.indices { await loadCovers(for: page) } }
        // The page just reached comes first, ahead of the loop above.
        .task(id: index) { await loadCovers(for: index) }
        .task {
            albumArtwork = await HighlightsShareImage.albumArtwork(for: reel, deps: deps)
            artworkSettled = true
        }
        .task { await showNavigationHintOnce() }
        .task(id: artworkSettled && index >= pages.count - 2) { await drawCard() }
        .onChange(of: index) {
            audio?.show(clipPlan[index])
            if voiceOverOn {
                AccessibilityNotification.Announcement("Page \(index + 1) of \(pages.count), \(Self.title(of: pages[index], in: reel))").post()
            }
        }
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
                audio?.setHolding(isPaused || isSharing)
            }
        }
        .onChange(of: isPaused || isSharing) { audio?.setHolding(isPaused || isSharing || isHolding) }
        // Inactive (Control Center, a call banner) only pauses the clip; the app leaving the screen ends the reel's
        // audio and lets the queue it paused carry on, until the speaker is tapped again.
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

    /// The backdrop and, on the first page, the cover mosaic, out to the screen's edges. Clipped before it ignores
    /// the safe area: clipped after, the clip was the safe area, which left black bands above and below.
    private var backdrop: some View {
        ZStack {
            HighlightsBackdrop(
                photo: backdropPhoto, variant: index, timeOfDay: HighlightsBackdropPlanner.timeOfDay(for: pages[index])
            )
            .id(index)
            .transition(.opacity)
            if pages[index] == .total {
                HighlightsMosaic(reel: reel, covers: covers).id(index).transition(.opacity)
            }
        }
        .clipped()
        .ignoresSafeArea()
    }

    private var page: some View {
        HighlightsPageView(
            page: pages[index], reel: reel, card: card, scrolls: usesLargeTextLayout, covers: covers
        )
        .id(index)
        .transition(.opacity) // one page at a time, cross-faded by `go`
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A picture to tap through: touches go to the layer beneath, unless large text makes the page scroll.
        .allowsHitTesting(usesLargeTextLayout || voiceOverOn)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: go(1)
            case .decrement: go(-1)
            @unknown default: break
            }
        }
        .accessibilityAction(named: "Next Page") { go(1) }
        .accessibilityAction(named: "Previous Page") { go(-1) }
    }

    /// The page's name as VoiceOver announces it.
    static func title(of page: HighlightReel.Page, in reel: HighlightReel) -> String {
        let unit = reel.partUnit ?? .month
        switch page {
        case .total: return "Listening Time"
        case .busiestParts: return ReelPartName.busiestTitle(unit)
        case .artist: return "Top Artist"
        case .song: return "Top Song"
        case .album: return "Top Album"
        case .byPart(let kind): return ReelPartName.byPartTitle(kind, unit: unit)
        case .insight(let card): return card.kind.label
        case .summary: return "Your Highlights"
        }
    }

    /// Loads a page's covers that are not in yet, at their bounded sizes.
    private func loadCovers(for page: Int) async {
        for (entry, size) in ReelCovers.wanted(for: pages[page], in: reel) where covers.image(entry, size) == nil {
            guard !Task.isCancelled else { return }
            guard let request = HighlightsHeroArtwork.request(StatsRankingKind(entry.kind), entry, items: reel.items, size: size.artworkSize),
                  let image = await deps.artworkLoader.resolvedImage(for: request)?.image else { continue }
            covers.set(image, for: entry, size)
        }
    }

    /// Shares the page on screen as a picture that can be saved to Photos: the summary its card, any other page a still
    /// of itself drawn once its covers are in. The page and its clip wait while the sheet is open.
    private func sharePage() {
        let shown = index
        isSharing = true
        Task {
            let item: Any
            if pages[shown] == .summary {
                guard let card else { isSharing = false; return }
                item = card.image.map { $0 as Any } ?? card.content.text
            } else {
                await loadCovers(for: shown)
                let still = HighlightsPageStill(
                    page: pages[shown], index: shown, reel: reel, covers: covers,
                    heroImage: HighlightsBackdropPlanner.hero(for: pages[shown], in: reel) == nil ? nil : heroImages[shown]
                )
                item = HighlightsPageStill.render(still).map { $0 as Any } ?? still.text
            }
            ShareSheetPresenter.present(items: [item]) { isSharing = false }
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

    /// Draws the summary's card once its artwork has settled and the reel is a page away from it, after that page's
    /// entrance, so drawing does not stall an animation.
    private func drawCard() async {
        guard artworkSettled, index >= pages.count - 2, card == nil else { return }
        if !isLastPage { try? await Task.sleep(for: .seconds(1.5)) }
        guard !Task.isCancelled else { return }
        let card = HighlightsShareImage.render(HighlightsShareContent(reel: reel, albumArtwork: albumArtwork), for: reel)
        withAnimation(.easeOut(duration: 0.3)) { renderedCard = card }
    }

    /// The first reel ever shows, briefly, that its sides go back and forward.
    private func showNavigationHintOnce() async {
        guard !navigationHintShown, !voiceOverOn else { return }
        navigationHintShown = true
        try? await Task.sleep(for: .seconds(0.6))
        withAnimation(.easeOut(duration: 0.3)) { showsNavigationHint = true }
        try? await Task.sleep(for: .seconds(1.6))
        withAnimation(.easeIn(duration: 0.4)) { showsNavigationHint = false }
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

    /// Plays the top songs, the way the Top Songs page does. A queue the user edited asks first, here over the reel,
    /// which carries on if the answer is Cancel.
    private func playTopSongs() {
        session.nowPlayingVM.play(tracks: topSongTracks)
        if !session.nowPlayingVM.isQueueReplacementConfirmationPresented { handOver() }
    }

    /// The play was accepted: the reel stops its clip and gives up its claim before the new queue is heard, so
    /// closing does not resume the old one, then closes.
    private func handOver() {
        audio?.abandon()
        dismiss()
    }

    /// The app's Replace Queue question, asked from the reel: the root's alert cannot show over this cover.
    private var queueReplacementQuestion: Binding<Bool> {
        Binding(
            get: { session.nowPlayingVM.isQueueReplacementConfirmationPresented },
            set: { if !$0 { session.nowPlayingVM.cancelQueueReplacement() } }
        )
    }

    private static let touchSpace = "reel.touch"

    /// The page whose bar a tap landed on. The bars are too thin to take touches themselves, and the touch layer
    /// receives touches on them, so it reads a tap in their band (the row and a little around it) as a jump.
    private func barPage(at point: CGPoint) -> Int? {
        let band = barsFrame.insetBy(dx: 0, dy: -6)
        guard band.width > 0, band.contains(point) else { return nil }
        let page = Int((point.x - band.minX) / band.width * CGFloat(pages.count))
        return min(max(page, 0), pages.count - 1)
    }

    /// Taps move, a hold pauses, a swipe down closes. The finger going down pauses at once.
    private var touchLayer: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.touchSpace))
                        .updating($isTouching) { _, state, _ in state = true }
                        .onEnded { value in
                            let held = Date().timeIntervalSince(touchStart ?? Date())
                            touchStart = nil
                            if value.translation.height > 100, abs(value.translation.width) < value.translation.height {
                                dismiss()
                            } else if held < 0.25, abs(value.translation.width) < 20, abs(value.translation.height) < 20 {
                                if let page = barPage(at: value.startLocation) {
                                    go(page - index)
                                } else {
                                    go(value.location.x < proxy.size.width / 2 ? -1 : 1)
                                }
                            }
                        }
                )
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private var topBar: some View {
        // The bars carry the spacing above and below themselves, as their touch area.
        VStack(spacing: 0) {
            ReelProgressBars(count: pages.count, index: index, timer: $timer)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.touchSpace)) } action: { barsFrame = $0 }
                // Dimmed while the page is held or paused.
                .opacity(isPaused || isHolding ? 0.45 : 1)
                .animation(.easeOut(duration: 0.2), value: isPaused || isHolding)
                .padding(.horizontal, EnsembleDesign.Spacing.lg)
            ReelGlassGroup {
                HStack(spacing: 0) {
                    Text(Self.title(of: pages[index], in: reel))
                        .font(.headline.weight(.bold))
                        .textCase(.uppercase)
                        .foregroundColor(.white.opacity(0.9))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.leading, EnsembleDesign.Spacing.sm)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(StatsIdentifiers.highlightsPageTitle)
                    Spacer(minLength: EnsembleDesign.Spacing.sm)
                    ReelIconButton(systemImage: "square.and.arrow.up", label: "Share This Page", isDimmed: !canSharePage) { sharePage() }
                        .disabled(!canSharePage)
                        .accessibilityIdentifier(StatsIdentifiers.highlightsSharePage)
                    ReelIconButton(
                        systemImage: isPaused ? EnsembleDesign.Icon.play : EnsembleDesign.Icon.pause,
                        label: isPaused ? "Play" : "Pause"
                    ) { isPaused.toggle() }
                    .accessibilityIdentifier(StatsIdentifiers.highlightsPause)
                    if let audio { speakerButton(audio) }
                    ReelIconButton(systemImage: EnsembleDesign.Icon.close, label: "Close") { dismiss() }
                        .accessibilityIdentifier(StatsIdentifiers.highlightsClose)
                }
            }
            .padding(.horizontal, EnsembleDesign.Spacing.sm)
        }
    }

    /// The summary shares its card, so it waits for the card; a share already under way waits for its sheet.
    private var canSharePage: Bool { !isSharing && (pages[index] != .summary || card != nil) }

    private func speakerButton(_ audio: ReelAudioController) -> some View {
        let state = Self.speaker(audio)
        return ReelIconButton(systemImage: state.icon, label: state.label, isDimmed: !audio.canPlaySound) { audio.toggleMute() }
            .disabled(!audio.canPlaySound)
            .accessibilityHint(state.hint)
            .accessibilityIdentifier(StatsIdentifiers.highlightsSound)
    }

    /// What the speaker shows: the sound playing, muted (by the user, or the reel waiting for a tap over other
    /// music), silenced by the ring/silent switch, no song for this page, or no sound at all for the rest of the
    /// viewing, with the reason in the label.
    static func speaker(_ audio: ReelAudioController) -> (icon: String, label: String, hint: String) {
        if !audio.canPlaySound {
            return ("speaker.slash", "Sound off, another app or a call took over", "")
        }
        if audio.awaitsTap {
            return ("speaker.slash.fill", "Unmute", "Plays the highlights' songs. Music that is playing pauses until you close them.")
        }
        if audio.isMuted { return ("speaker.slash.fill", "Unmute", "") }
        if audio.isSilencedBySwitch { return ("bell.slash.fill", "Silent mode is on", "Plays the songs anyway.") }
        if audio.pageIsQuiet { return ("speaker.fill", "No song for this page", "Mutes the highlights.") }
        return ("speaker.wave.2.fill", "Mute", "")
    }

    /// Room kept at the bottom of every page, so pages share one region; it holds the summary's actions and, at
    /// accessibility text sizes, the page buttons.
    private var bottomBar: some View {
        VStack(spacing: EnsembleDesign.Spacing.sm) {
            if usesLargeTextLayout {
                HStack {
                    ReelIconButton(systemImage: EnsembleDesign.Icon.back, label: "Previous Page") { go(-1) }
                    Spacer()
                    ReelIconButton(systemImage: EnsembleDesign.Icon.chevronRight, label: "Next Page") { go(1) }
                        .disabled(isLastPage)
                }
            }
            if pages[index] == .summary {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: EnsembleDesign.Spacing.md) { playTopSongsButton; shareButton }
                    VStack(spacing: EnsembleDesign.Spacing.sm) { shareButton; playTopSongsButton }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .padding(.horizontal, EnsembleDesign.Spacing.lg)
        .padding(.top, EnsembleDesign.Spacing.sm)
        .padding(.bottom, EnsembleDesign.Spacing.lg)
    }

    private var shareButton: some View {
        HighlightsShareButton(card: card)
            .statsActionButtonStyle(prominent: true)
            .accessibilityIdentifier(StatsIdentifiers.highlightsShare)
    }

    private var playTopSongsButton: some View {
        Button(action: playTopSongs) {
            Label("Play Top Songs", systemImage: EnsembleDesign.Icon.play)
                .labelStyle(.titleAndIcon)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .statsActionButtonStyle(prominent: false)
        .disabled(topSongTracks.isEmpty)
        .accessibilityIdentifier(StatsIdentifiers.highlightsPlayTopSongs)
    }

    /// Chevrons at the sides of the first page, faded in and out once.
    private var navigationHint: some View {
        HStack {
            Image(systemName: EnsembleDesign.Icon.back)
            Spacer()
            Image(systemName: EnsembleDesign.Icon.chevronRight)
        }
        .font(.title.weight(.semibold))
        .foregroundStyle(.white.opacity(0.85))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        .padding(.horizontal, EnsembleDesign.Spacing.md)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(.opacity)
    }
}

private extension View {
    /// The reel's round buttons: Liquid Glass where there is any, a material circle before it.
    @ViewBuilder
    func reelGlassCircle() -> some View {
        if #available(iOS 26, macOS 26, *) {
            glassEffect(.regular.interactive(), in: .circle)
        } else {
            background(.ultraThinMaterial, in: Circle())
        }
    }
}

#endif
