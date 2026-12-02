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

/// Which song a page plays. Pure, so the choices can be tested: the page's own song, the top song of the page's
/// artist or album (the copy of it heard longest), the insight's featured song or artist, else the top song.
public enum ReelClipPlanner {
    public static func track(for page: HighlightReel.Page, in reel: HighlightReel) -> Track? {
        let entry: StatsEntry? = switch page {
        case .song: reel.topSong
        case .artist: reel.topArtist
        case .album: reel.topAlbum
        case .insight(let card): card.featuredEntry ?? reel.topSong
        case .total, .summary: reel.topSong
        }
        return playable(entry, in: reel) ?? playable(reel.topSong, in: reel)
    }

    private static func playable(_ entry: StatsEntry?, in reel: HighlightReel) -> Track? {
        guard let entry, !reel.items.hidden.contains(entry.id) else { return nil }
        return reel.items.tracks[entry.id]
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

    func clip(for track: Track) async -> ReelClip? {
        if track.isAppleMusic { return await applePreview(for: track) }
        if let path = track.localFilePath, FileManager.default.fileExists(atPath: path) {
            return ReelClip(url: PlaybackLocalFilePolicy.preparedPlaybackURL(forPath: path), startFraction: Self.startFraction)
        }
        guard case .directStream(let url)? = try? await syncCoordinator.getStreamURL(for: track, quality: .original) else {
            return nil
        }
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
    func beginExternalPreview() -> Bool
    func endExternalPreview(resume: Bool)
    /// The queue's playback state now and then each change.
    func playbackStates() -> AsyncStream<PlaybackState>
}

/// The audio session while a reel plays: the ring/silent switch is obeyed until the user asks for sound.
@MainActor
protocol ReelAudioSessionManaging: AnyObject {
    func begin(onVolumeUp: @escaping @MainActor () -> Void)
    /// Plays even with the silent switch on, without taking over Now Playing.
    func allowOverSilentSwitch()
    /// Puts back what the app had; `deactivate` also lets other apps' audio return.
    func end(deactivate: Bool)
}

/// The music of one reel viewing. Every open starts unmuted; the speaker only toggles mute for that viewing.
@MainActor
@Observable
public final class ReelAudioController {
    public enum Phase { case idle, active, ended }

    public private(set) var phase = Phase.idle
    public private(set) var isMuted = false
    /// The queue started playing again while the reel was up (lock screen, AirPods), or the viewing ended:
    /// the reel is silent for the rest of the viewing.
    public private(set) var queueTookOver = false
    /// Whether the speaker can do anything.
    public var canPlaySound: Bool { phase == .active && !queueTookOver }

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
    @ObservationIgnored private var outgoing: [Task<Void, Never>] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var queueWatch: Task<Void, Never>?
    @ObservationIgnored private var requestedTrackID: String?
    @ObservationIgnored private var isHolding = false

    static let crossFade: TimeInterval = 0.8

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

    /// Pauses the queue if it is playing and starts the session. Once per viewing.
    public func begin() {
        guard phase == .idle else { return }
        phase = .active
        session.begin { [weak self] in self?.volumeUp() }
        summary.queueWasPlaying = host.beginExternalPreview()
        watchQueue()
    }

    /// The song to play for the page now showing; nil fades the music out.
    public func show(_ track: Track?) {
        guard canPlaySound else { return }
        guard let track else {
            requestedTrackID = nil
            loadTask?.cancel()
            fadeOutCurrent()
            return
        }
        // The same song on the next page keeps playing.
        guard track.playbackIdentity != requestedTrackID else { return }
        requestedTrackID = track.playbackIdentity
        loadTask?.cancel()
        loadTask = Task { await load(track) }
    }

    public func setHolding(_ holding: Bool) {
        isHolding = holding
        guard canPlaySound else { return }
        if holding { current?.player.pause() } else { current?.player.resume() }
    }

    public func toggleMute() {
        guard canPlaySound else { return }
        isMuted.toggle()
        if !isMuted { session.allowOverSilentSwitch() }
        applyVolume(over: 0.15)
    }

    /// Ends the viewing: fades out, puts the audio session back and resumes the queue if the reel paused it and
    /// nothing else has resumed it. Safe to call more than once.
    public func end(fadeOut: TimeInterval = 0.5) async {
        guard phase == .active else { return }
        phase = .ended
        loadTask?.cancel()
        queueWatch?.cancel()
        let resumes = summary.queueWasPlaying && !queueTookOver
        let last = current
        current = nil
        if let last {
            await last.player.fade(to: 0, over: fadeOut)
            last.player.stop()
        }
        for task in outgoing { await task.value }
        outgoing = []
        session.end(deactivate: !resumes)
        host.endExternalPreview(resume: resumes)
        summary.queueResumed = resumes
        EnsembleLogger.info(
            "Reel audio: clipsAttempted=\(summary.clipsAttempted) played=\(summary.clipsPlayed) failed=\(summary.clipsFailed) "
                + "queueWasPlaying=\(summary.queueWasPlaying) queueResumed=\(resumes) tookOver=\(queueTookOver)"
        )
    }

    // MARK: - Clips

    private func load(_ track: Track) async {
        summary.clipsAttempted += 1
        guard let clip = await resolver.clip(for: track), !Task.isCancelled else {
            if !Task.isCancelled { failed() }
            return
        }
        let player = makePlayer()
        guard await player.start(clip), !Task.isCancelled, canPlaySound else {
            player.stop()
            if !Task.isCancelled { failed() }
            return
        }
        summary.clipsPlayed += 1
        fadeOutCurrent()
        current = (track.playbackIdentity, player)
        if isHolding { player.pause() }
        await player.fade(to: targetVolume, over: Self.crossFade)
    }

    private func failed() {
        summary.clipsFailed += 1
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
        outgoing.append(Task {
            await last.fade(to: 0, over: Self.crossFade)
            last.stop()
        })
    }

    // MARK: - The queue and the volume buttons

    private func volumeUp() {
        guard canPlaySound else { return }
        session.allowOverSilentSwitch()
        if isMuted {
            isMuted = false
            applyVolume(over: 0.15)
        }
    }

    /// If the queue plays again while the reel is up, the user wants it: the reel goes quiet and leaves it alone.
    private func watchQueue() {
        queueWatch = Task { [weak self, host] in
            // Armed once the queue is seen not playing, so the state from before our own pause does not count.
            var armed = false
            for await state in host.playbackStates() {
                guard let self, self.phase == .active else { return }
                switch state {
                case .playing, .buffering:
                    guard armed else { continue }
                    self.queueTookOver = true
                    self.loadTask?.cancel()
                    self.fadeOutCurrent()
                    return
                default:
                    armed = true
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
        let player = AVPlayer(playerItem: item)
        player.volume = 0
        self.player = player
        if clip.startFraction > 0,
           let seconds = try? await item.asset.load(.duration).seconds, seconds.isFinite, seconds > 40 {
            // Far enough in to be past the intro, with room left to play.
            let start = min(seconds * clip.startFraction, seconds - 30)
            await player.seek(to: CMTime(seconds: start, preferredTimescale: 600))
        }
        player.play()
        let deadline = Date().addingTimeInterval(Self.startTimeout)
        while Date() < deadline, !Task.isCancelled {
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
    private var quietUntil = Date.distantPast
    private var overridesSwitch = false

    func begin(onVolumeUp: @escaping @MainActor () -> Void) {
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
    }

    func allowOverSilentSwitch() {
        guard !overridesSwitch else { return }
        overridesSwitch = true
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        quietUntil = Date().addingTimeInterval(1)
    }

    func end(deactivate: Bool) {
        volumeObserver = nil
        let session = AVAudioSession.sharedInstance()
        if let previous {
            try? session.setCategory(previous.category, mode: previous.mode, policy: previous.policy, options: previous.options)
        }
        previous = nil
        overridesSwitch = false
        if deactivate { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
    }
}
#else
@MainActor
final class ReelAudioSession: ReelAudioSessionManaging {
    func begin(onVolumeUp: @escaping @MainActor () -> Void) {}
    func allowOverSilentSwitch() {}
    func end(deactivate: Bool) {}
}
#endif

extension ReelAudioController {
    public static func make(playback: PlaybackService, syncCoordinator: SyncCoordinator) -> ReelAudioController {
        ReelAudioController(
            host: playback, session: ReelAudioSession(),
            resolver: ReelClipResolver(syncCoordinator: syncCoordinator), makePlayer: { AVReelClipPlayer() }
        )
    }
}
#endif
