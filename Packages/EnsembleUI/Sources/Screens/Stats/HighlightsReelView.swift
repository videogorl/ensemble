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
    /// True exactly while a finger is down; the system clears it if the touch is cancelled, so a hold cannot stick.
    @GestureState private var isTouching = false
    @State private var touchStart: Date?
    /// Each page's hero artwork, for its backdrop, as it loads.
    @State private var heroImages: [Int: PlatformImage] = [:]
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
        !isHolding && !isPaused && !voiceOverOn && !usesLargeTextLayout && scenePhase == .active && !isLastPage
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
        .task {
            albumArtwork = await HighlightsShareImage.albumArtwork(for: reel, deps: deps)
            artworkSettled = true
        }
        .task { await showNavigationHintOnce() }
        .task(id: artworkSettled && index >= pages.count - 2) { await drawCard() }
        .onChange(of: index) {
            audio?.show(clipPlan[index])
            if voiceOverOn {
                AccessibilityNotification.Announcement("Page \(index + 1) of \(pages.count), \(Self.title(of: pages[index]))").post()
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
                audio?.setHolding(isPaused)
            }
        }
        .onChange(of: isPaused) { audio?.setHolding(isPaused || isHolding) }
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
                HighlightsMosaic(reel: reel).id(index).transition(.opacity)
            }
        }
        .clipped()
        .ignoresSafeArea()
    }

    private var page: some View {
        HighlightsPageView(
            page: pages[index], reel: reel, card: card, scrolls: usesLargeTextLayout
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
    static func title(of page: HighlightReel.Page) -> String {
        switch page {
        case .total: return "Listening Time"
        case .artist: return "Top Artist"
        case .song: return "Top Song"
        case .album: return "Top Album"
        case .insight(let card): return card.kind.label
        case .summary: return "Your Highlights"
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

    private var topBar: some View {
        VStack(spacing: EnsembleDesign.Spacing.sm) {
            ReelProgressBars(count: pages.count, index: index, timer: $timer)
                // Dimmed while the page is held or paused.
                .opacity(isPaused || isHolding ? 0.45 : 1)
                .animation(.easeOut(duration: 0.2), value: isPaused || isHolding)
                .padding(.horizontal, EnsembleDesign.Spacing.lg)
            ReelGlassGroup {
                HStack(spacing: 0) {
                    Spacer()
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
        .padding(.top, EnsembleDesign.Spacing.sm)
    }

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

/// Whether an entry has a cover to show: a library row that is not hidden.
private func reelHasCover(_ kind: StatsRankingKind, _ entry: StatsEntry, in reel: HighlightReel) -> Bool {
    let items = reel.items
    guard !items.hidden.contains(entry.id) else { return false }
    switch kind {
    case .songs: return items.tracks[entry.id] != nil
    case .artists: return items.artists[entry.id] != nil
    case .albums: return items.albums[entry.id] != nil || items.tracks[entry.id] != nil
    }
}

/// A mosaic of the period's covers behind the total page, drifting slowly (still under Reduce Motion), darkened so the
/// number stays legible over it. It is a layer of the reel itself, not part of the page view: its rotated, scaled
/// grid is wider than the screen by design, and anything inside the page's view hierarchy (even hidden from
/// accessibility, even as a background) was reported as part of the page element's frame, 594 pt wide on a 402 pt
/// screen. The reel's background is clipped.
private struct HighlightsMosaic: View {
    let reel: HighlightReel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    @State private var drifting = false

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
                .offset(x: drifting ? -tile * 0.2 : tile * 0.2, y: drifting ? tile * 0.1 : -tile * 0.1)
                .rotationEffect(.degrees(-8))
                .scaleEffect(1.25)
                .brightness(-0.2)
                .opacity(revealed ? 0.3 : 0)
                .blur(radius: 2)
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                withAnimation(.easeOut(duration: 0.8)) { revealed = true }
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 18).repeatForever(autoreverses: true)) { drifting = true }
            }
        }
    }
}

/// One page: a single accessibility element that reads as a sentence. Its parts come in when the page appears:
/// numbers count up in place, lines slide in one after another, artwork scales in. Nothing moves while VoiceOver is
/// on; with Reduce Motion the parts only fade and numbers do not count. A page is rebuilt each time it becomes
/// current, so its entrance runs again when the user taps back to it.
private struct HighlightsPageView: View {
    let page: HighlightReel.Page
    let reel: HighlightReel
    /// The summary's card, once drawn for this reel.
    let card: HighlightsRenderedCard?
    /// At accessibility text sizes: one scrolling column of words, without artwork or runners-up.
    let scrolls: Bool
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
            } else if let breadth {
                detail(breadth).modifier(piece(3))
            }
        case .artist:
            if let lead = reel.topArtist {
                eyebrow("Top Artist").modifier(piece(0))
                if size > 0 { artwork(.artists, lead, dimension: size).modifier(piece(1, scales: true)) }
                title(lead.title).modifier(piece(2))
                detail("\(Self.minutes(lead.seconds)) · \(StatsFormat.songPlays(lead.plays))").modifier(piece(3))
                if runners > 0 { runnersUp(.artists, reel.artists.dropFirst().prefix(runners)).modifier(piece(4)) }
            }
        case .song:
            if let lead = reel.topSong {
                eyebrow("Top Song").modifier(piece(0))
                if size > 0 { artwork(.songs, lead, dimension: size).modifier(piece(1, scales: true)) }
                title(lead.title).modifier(piece(2))
                detail("\(lead.subtitle ?? StatsService.unknownArtistName) · \(StatsFormat.plays(lead.plays)) · \(Self.minutes(lead.seconds))")
                    .modifier(piece(3))
                if runners > 0 { runnersUp(.songs, reel.songs.dropFirst().prefix(runners)).modifier(piece(4)) }
            }
        case .album:
            if let lead = reel.topAlbum {
                eyebrow("Top Album").modifier(piece(0))
                if size > 0 { artwork(.albums, lead, dimension: size).modifier(piece(1, scales: true)) }
                title(lead.title).modifier(piece(2))
                detail("\(lead.subtitle ?? StatsService.unknownArtistName) · \(Self.minutes(lead.seconds))").modifier(piece(3))
                if runners > 0 { runnersUp(.albums, reel.albums.dropFirst().prefix(runners)).modifier(piece(4)) }
            }
        case .insight(let card):
            // The big number has one job; the caption says what it counts unless the line says so, and the line
            // under them is the payoff: who or when.
            let line = Self.payoff(of: card)
            eyebrow(card.kind.label).modifier(piece(0))
            if runners > 0, size > 0, let entry = card.featuredEntry, let kind = featuredCoverKind(entry) {
                artwork(kind, entry, dimension: min(size * 0.6, width)).modifier(piece(1, scales: true))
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

    /// "2,145 songs · 252 artists", for the first page when there is no comparison to show.
    private var breadth: String? {
        guard snapshot.songCount > 0 else { return nil }
        return "\(StatsFormat.counted(snapshot.songCount, "song", "songs")) · \(StatsFormat.counted(snapshot.artistCount, "artist", "artists"))"
    }

    /// Minutes spelled out, as a celebratory page says them.
    private static func minutes(_ seconds: TimeInterval) -> String {
        StatsFormat.counted(StatsFormat.minuteCount(seconds), "minute", "minutes")
    }

    /// The line under an insight's number: the card's own reel line, else its headline unless that says the number
    /// again ("5 PM", then "Your peak hour is 5 PM on Wednesdays.").
    static func payoff(of card: InsightCard) -> String? {
        if let line = card.reelLine { return line }
        return mentions(card.number, in: card.headline) ? nil : card.headline
    }

    /// Whether `number` appears in `text` on its own, not as part of a longer number.
    static func mentions(_ number: String, in text: String) -> Bool {
        var rest = text.startIndex..<text.endIndex
        while !number.isEmpty, let found = text.range(of: number, range: rest) {
            let before = found.lowerBound > text.startIndex ? text[text.index(before: found.lowerBound)] : " "
            let after = found.upperBound < text.endIndex ? text[found.upperBound] : " "
            if !before.isNumber && !after.isNumber { return true }
            rest = found.upperBound..<text.endIndex
        }
        return false
    }

    /// True when the caption's notable words all appear in the line.
    private static func repeats(_ caption: String, in line: String) -> Bool {
        let words = caption.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 }
        let line = line.lowercased()
        return !words.isEmpty && words.allSatisfy { line.contains($0) }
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
            .lineLimit(scrolls ? nil : 3)
            .minimumScaleFactor(scrolls ? 1 : 0.6)
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.title3.weight(.semibold)).foregroundColor(.white.opacity(0.85))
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
            let more = StatsFormat.comparison(for: snapshot)?.text ?? breadth ?? ""
            return "\(periodTitle). \(minutesText) \(minutesNoun) listened \(StatsFormat.phrase(for: snapshot.period)). \(more)"
        case .artist:
            guard let lead = reel.topArtist else { return "" }
            return "Top artist: \(lead.title), \(Self.minutes(lead.seconds)), \(StatsFormat.songPlays(lead.plays)).\(names(reel.artists.dropFirst()))"
        case .song:
            guard let lead = reel.topSong else { return "" }
            return "Top song: \(lead.title) by \(lead.subtitle ?? StatsService.unknownArtistName), \(StatsFormat.plays(lead.plays)), \(Self.minutes(lead.seconds)).\(names(reel.songs.dropFirst()))"
        case .album:
            guard let lead = reel.topAlbum else { return "" }
            return "Top album: \(lead.title) by \(lead.subtitle ?? StatsService.unknownArtistName), \(Self.minutes(lead.seconds)).\(names(reel.albums.dropFirst()))"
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
