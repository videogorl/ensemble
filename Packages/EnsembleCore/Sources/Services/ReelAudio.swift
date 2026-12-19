#if os(iOS) || os(macOS)
import AVFoundation
import Foundation
import Observation
#if os(iOS)
import MusicKit
#endif

// Music for the Stats highlight reel. It lives entirely outside the queue: its own AVPlayers, no
// `PlaybackService` transport, no Now Playing or remote-command registration, no listening log and no Plex
// timeline. The only things it asks of `PlaybackService` are `beginExternalPreview` and `endExternalPreview`.

/// A few seconds of one song for a reel page.
struct ReelClip: Equatable, Sendable {
    let url: URL
    /// Where in the song to start, as a fraction of its length; 0 for Apple's own preview clip.
    let startFraction: Double
}

/// Which song each page plays, chosen once for the whole reel so that no song repeats while others remain. Pure, so
/// the choices can be tested. Each page prefers a song tied to its hero: the song page its song; the artist page
/// that artist's top song of the period (else the copy heard longest); the album page a top song from it; an
/// insight its featured song, or its featured artist's or album's; a by-part page the songs of its parts' leaders, the
/// part with the most listening first; the busiest-parts page the top songs of those parts. The total and summary
/// pages, which have no hero, and any page whose own songs are used or unplayable take the next top song not yet used.
public enum ReelClipPlanner {
    /// For each page, the songs to try in order (the first is the page's pick; the rest are fallbacks for when the
    /// pick cannot be played).
    public static func plan(for reel: HighlightReel) -> [[Track]] {
        let hidden = reel.items.hidden
        func track(_ entry: StatsEntry?) -> Track? {
            guard let entry, !hidden.contains(entry.id) else { return nil }
            return reel.items.tracks[entry.id]
        }
        let pool = reel.songPool.compactMap(track)
        func fromArtist(_ entry: StatsEntry?) -> [Track] {
            let own = track(entry)
            let songs = own?.artistRatingKey.map { key in
                pool.filter { $0.artistRatingKey == key && $0.sourceCompositeKey == own?.sourceCompositeKey }
            } ?? []
            return songs + [own].compactMap { $0 }
        }
        func fromAlbum(_ entry: StatsEntry?) -> [Track] {
            let own = track(entry)
            let songs = own?.albumRatingKey.map { key in
                pool.filter { $0.albumRatingKey == key && $0.sourceCompositeKey == own?.sourceCompositeKey }
            } ?? []
            return songs + [own].compactMap { $0 }
        }
        func preferred(_ page: HighlightReel.Page) -> [Track] {
            switch page {
            case .song: return [track(reel.topSong)].compactMap { $0 }
            case .artist: return fromArtist(reel.topArtist)
            case .album: return fromAlbum(reel.topAlbum)
            case .insight(let card):
                guard let entry = card.featuredEntry else { return [] }
                switch entry.kind {
                case .song: return [track(entry)].compactMap { $0 }
                case .artist: return fromArtist(entry)
                case .album: return fromAlbum(entry)
                }
            case .byPart(let kind):
                let leaders = (reel.partTiles[kind] ?? []).sorted { $0.part.seconds > $1.part.seconds }.compactMap(\.entry)
                return leaders.flatMap { entry -> [Track] in
                    switch kind {
                    case .song: return [track(entry)].compactMap { $0 }
                    case .artist: return fromArtist(entry)
                    case .album: return fromAlbum(entry)
                    }
                }
            case .busiestParts:
                return reel.busiestParts.compactMap { track(reel.items.visible($0.songs).first) }
            case .total, .summary: return []
            }
        }
        // Pages with the most specific claim choose first: the song page its song, an insight its featured song,
        // then the rest by page order, and last the pages with no hero.
        func rank(_ page: HighlightReel.Page) -> Int {
            switch page {
            case .song: return 0
            case .insight(let card): return card.featuredEntry?.kind == .song ? 1 : 3
            case .artist, .album, .byPart: return 2
            case .busiestParts: return 3
            case .total, .summary: return 4
            }
        }
        var used = Set<String>()
        var plan = [[Track]](repeating: [], count: reel.pages.count)
        for index in reel.pages.indices.sorted(by: { (rank(reel.pages[$0]), $0) < (rank(reel.pages[$1]), $1) }) {
            var seen = Set<String>()
            let fresh = (preferred(reel.pages[index]) + pool)
                .filter { !used.contains($0.playbackIdentity) && seen.insert($0.playbackIdentity).inserted }
            // Every song used already: reuse the best rather than going quiet.
            let list = fresh.isEmpty ? Array(pool.prefix(1)) : fresh
            plan[index] = list
            if let first = list.first { used.insert(first.playbackIdentity) }
        }
        return plan
    }
}

/// Turns a track into a clip: a downloaded file, a direct stream of the original file from the server, or Apple's
/// 30-second preview. Anything that would need a transcode, or that cannot be reached, is no clip.
protocol ReelClipResolving: Sendable {
    func clip(for track: Track) async -> ReelClip?
}

struct ReelClipResolver: ReelClipResolving {
    static let startFraction = 0.35
    let syncCoordinator: SyncCoordinator
    /// The track with its downloaded copy attached when there is one, as playback resolves it.
    let withDownload: @MainActor @Sendable (Track) async -> Track
    /// Whether the network allows streaming from the server: the cellular preference and Low Data Mode, as for playback.
    let canStream: @MainActor @Sendable () -> Bool

    /// A stream the player can read as it arrives, judged from the file's extension, so a song that would need
    /// the server to transcode never opens a decision session for a few seconds of preview.
    static func isDirectPlayable(_ track: Track) -> Bool {
        guard let key = track.streamKey, !key.isEmpty else { return false }
        return PlexAudioFormatSupport.supportsIncrementalPlayback(
            codec: nil, container: nil, fileExtension: (key as NSString).pathExtension
        )
    }

    func clip(for track: Track) async -> ReelClip? {
        if track.isAppleMusic { return await applePreview(for: track) }
        let track = await withDownload(track)
        if let path = track.localFilePath, FileManager.default.fileExists(atPath: path) {
            return ReelClip(url: PlaybackLocalFilePolicy.preparedPlaybackURL(forPath: path), startFraction: Self.startFraction)
        }
        // The original file's own part URL, built without asking the server anything: a clip never opens a
        // transcode decision or timeline session.
        guard await canStream(), Self.isDirectPlayable(track), let key = track.streamKey,
              case .directStream(let url)? = try? await syncCoordinator.assembleStreamResolution(
                  for: track, from: .directStream(partKey: key)
              ) else { return nil }
        return ReelClip(url: url, startFraction: Self.startFraction)
    }

    private func applePreview(for track: Track) async -> ReelClip? {
        #if os(iOS)
        guard MusicAuthorization.currentStatus == .authorized, let catalogID = track.appleMusicCatalogID else { return nil }
        let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(catalogID))
        guard let url = try? await request.response().items.first?.previewAssets?.first?.url else { return nil }
        return ReelClip(url: url, startFraction: 0)
        #else
        return nil
        #endif
    }
}

/// One clip's player.
@MainActor
protocol ReelClipPlaying: AnyObject {
    /// Loads the clip and starts it silently; false when it cannot play.
    func start(_ clip: ReelClip) async -> Bool
    func fade(to volume: Float, over seconds: TimeInterval) async
    func pause()
    func resume()
    func stop()
}

/// The queue's side of a reel: pausing it for the reel and putting it back.
@MainActor
protocol ReelPlaybackHosting: AnyObject {
    /// Pauses a playing queue under a claim; `onReleased` runs when anything else takes the claim away.
    func beginExternalPreview(onReleased: @escaping @MainActor () -> Void) -> PlaybackService.ExternalPreviewClaim
    /// Whether the queue was resumed; a stale claim does nothing.
    func endExternalPreview(_ token: UUID, resume: Bool) -> Bool
    /// Whether the claim still describes the queue: same song and session, nothing has released it.
    func isExternalPreviewLive(_ token: UUID) -> Bool
    /// The queue's playback state now and then each change.
    func playbackStates() -> AsyncStream<PlaybackState>
    var playbackState: PlaybackState { get }
}

/// The audio session while a reel plays: the ring/silent switch is obeyed until the user asks for sound.
@MainActor
protocol ReelAudioSessionManaging: AnyObject {
    /// `onDisturbed` fires when anything unusual happens to the session: an interruption begins or the route changes.
    func begin(onVolumeUp: @escaping @MainActor () -> Void, onDisturbed: @escaping @MainActor () -> Void)
    /// Whether the ring/silent switch is on silent; nil when it cannot be told (not iOS, or the probe failed).
    func silentSwitchIsOn() async -> Bool?
    /// Plays even with the silent switch on, without taking over Now Playing.
    func allowOverSilentSwitch()
    /// Stops overriding the session. `restorePrevious` puts back the category the app had before the reel; it is
    /// false when the queue plays (or is about to) and owns the configuration. The session is never deactivated:
    /// the reel is mixable, so other audio is not stopped by it, and a running queue must keep its session.
    func end(restorePrevious: Bool)
}

/// The music of one reel viewing. Opened over music that is playing, the reel is silent and leaves that music alone
/// until the speaker is tapped; the tap does what opening does over a quiet queue: pauses the queue under the
/// external-preview claim and plays the reel's clips. Otherwise the speaker only toggles mute for that viewing.
@MainActor
@Observable
public final class ReelAudioController {
    public enum Phase { case idle, active, ended }

    public private(set) var phase = Phase.idle
    public private(set) var isMuted = false
    /// The reel is silent and has not touched the queue or the audio session: music was playing when it opened, or
    /// the app went to the background. A tap on the speaker starts its sound.
    public private(set) var awaitsTap = false
    /// Something unusual happened while the reel played (the queue changed under it, a call, a route change): the
    /// reel is silent for the rest of the viewing, forgets its resume and leaves the queue and its audio session alone.
    public private(set) var queueTookOver = false
    /// The silent switch is on and the reel has not been told to play over it, so nothing can be heard.
    public private(set) var isSilencedBySwitch = false
    /// The page showing has no song that can be played: none to try, or none would load.
    public private(set) var pageIsQuiet = false
    /// Whether the speaker can do anything.
    public var canPlaySound: Bool { phase == .active && !queueTookOver }
    /// Whether the reel's own sound is running: it has claimed the queue and the session.
    private var isLive: Bool { canPlaySound && !awaitsTap }

    /// One line per viewing, without titles; see `end()`.
    private(set) var summary = Summary()
    struct Summary: Equatable {
        var clipsAttempted = 0
        var clipsPlayed = 0
        var clipsFailed = 0
        var queueWasPlaying = false
        var queueResumed = false
    }

    @ObservationIgnored private let host: ReelPlaybackHosting
    @ObservationIgnored private let session: ReelAudioSessionManaging
    @ObservationIgnored private let resolver: ReelClipResolving
    @ObservationIgnored private let makePlayer: @MainActor () -> ReelClipPlaying
    @ObservationIgnored private var current: (id: String, player: ReelClipPlaying)?
    @ObservationIgnored private var outgoing: [(task: Task<Void, Never>, player: ReelClipPlaying)] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var queueWatch: Task<Void, Never>?
    @ObservationIgnored private var requestedTrackID: String?
    @ObservationIgnored private var isHolding = false
    /// The app is inactive (Control Center, a call banner): the clip waits, and the reel goes on when it is back.
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var ownsSession = false
    /// The songs of the page showing, kept while the reel awaits a tap so the tap can start them.
    @ObservationIgnored private var pageTracks: [Track] = []
    @ObservationIgnored private var playsOverSwitch = false
    @ObservationIgnored private var previewToken: UUID?
    @ObservationIgnored private var pending: ReelClipPlaying?
    @ObservationIgnored private var clipLimit: Task<Void, Never>?

    static let crossFade: TimeInterval = 0.8
    /// The longest one clip plays: a few pages, so the last page cannot stream the rest of the song.
    static let clipLimit: TimeInterval = 24

    init(
        host: ReelPlaybackHosting,
        session: ReelAudioSessionManaging,
        resolver: ReelClipResolving,
        makePlayer: @escaping @MainActor () -> ReelClipPlaying
    ) {
        self.host = host
        self.session = session
        self.resolver = resolver
        self.makePlayer = makePlayer
    }

    /// Starts the viewing. Once per viewing. Music playing or starting is left alone until the speaker is tapped, and
    /// so is a queue another preview holds.
    public func begin() {
        guard phase == .idle else { return }
        phase = .active
        let isIdle = switch host.playbackState {
        case .paused, .stopped, .failed: true
        case .loading, .buffering, .playing: false
        }
        if !(isIdle && claim()) { awaitsTap = true }
    }

    /// Pauses the queue if it is playing and starts the session: what opening over a quiet queue does, and what the
    /// tap does when the reel awaits one. Nothing starts unless the host grants the claim or has nothing to claim;
    /// a refusal (a track loading, another reel holding the queue) leaves the reel silent.
    private func claim() -> Bool {
        // The queue pauses before the session changes category, so nothing hears the switch.
        let claim = host.beginExternalPreview(onReleased: { [weak self] in self?.abandon() })
        guard claim != .refused else {
            EnsembleLogger.debug("Reel audio: the queue refused the claim; the reel stays silent")
            return false
        }
        previewToken = claim.token
        summary.queueWasPlaying = summary.queueWasPlaying || previewToken != nil
        ownsSession = true
        session.begin(onVolumeUp: { [weak self] in self?.volumeUp() }, onDisturbed: { [weak self] in self?.abandon() })
        watchQueue()
        checkSilentSwitch()
        return true
    }

    /// The songs to try for the page now showing, in order: the first that can be played plays. None fades the
    /// music out.
    public func show(_ tracks: [Track]) {
        pageTracks = tracks
        guard isLive else {
            pageIsQuiet = tracks.isEmpty
            return
        }
        guard let first = tracks.first else {
            pageIsQuiet = true
            requestedTrackID = nil
            cancelLoad()
            fadeOutCurrent()
            return
        }
        // The same song on the next page keeps playing.
        guard first.playbackIdentity != requestedTrackID else { return }
        pageIsQuiet = false
        requestedTrackID = first.playbackIdentity
        cancelLoad()
        loadTask = Task { await load(tracks) }
    }

    public func show(_ track: Track?) { show(track.map { [$0] } ?? []) }

    public func setHolding(_ holding: Bool) {
        isHolding = holding
        applyPause()
    }

    /// The app went inactive or came back; the clip pauses meanwhile.
    public func setSuspended(_ suspended: Bool) {
        isSuspended = suspended
        applyPause()
        // The switch may have been flipped while the app was away.
        if !suspended { checkSilentSwitch() }
    }

    private func applyPause() {
        guard isLive else { return }
        if isHolding || isSuspended {
            stopOutgoing()
            current?.player.pause()
        } else {
            current?.player.resume()
        }
    }

    public func toggleMute() {
        guard canPlaySound else { return }
        EnsembleLogger.debug("Reel audio: speaker tapped, awaitsTap=\(awaitsTap) muted=\(isMuted) silencedBySwitch=\(isSilencedBySwitch)")
        // A tap is a request for sound: it takes over from the queue, plays over the switch and starts the page's song.
        if awaitsTap {
            guard claim() else { return }
            awaitsTap = false
            isMuted = false
            playOverSwitch()
            show(pageTracks)
            return
        }
        // With the switch on silent the speaker shows as off; tapping it plays over the switch.
        if isSilencedBySwitch {
            playOverSwitch()
            return
        }
        isMuted.toggle()
        if !isMuted { playOverSwitch() }
        applyVolume(over: 0.15)
    }

    private func playOverSwitch() {
        isSilencedBySwitch = false
        playsOverSwitch = true
        session.allowOverSilentSwitch()
    }

    /// Ends the viewing: fades out, puts the audio session back and resumes the queue if the reel paused it and
    /// nothing else has resumed it. Safe to call more than once.
    public func end(fadeOut: TimeInterval = 0.5) async {
        guard phase == .active else { return }
        phase = .ended
        cancelLoad()
        queueWatch?.cancel()
        // Resumed only if the reel paused it and nothing else has started it or taken its output away.
        let resumes = previewToken != nil && !queueTookOver
        let last = current
        current = nil
        clipLimit?.cancel()
        if let last {
            await last.player.fade(to: 0, over: fadeOut)
            last.player.stop()
        }
        for entry in outgoing { await entry.task.value }
        outgoing = []
        // The host first: a queue it resumes configures the session for its own track. If it did not resume (or
        // there was nothing to resume), the app's own category goes back, unless the queue took over.
        var accepted = false
        if let token = previewToken { accepted = host.endExternalPreview(token, resume: resumes) }
        previewToken = nil
        releaseSession(restorePrevious: !accepted && !queueTookOver)
        summary.queueResumed = summary.queueResumed || accepted
        EnsembleLogger.info(
            "Reel audio: clipsAttempted=\(summary.clipsAttempted) played=\(summary.clipsPlayed) failed=\(summary.clipsFailed) "
                + "queueWasPlaying=\(summary.queueWasPlaying) resumeRequested=\(resumes) accepted=\(accepted) "
                + "abandoned=\(queueTookOver)"
        )
    }

    private func releaseSession(restorePrevious: Bool) {
        guard ownsSession else { return }
        ownsSession = false
        session.end(restorePrevious: restorePrevious)
    }

    // MARK: - Clips

    private func load(_ tracks: [Track]) async {
        summary.clipsAttempted += 1
        // The page's own song if it can be played, else the next one, so a page is not silent for one bad file.
        var found: (Track, ReelClip)?
        for track in tracks {
            if let clip = await resolver.clip(for: track) { found = (track, clip); break }
            if Task.isCancelled { return }
        }
        guard let (track, clip) = found, !Task.isCancelled else {
            if !Task.isCancelled { failed() }
            return
        }
        let player = makePlayer()
        pending = player
        let started = await player.start(clip)
        if pending === player { pending = nil }
        guard started, !Task.isCancelled, isLive else {
            player.stop()
            if !Task.isCancelled { failed() }
            return
        }
        summary.clipsPlayed += 1
        fadeOutCurrent()
        current = (track.playbackIdentity, player)
        if isHolding || isSuspended { player.pause() }
        clipLimit?.cancel()
        let identity = track.playbackIdentity
        clipLimit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.clipLimit - Self.crossFade))
            guard !Task.isCancelled, let self, self.current?.id == identity else { return }
            self.requestedTrackID = nil
            self.fadeOutCurrent()
        }
        await player.fade(to: targetVolume, over: Self.crossFade)
    }

    /// Stops a clip that is still loading, wherever its load has got to.
    private func cancelLoad() {
        loadTask?.cancel()
        pending?.stop()
        pending = nil
    }

    private func stopOutgoing() {
        for entry in outgoing {
            entry.task.cancel()
            entry.player.stop()
        }
        outgoing = []
    }

    private func failed() {
        summary.clipsFailed += 1
        pageIsQuiet = true
        // The reel stays quiet rather than carrying the last page's song under the wrong page.
        fadeOutCurrent()
    }

    private var targetVolume: Float { isMuted ? 0 : 1 }

    private func applyVolume(over seconds: TimeInterval) {
        guard let player = current?.player else { return }
        let volume = targetVolume
        Task { await player.fade(to: volume, over: seconds) }
    }

    private func fadeOutCurrent() {
        guard let last = current?.player else { return }
        current = nil
        outgoing.append((Task {
            await last.fade(to: 0, over: Self.crossFade)
            last.stop()
        }, last))
    }

    // MARK: - The queue and the volume buttons

    /// One probe, at the start and when the app comes back: not while the reel is already playing over the switch.
    private func checkSilentSwitch() {
        guard isLive, !playsOverSwitch else { return }
        Task { [weak self, session] in
            let silent = await session.silentSwitchIsOn()
            guard let self, self.isLive, !self.playsOverSwitch, let silent else { return }
            self.isSilencedBySwitch = silent
        }
    }

    /// Heard only while the reel's sound runs: the session reports it, and the reel has no session while it awaits a
    /// tap, when the volume buttons belong to the music that is playing.
    private func volumeUp() {
        guard isLive else { return }
        playOverSwitch()
        if isMuted {
            isMuted = false
            applyVolume(over: 0.15)
        }
    }

    /// The app left the screen: the reel's audio ends and the queue the reel paused carries on, as the user would
    /// expect when leaving the app with music playing. Back on screen the reel is where it is when opened over music:
    /// silent, holding no claim and no session, until the speaker is tapped. Starting again from there is safe for the
    /// same reasons opening is: the tap claims whatever the queue is doing then.
    public func backgrounded() {
        guard isLive else { return }
        awaitsTap = true
        silence()
        queueWatch?.cancel()
        requestedTrackID = nil
        var accepted = false
        if let token = previewToken { accepted = host.endExternalPreview(token, resume: true) }
        previewToken = nil
        summary.queueResumed = summary.queueResumed || accepted
        releaseSession(restorePrevious: !accepted)
        // Asked again after the next tap: the switch may be flipped meanwhile.
        playsOverSwitch = false
        isSilencedBySwitch = false
    }

    /// One rule for anything unusual: the reel stops its clips, lets go of the audio session and gives up its
    /// resume, and stays silent for the rest of the viewing. No attempt to do the right thing per case. Handing the
    /// queue new music from the reel is one of these too.
    public func abandon() {
        guard isLive else { return }
        queueTookOver = true
        silence()
        releaseSession(restorePrevious: false)
    }

    /// The reel stops at once, before anything else is heard: a load in progress, the clip playing (no fade) and
    /// any still fading out.
    private func silence() {
        cancelLoad()
        stopOutgoing()
        clipLimit?.cancel()
        current?.player.stop()
        current = nil
    }

    /// The queue taking over is the host's claim on its pause going: another song or session, or anything that
    /// resumed, skipped, sought or cleared it. The published state only prompts the question: MusicKit can publish
    /// `playing` for a moment after the reel's own pause, and a queue near its end can blink, so a state alone is not
    /// a takeover. With no claim (the queue was not playing when the reel opened), the queue starting to play is.
    private func watchQueue() {
        queueWatch = Task { [weak self, host] in
            var seenFirst = false
            for await state in host.playbackStates() {
                guard let self, self.phase == .active else { return }
                guard seenFirst else { seenFirst = true; continue }  // the state the reel's own pause left
                let takenOver = self.previewToken.map { !host.isExternalPreviewLive($0) } ?? (state == .playing || state == .loading)
                if takenOver {
                    self.abandon()
                    return
                }
            }
        }
    }
}

// MARK: - Real parts

extension PlaybackService: ReelPlaybackHosting {
    func playbackStates() -> AsyncStream<PlaybackState> {
        let snapshots = snapshots()
        return AsyncStream { continuation in
            let task = Task {
                for await snapshot in snapshots { continuation.yield(snapshot.playbackState) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@MainActor
final class AVReelClipPlayer: ReelClipPlaying {
    private var player: AVPlayer?
    private var fadeTask: Task<Void, Never>?
    private static let startTimeout: TimeInterval = 6

    func start(_ clip: ReelClip) async -> Bool {
        let item = AVPlayerItem(url: clip.url)
        // A few seconds of a song: no need to buffer ahead like a queue does.
        item.preferredForwardBufferDuration = 10
        let player = AVPlayer(playerItem: item)
        player.volume = 0
        self.player = player
        let deadline = Date().addingTimeInterval(Self.startTimeout)
        // Finding the start point is bounded by the same timeout as starting, and is dropped when cancelled.
        var from: Double?
        if clip.startFraction > 0 {
            from = await withTaskGroup(of: Double?.self) { group in
                group.addTask {
                    guard let seconds = try? await item.asset.load(.duration).seconds, seconds.isFinite, seconds > 40 else { return nil }
                    // Far enough in to be past the intro, with room left to play.
                    return min(seconds * clip.startFraction, seconds - 30)
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(Self.startTimeout))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
        }
        guard !Task.isCancelled, self.player === player else { return false }
        if let from {
            item.forwardPlaybackEndTime = CMTime(seconds: from + ReelAudioController.clipLimit + 6, preferredTimescale: 600)
            await player.seek(to: CMTime(seconds: from, preferredTimescale: 600))
        } else {
            item.forwardPlaybackEndTime = CMTime(seconds: ReelAudioController.clipLimit + 6, preferredTimescale: 600)
        }
        // Torn down while loading or seeking: nothing may start.
        guard !Task.isCancelled, self.player === player, Date() < deadline else { return false }
        player.play()
        while Date() < deadline, !Task.isCancelled, self.player === player {
            if item.status == .failed { return false }
            if player.timeControlStatus == .playing { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    func fade(to volume: Float, over seconds: TimeInterval) async {
        fadeTask?.cancel()
        guard let player else { return }
        let task = Task { @MainActor in
            let from = player.volume
            let steps = max(Int(seconds / 0.03), 1)
            for step in 1...steps {
                guard !Task.isCancelled else { return }
                player.volume = from + (volume - from) * Float(step) / Float(steps)
                try? await Task.sleep(for: .milliseconds(30))
            }
            player.volume = volume
        }
        fadeTask = task
        await task.value
    }

    func pause() { player?.pause() }
    func resume() { player?.play() }

    func stop() {
        fadeTask?.cancel()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}

#if os(iOS)
@MainActor
final class ReelAudioSession: ReelAudioSessionManaging {
    private struct Previous {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let policy: AVAudioSession.RouteSharingPolicy
        let options: AVAudioSession.CategoryOptions
    }

    private var previous: Previous?
    private var volumeObserver: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var quietUntil = Date.distantPast
    private var overridesSwitch = false

    func begin(onVolumeUp: @escaping @MainActor () -> Void, onDisturbed: @escaping @MainActor () -> Void) {
        let session = AVAudioSession.sharedInstance()
        previous = Previous(
            category: session.category, mode: session.mode, policy: session.routeSharingPolicy, options: session.categoryOptions
        )
        // Ambient follows the ring/silent switch, mixes with other audio and does not claim Now Playing.
        try? session.setCategory(.ambient, mode: .default, options: [])
        try? session.setActive(true)
        quietUntil = Date().addingTimeInterval(1)
        volumeObserver = session.observe(\.outputVolume, options: [.old, .new]) { [weak self] _, change in
            guard let old = change.oldValue, let new = change.newValue, new > old else { return }
            Task { @MainActor in
                guard let self, Date() > self.quietUntil else { return }
                onVolumeUp()
            }
        }
        // A device coming or going, or an interruption, is unusual; the reel's own category changes are not.
        observers = [
            NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
                guard reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
                MainActor.assumeIsolated { onDisturbed() }
            },
            NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
                guard type == .began else { return }
                MainActor.assumeIsolated { onDisturbed() }
            },
        ]
    }

    /// Times a short silent system sound. System sounds follow the ring/silent switch (they are muted on silent and
    /// then complete at once) and play outside the app's audio session, so the probe neither ducks nor interrupts
    /// the queue or a clip, and a sound of zeros is inaudible on a switch that is off. About 0.15 s of sound that
    /// finishes in under half that is taken as silent; the cut-off sits well between "immediately" and "0.15 s".
    func silentSwitchIsOn() async -> Bool? {
        guard let url = Self.silentSoundURL() else { return nil }
        var soundID: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(url as CFURL, &soundID) == kAudioServicesNoError else { return nil }
        defer { AudioServicesDisposeSystemSoundID(soundID) }
        let clock = ContinuousClock()
        let start = clock.now
        let finished = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await withCheckedContinuation { continuation in
                AudioServicesPlaySystemSoundWithCompletion(soundID) { continuation.resume(returning: true) }
            } }
            group.addTask {
                try? await Task.sleep(for: .seconds(1))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        guard finished else { return nil }
        let elapsed = start.duration(to: clock.now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let silent = seconds < Self.silentSoundLength / 2
        EnsembleLogger.info("Reel audio: silent switch probe took \(String(format: "%.3f", seconds)) s, switch is \(silent ? "on silent" : "off")")
        return silent
    }

    private static let silentSoundLength = 0.15

    /// A tiny mono 8 kHz PCM WAV of zeros, written once to the temporary directory.
    private static func silentSoundURL() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-reel-silence.wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let samples = Int(8000 * silentSoundLength)
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + samples * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(8000)); append(UInt32(16000)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(samples * 2))
        data.append(Data(count: samples * 2))
        return (try? data.write(to: url, options: .atomic)) != nil ? url : nil
    }

    func allowOverSilentSwitch() {
        guard !overridesSwitch else { return }
        overridesSwitch = true
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        quietUntil = Date().addingTimeInterval(1)
    }

    func end(restorePrevious: Bool) {
        volumeObserver = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if restorePrevious, let previous {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(previous.category, mode: previous.mode, policy: previous.policy, options: previous.options)
        }
        previous = nil
        overridesSwitch = false
    }
}
#else
@MainActor
final class ReelAudioSession: ReelAudioSessionManaging {
    func begin(onVolumeUp: @escaping @MainActor () -> Void, onDisturbed: @escaping @MainActor () -> Void) {}
    func silentSwitchIsOn() async -> Bool? { nil }
    func allowOverSilentSwitch() {}
    func end(restorePrevious: Bool) {}
}
#endif

extension ReelAudioController {
    public static func make(playback: PlaybackService, syncCoordinator: SyncCoordinator) -> ReelAudioController {
        ReelAudioController(
            host: playback, session: ReelAudioSession(),
            resolver: ReelClipResolver(
                syncCoordinator: syncCoordinator,
                withDownload: { [weak playback] track in await playback?.resolveTrackForPlaybackIfNeeded(track) ?? track },
                canStream: { [weak playback] in
                    guard let playback else { return false }
                    return playback.isPlexStreamingAllowedOnCurrentNetwork() && !playback.isTransportNetworkConstrained()
                }
            ),
            makePlayer: { AVReelClipPlayer() }
        )
    }
}
#endif
