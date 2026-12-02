#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

extension StatsIdentifiers {
    static let highlightsOpen = "stats.highlights.open"
    static let highlightsReel = "stats.highlights.reel"
    static let highlightsClose = "stats.highlights.close"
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

/// A heavy blur of the profile photo, or the accent color, under white text. `variant` gives each
/// reel page a gentle shift: the gradient's angle and hue move a little, or, over a photo, only a tint does.
struct HighlightsBackdrop: View {
    let photo: PlatformImage?
    var variant = 0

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
            if let photo {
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
            // A scrim under the text, for contrast on either backdrop.
            Color.black.opacity(photo == nil ? 0.32 : 0.45)
        }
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

/// Full-screen story pages for one period: auto-advancing, tap to move, hold to pause.
struct HighlightsReelView: View {
    let session: HighlightsSession
    @Environment(DependencyContainer.self) private var deps
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverOn
    @State private var index = 0
    @State private var progress = 0.0
    @State private var isHolding = false
    @State private var touchStart: Date?
    @FocusState private var hasFocus: Bool

    private static let pageDuration = 5.0
    #if os(iOS)
    private static let topInset: CGFloat = 60
    #else
    private static let topInset: CGFloat = 24
    #endif
    private var reel: HighlightReel { session.reel }
    private var pages: [HighlightReel.Page] { reel.pages }
    private var isLastPage: Bool { index == pages.count - 1 }

    /// Timers run only while the reel is visible, active and nobody is holding or using VoiceOver.
    private var isPlaying: Bool {
        !isHolding && !voiceOverOn && scenePhase == .active && !isLastPage
    }

    var body: some View {
        ZStack {
            HighlightsBackdrop(photo: session.backdrop, variant: index)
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
        .ignoresSafeArea()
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
        .task(id: isPlaying) {
            guard isPlaying else { return }
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                let now = clock.now
                let elapsed = last.duration(to: now)
                last = now
                progress += (Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18) / Self.pageDuration
                if progress >= 1 {
                    go(1)
                    if isLastPage { return }
                }
            }
        }
    }

    private func go(_ step: Int) {
        let next = index + step
        guard pages.indices.contains(next) else {
            // Backwards from the first page restarts it; forwards from the last stays put.
            if step < 0 { progress = 0 }
            return
        }
        withAnimation(.easeOut(duration: 0.2)) { index = next }
        progress = isLastPage ? 1 : 0
    }

    /// Taps move, a hold pauses, a swipe down closes. The finger going down pauses at once.
    private var touchLayer: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            if touchStart == nil { touchStart = Date() }
                            isHolding = true
                        }
                        .onEnded { value in
                            let held = Date().timeIntervalSince(touchStart ?? Date())
                            touchStart = nil
                            isHolding = false
                            if value.translation.height > 100, abs(value.translation.width) < value.translation.height {
                                dismiss()
                            } else if held < 0.25, abs(value.translation.width) < 20, abs(value.translation.height) < 20 {
                                go(value.location.x < proxy.size.width / 2 ? -1 : 1)
                            }
                        }
                )
        }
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
            HStack {
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: EnsembleDesign.Icon.close)
                        .font(.body.weight(.bold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier(StatsIdentifiers.highlightsClose)
            }
            Spacer()
            if pages[index] == .summary {
                ShareLink(
                    item: HighlightsShareImage(reel: reel, deps: deps),
                    preview: SharePreview("My Ensemble Highlights")
                ) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, EnsembleDesign.Spacing.md)
                        .background(.white, in: Capsule())
                        .foregroundColor(.black)
                }
                .accessibilityIdentifier(StatsIdentifiers.highlightsShare)
            }
        }
        .padding(.horizontal, EnsembleDesign.Spacing.lg)
        .padding(.top, Self.topInset)
        .padding(.bottom, 40)
    }

    private func fill(of page: Int) -> Double {
        page < index ? 1 : page == index ? min(progress, 1) : 0
    }
}

// MARK: - Pages

/// One page: a single accessibility element that reads as a sentence.
private struct HighlightsPageView: View {
    let page: HighlightReel.Page
    let reel: HighlightReel

    private var snapshot: StatsSnapshot { reel.snapshot }
    private var periodTitle: String { StatsFormat.periodTitle(for: snapshot, period: snapshot.period) }
    private var minutesText: String { StatsFormat.minuteCount(snapshot.totalSeconds).formatted() }
    private var minutesNoun: String { StatsFormat.minuteCount(snapshot.totalSeconds) == 1 ? "minute" : "minutes" }

    var body: some View {
        // Every page is one centred column, centred in the room between the progress bar and the bottom
        // (the summary keeps room for Share).
        // Tries the full page first, then drops the runners-up, then shrinks the artwork and the text, taking
        // the first that fits the room: a short phone, a long title or a larger text size never pushes a page off screen.
        ViewThatFits(in: .vertical) {
            column(artwork: 220, runnersUp: true)
            column(artwork: 220, runnersUp: false)
            column(artwork: 150, runnersUp: false)
            column(artwork: 96, runnersUp: false).dynamicTypeSize(...DynamicTypeSize.small)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, EnsembleDesign.Spacing.xl)
        // The same region on every page: below the progress bars and Close, above the bottom controls.
        .padding(.top, 150)
        .padding(.bottom, 130)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .foregroundColor(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier(StatsIdentifiers.highlightsPage(page.name))
    }

    // MARK: Content

    private func column(artwork: CGFloat, runnersUp: Bool) -> some View {
        VStack(alignment: .center, spacing: EnsembleDesign.Spacing.lg) {
            content(artwork: artwork, runnersUp: runnersUp)
        }
    }

    @ViewBuilder
    private func content(artwork size: CGFloat, runnersUp showsRunners: Bool) -> some View {
        switch page {
        case .total:
            eyebrow(periodTitle)
            Text(minutesText)
                .font(.system(size: 104, weight: .heavy, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
            Text("\(minutesNoun) listened \(StatsFormat.phrase(for: snapshot.period))")
                .font(.title2.weight(.bold))
            if let comparison = StatsFormat.comparison(for: snapshot) {
                StatsTrendLabel(comparison, color: .white.opacity(0.9)).font(.title3)
            }
        case .artist:
            if let lead = reel.topArtist {
                eyebrow("Top Artist")
                artwork(.artists, lead, dimension: size)
                title(lead.title)
                detail(StatsFormat.minutes(lead.seconds))
                if showsRunners { runnersUp(reel.artists.dropFirst()) }
            }
        case .song:
            if let lead = reel.topSong {
                eyebrow("Top Song")
                artwork(.songs, lead, dimension: size)
                title(lead.title)
                detail("\(lead.subtitle ?? StatsService.unknownArtistName) · \(StatsFormat.plays(lead.plays)) · \(StatsFormat.minutes(lead.seconds))")
                if showsRunners { runnersUp(reel.songs.dropFirst()) }
            }
        case .album:
            if let lead = reel.topAlbum {
                eyebrow("Top Album")
                artwork(.albums, lead, dimension: size)
                title(lead.title)
                detail("\(lead.subtitle ?? StatsService.unknownArtistName) · \(StatsFormat.minutes(lead.seconds))")
                if showsRunners { runnersUp(reel.albums.dropFirst()) }
            }
        case .insight(let card):
            eyebrow(card.kind.label)
            Text(card.number)
                .font(.system(size: 96, weight: .heavy, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
            // The caption would only repeat a headline that already names what the number counts.
            if !Self.repeats(card.numberCaption, in: card.headline) {
                Text(card.numberCaption).font(.title3.weight(.semibold)).foregroundColor(.white.opacity(0.9))
            }
            Text(card.headline).font(.title2.weight(.bold)).fixedSize(horizontal: false, vertical: true)
        case .summary:
            summary(artwork: size)
        }
    }

    private func summary(artwork size: CGFloat) -> some View {
        VStack(spacing: EnsembleDesign.Spacing.lg) {
            eyebrow("Your Highlights · \(periodTitle)")
            if let album = reel.topAlbum { artwork(.albums, album, dimension: size) }
            Text("\(minutesText) \(minutesNoun)")
                .font(.system(size: 52, weight: .heavy, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            VStack(spacing: EnsembleDesign.Spacing.md) {
                summaryLine("Top Artist", reel.topArtist?.title)
                summaryLine("Top Song", reel.topSong?.title)
                summaryLine("Top Album", reel.topAlbum?.title)
            }
        }
    }

    /// True when every notable word of the caption already appears in the headline.
    private static func repeats(_ caption: String, in headline: String) -> Bool {
        let words = caption.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 }
        let headline = headline.lowercased()
        return !words.isEmpty && words.allSatisfy { headline.contains($0) }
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
        StatsEntryArtwork(kind: kind, entry: entry, items: reel.items, size: .large, dimension: dimension)
            .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
    }

    private func runnersUp(_ entries: ArraySlice<StatsEntry>) -> some View {
        VStack(alignment: .center, spacing: 6) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { offset, entry in
                Text("\(offset + 2)  \(entry.title)")
                    .font(.callout.weight(.semibold))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
            }
        }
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
#endif
