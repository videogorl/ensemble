import Combine
import EnsembleDomain
import EnsembleSupport
import Foundation
import MediaPlayer
import UIKit
import WatchConnectivity

/// A play, shuffle or radio for the iPhone. With a collection the iPhone reads the whole list itself; `tracks`
/// (or `loadTracks`) stand in when it can't.
struct WatchRemoteQueueReplacementRequest {
    let kind: WatchCompanionCommandKind
    var tracks: [WatchCompanionTrackPayload] = []
    var startIndex: Int?
    var collection: EnsembleCompanionCollection?
    /// The tapped track `.play` starts at.
    var start: WatchCompanionTrackPayload?
    var loadTracks: (@MainActor () async -> [WatchCompanionTrackPayload])?
}

@MainActor
final class WatchSessionModel: NSObject, ObservableObject {
    @Published private(set) var snapshot: WatchCompanionSessionSnapshot?
    @Published private(set) var queueSnapshot: WatchCompanionQueueSnapshot?
    @Published private(set) var playlistTargets: [WatchCompanionPlaylistTargetSnapshot] = []
    @Published private(set) var isQueueLoading = false
    @Published private(set) var queueErrorMessage: String?
    private var hasDeferredQueueRequest = false
    @Published private(set) var isReachable = false
    @Published private(set) var isCommandInFlight = false
    @Published private(set) var pendingQueueReplacement: WatchRemoteQueueReplacementRequest?
    @Published private(set) var statusMessage = "Open Ensemble on iPhone to connect."

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var isSystemNowPlayingProxyEnabled = false
    private var inFlightCommandID: UUID?
    private var inFlightCompletion: ((Bool, String?) -> Void)?
    private var inFlightQueueReplacement: WatchRemoteQueueReplacementRequest?
    /// Sends the tracks when the iPhone can't read the in-flight command's collection.
    private var inFlightFallback: (@MainActor (Bool) async -> Void)?
    private var fallbackTask: Task<Void, Never>?
    private let commandDeadline = Debouncer(delay: .seconds(60), clock: ContinuousClock())
    private var requestedQueueArtworkRevision: Int?
    private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []
    private var systemArtwork: (data: Data, artwork: MPMediaItemArtwork)?

    override init() {
        super.init()
        activate()
        #if DEBUG
        startAutomationPhoneTicks()
        #endif
    }

    #if DEBUG
    private var automationTickTimer: Timer?

    /// `-EnsembleAutomationPhoneTicks YES`: applies a playing iPhone snapshot every second, as a paired iPhone
    /// does while it plays, so a simulator can show what those updates cost.
    private func startAutomationPhoneTicks() {
        guard UserDefaults.standard.bool(forKey: "EnsembleAutomationPhoneTicks") else { return }
        var tick = 0.0
        automationTickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                tick += 1
                self.apply(WatchCompanionSessionSnapshot(
                    currentTrack: WatchCompanionTrackSnapshot(
                        id: "automation", sourceKey: nil, title: "Automation Tick", artistName: "Probe",
                        albumTitle: nil, artworkData: nil
                    ),
                    playbackState: .playing, playbackError: nil, currentTime: tick, duration: 600,
                    currentQueueIndex: 0, queueCount: 1, isShuffleEnabled: false, repeatMode: .off,
                    updatedAt: Date(), supportsCollections: true
                ))
                self.updateSystemNowPlayingProxy()
                self.statusMessage = "Connected to iPhone"
            }
        }
    }
    #endif

    var isPlaying: Bool {
        snapshot?.playbackState.isPlaying ?? false
    }

    var canPlayNext: Bool {
        guard let snapshot, snapshot.currentTrack != nil, snapshot.queueCount > 0 else { return false }
        return snapshot.currentQueueIndex < snapshot.queueCount - 1 || snapshot.repeatMode != .off
    }

    /// The iPhone is reachable and playing, so playback started on the Watch should go there.
    var isPlayingOnPhone: Bool {
        isReachable && isPlaying
    }

    var currentTrackTitle: String {
        snapshot?.currentTrack?.title ?? "Not Playing"
    }

    var currentTrackSubtitle: String {
        let artist = snapshot?.currentTrack?.artistName
        let album = snapshot?.currentTrack?.albumTitle

        switch (artist?.isEmpty == false ? artist : nil, album?.isEmpty == false ? album : nil) {
        case let (.some(artist), .some(album)):
            return "\(artist) - \(album)"
        case let (.some(artist), nil):
            return artist
        case let (nil, .some(album)):
            return album
        case (nil, nil):
            return statusMessage
        }
    }

    var progress: Double {
        snapshot?.progress ?? 0
    }

    var elapsedText: String {
        formatTime(snapshot?.currentTime ?? 0)
    }

    var remainingText: String {
        guard let snapshot else { return "-0:00" }
        return "-" + formatTime(max(0, snapshot.duration - snapshot.currentTime))
    }

    var shouldConfirmQueueReplacement: Bool {
        snapshot?.isQueueProtected == true
    }

    /// The iPhone reads a named list from its own library, so the Watch need not send every track.
    var supportsCollections: Bool {
        snapshot?.supportsCollections == true
    }

    func requestQueueReplacement(_ request: WatchRemoteQueueReplacementRequest) {
        guard request.collection != nil || !request.tracks.isEmpty || request.loadTracks != nil else { return }
        if shouldConfirmQueueReplacement {
            pendingQueueReplacement = request
            return
        }
        perform(request, confirmed: false)
    }

    func confirmQueueReplacement() {
        guard let request = pendingQueueReplacement else { return }
        pendingQueueReplacement = nil
        perform(request, confirmed: true)
    }

    /// Play Next, Play Last or Add to Playlist on a list: the collection when the iPhone can read it, else its tracks.
    func requestAction(
        _ kind: WatchCompanionCommandKind,
        collection: EnsembleCompanionCollection?,
        targetID: String? = nil,
        targetSourceKey: String? = nil,
        loadTracks: @escaping @MainActor () async -> [WatchCompanionTrackPayload]
    ) {
        let sendTracks: @MainActor (Bool) async -> Void = { [weak self] retryingCollection in
            let tracks = await loadTracks()
            guard !Task.isCancelled, let self, let fitted = self.fitting(kind, tracks, startIndex: nil) else { return }
            self.send(
                kind, tracks: fitted.tracks, targetID: targetID, targetSourceKey: targetSourceKey,
                retryingCollection: retryingCollection)
        }
        if let collection, supportsCollections {
            send(kind, collection: collection, targetID: targetID, targetSourceKey: targetSourceKey, fallback: sendTracks)
        } else {
            Task { await sendTracks(false) }
        }
    }

    private func perform(_ request: WatchRemoteQueueReplacementRequest, confirmed: Bool) {
        let booleanValue: Bool? = confirmed ? true : nil
        let sendTracks: @MainActor (Bool) async -> Void = { [weak self] retryingCollection in
            var tracks = request.tracks
            if tracks.isEmpty, let loadTracks = request.loadTracks { tracks = await loadTracks() }
            guard !Task.isCancelled else { return }
            let startIndex = request.startIndex ?? request.start.flatMap { start in
                tracks.firstIndex {
                    $0.id == start.id && $0.sourceKey == start.sourceKey && $0.playlistItemID == start.playlistItemID
                }
            }
            guard let self, let fitted = self.fitting(request.kind, tracks, startIndex: startIndex) else { return }
            self.send(
                request.kind,
                queueRevision: self.snapshot?.queueRevision,
                tracks: fitted.tracks,
                startIndex: fitted.startIndex,
                booleanValue: booleanValue,
                replacement: request,
                retryingCollection: retryingCollection
            )
        }
        if let collection = request.collection, supportsCollections {
            send(
                request.kind,
                itemID: request.start?.id,
                itemSourceKey: request.start?.sourceKey,
                itemPlaylistItemID: request.start?.playlistItemID,
                queueRevision: snapshot?.queueRevision,
                collection: collection,
                booleanValue: booleanValue,
                replacement: request,
                fallback: sendTracks
            )
        } else {
            Task { await sendTracks(false) }
        }
    }

    /// Most of a Watch Connectivity message (about 64 KB) a track list may take.
    private static let trackBudget = 56_000

    /// `tracks` as one message can carry them: all when they fit, else the window around the tapped track for
    /// Play, a random sample for Shuffle and Radio, the first ones for Play Next and Play Last. Nil, with a status,
    /// for a playlist add, which must not drop tracks, or for no tracks.
    private func fitting(
        _ kind: WatchCompanionCommandKind,
        _ tracks: [WatchCompanionTrackPayload],
        startIndex: Int?
    ) -> (tracks: [WatchCompanionTrackPayload], startIndex: Int?)? {
        guard !tracks.isEmpty else { return nil }
        let sample = Array(tracks.prefix(50))
        let sampleSize = (try? encoder.encode(sample).count) ?? Self.trackBudget
        let size = sampleSize * tracks.count / sample.count
        guard size > Self.trackBudget else { return (tracks, startIndex) }
        let limit = max(1, tracks.count * Self.trackBudget / size)
        switch kind {
        case .play:
            let window = EnsembleCompanionQueuePolicy.playWindow(count: tracks.count, startIndex: startIndex ?? 0, limit: limit)
            return (Array(tracks[window.range]), window.startIndex)
        case .shuffle, .radio:
            return (Array(tracks.shuffled().prefix(limit)), nil)
        case .playNext, .playLast:
            return (Array(tracks.prefix(limit)), nil)
        default:
            statusMessage = "Too many tracks to send to iPhone."
            return nil
        }
    }

    func cancelQueueReplacement() {
        pendingQueueReplacement = nil
    }

    func canControl(_ tracks: [WatchCompanionTrackPayload]) -> Bool {
        canControl(sourceKeys: tracks.map(\.sourceKey))
    }

    func canControl(sourceKeys: [String]) -> Bool {
        guard let enabledSourceKeys = snapshot?.enabledSourceKeys, !sourceKeys.isEmpty else { return false }
        return sourceKeys.allSatisfy { sourceKey in
            enabledSourceKeys.contains { EnsembleSourceScope.isCompatible(sourceKey, $0) }
        }
    }

    func activate() {
        guard WCSession.isSupported() else {
            statusMessage = "Watch Connectivity is unavailable."
            return
        }

        let session = WCSession.default
        session.delegate = self
        session.activate()
        isReachable = session.isReachable
    }

    func send(
        _ kind: WatchCompanionCommandKind,
        time: TimeInterval? = nil,
        itemID: String? = nil,
        itemSourceKey: String? = nil,
        itemPlaylistItemID: String? = nil,
        queueRevision: Int? = nil,
        tracks: [WatchCompanionTrackPayload]? = nil,
        startIndex: Int? = nil,
        collection: EnsembleCompanionCollection? = nil,
        booleanValue: Bool? = nil,
        repeatMode: WatchCompanionRepeatMode? = nil,
        targetID: String? = nil,
        targetSourceKey: String? = nil,
        targetTitle: String? = nil,
        replacement: WatchRemoteQueueReplacementRequest? = nil,
        fallback: (@MainActor (Bool) async -> Void)? = nil,
        retryingCollection: Bool = false,
        completion: ((Bool, String?) -> Void)? = nil
    ) {
        guard WCSession.isSupported() else {
            completion?(false, "Watch Connectivity is unavailable.")
            return
        }
        if let collection, !canControl(sourceKeys: collection.members.map(\.sourceKey)) {
            statusMessage = "Source is not synced to iPhone."
            completion?(false, statusMessage)
            return
        }
        if let tracks, !canControl(tracks) {
            statusMessage = "Source is not synced to iPhone."
            completion?(false, statusMessage)
            return
        }
        guard WCSession.default.activationState == .activated else {
            statusMessage = "Waiting for iPhone connection."
            completion?(false, statusMessage)
            return
        }
        guard inFlightCommandID == nil, !isCommandInFlight || retryingCollection else {
            statusMessage = "Another iPhone action is still in progress."
            completion?(false, statusMessage)
            return
        }

        let command = WatchCompanionCommand(
            kind: kind,
            time: time,
            itemID: itemID,
            itemSourceKey: itemSourceKey,
            itemPlaylistItemID: itemPlaylistItemID,
            queueRevision: queueRevision,
            tracks: tracks,
            startIndex: startIndex,
            collection: collection,
            booleanValue: booleanValue,
            repeatMode: repeatMode,
            targetID: targetID,
            targetSourceKey: targetSourceKey,
            targetTitle: targetTitle
        )
        guard let payload = try? encoder.encode(command), payload.count < 65_000 else {
            // Larger than one Watch Connectivity message; it would fail without a word.
            statusMessage = "Too many tracks to send to iPhone."
            completion?(false, statusMessage)
            return
        }
        inFlightCommandID = command.id
        inFlightCompletion = completion
        inFlightFallback = fallback
        if kind == .play || kind == .shuffle || kind == .radio {
            inFlightQueueReplacement = replacement
                ?? WatchRemoteQueueReplacementRequest(kind: kind, tracks: tracks ?? [], startIndex: startIndex)
        }
        isCommandInFlight = true
        startCommandDeadline()

        WCSession.default.sendMessage(
            [WatchCompanionPayloadKey.command: payload],
            replyHandler: { [weak self] reply in
                Task { @MainActor in
                    self?.handleReply(reply)
                }
            },
            errorHandler: { [weak self] error in
                Task { @MainActor in
                    guard let self, self.inFlightCommandID == command.id else { return }
                    self.failCommand(error.localizedDescription)
                }
            }
        )
    }

    func requestQueue() {
        guard !isQueueLoading else { return }
        queueErrorMessage = nil
        guard !isCommandInFlight else {
            hasDeferredQueueRequest = true
            return
        }
        isQueueLoading = true
        requestedQueueArtworkRevision = nil
        send(.requestQueue) { [weak self] accepted, message in
            self?.isQueueLoading = false
            if !accepted { self?.queueErrorMessage = message ?? "Could not load the iPhone queue." }
        }
    }

    func setSystemNowPlayingProxyEnabled(_ isEnabled: Bool) {
        guard isEnabled != isSystemNowPlayingProxyEnabled else {
            updateSystemNowPlayingProxy()
            return
        }

        isSystemNowPlayingProxyEnabled = isEnabled
        if isEnabled {
            configureSystemRemoteCommands()
            updateSystemNowPlayingProxy()
        } else {
            removeSystemRemoteCommands()
        }
    }

    private func handleReply(_ reply: [String: Any]) {
        guard let responseData = reply[WatchCompanionPayloadKey.response] as? Data else {
            failCommand("iPhone returned an invalid response.")
            return
        }

        do {
            let response = try decoder.decode(WatchCompanionCommandResponse.self, from: responseData)
            if let commandID = response.commandID, commandID != inFlightCommandID { return }
            inFlightCommandID = nil
            if let responseSnapshot = response.snapshot {
                apply(responseSnapshot)
                updateSystemNowPlayingProxy()
            }
            if let responseQueue = response.queue {
                queueSnapshot = responseQueue
            }
            if let responseTargets = response.playlistTargets {
                playlistTargets = responseTargets
            }
            if let errorMessage = response.errorMessage, !response.accepted {
                statusMessage = errorMessage
                if response.snapshot?.isQueueProtected == true, response.needsTracks != true {
                    pendingQueueReplacement = inFlightQueueReplacement
                }
            }
            inFlightQueueReplacement = nil
            let fallback = inFlightFallback
            inFlightFallback = nil
            if response.needsTracks == true, let fallback {
                startCommandDeadline()
                fallbackTask = Task {
                    await fallback(true)
                    if !Task.isCancelled, inFlightCommandID == nil { failCommand(statusMessage) }
                }
                return
            }
            commandDeadline.cancel()
            isCommandInFlight = false
            finishCommand(response.accepted, response.errorMessage)
            if let queue = response.queue, inFlightCommandID == nil {
                requestQueueArtworkIfNeeded(for: queue)
            }
        } catch {
            failCommand(error.localizedDescription)
        }
    }

    private func startCommandDeadline() {
        commandDeadline.schedule { [weak self] in
            self?.failCommand("iPhone took too long to respond.")
        }
    }

    private func failCommand(_ message: String) {
        commandDeadline.cancel()
        fallbackTask?.cancel()
        inFlightCommandID = nil
        inFlightQueueReplacement = nil
        inFlightFallback = nil
        isCommandInFlight = false
        statusMessage = message
        finishCommand(false, message)
    }

    private func finishCommand(_ accepted: Bool, _ errorMessage: String?) {
        let completion = inFlightCompletion
        inFlightCompletion = nil
        completion?(accepted, errorMessage)
        if hasDeferredQueueRequest {
            hasDeferredQueueRequest = false
            requestQueue()
        }
    }

    private func requestQueueArtworkIfNeeded(for queue: WatchCompanionQueueSnapshot) {
        guard queue.items.contains(where: { $0.artworkData == nil }),
              requestedQueueArtworkRevision != queue.revision else { return }
        requestedQueueArtworkRevision = queue.revision
        send(.requestQueueArtwork, queueRevision: queue.revision)
    }

    private func handleApplicationContext(_ context: [String: Any]) {
        guard let snapshotData = context[WatchCompanionPayloadKey.snapshot] as? Data else { return }

        do {
            apply(try decoder.decode(WatchCompanionSessionSnapshot.self, from: snapshotData))
            updateSystemNowPlayingProxy()
            statusMessage = isReachable ? "Connected to iPhone" : "Showing last iPhone state"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func apply(_ incoming: WatchCompanionSessionSnapshot) {
        guard snapshot.map({ incoming.updatedAt >= $0.updatedAt }) ?? true else { return }
        guard let currentArtwork = snapshot?.currentTrack?.artworkData,
              let incomingTrack = incoming.currentTrack,
              incomingTrack.artworkData == nil,
              incomingTrack.id == snapshot?.currentTrack?.id,
              incomingTrack.sourceKey == snapshot?.currentTrack?.sourceKey else {
            snapshot = incoming
            return
        }
        snapshot = WatchCompanionSessionSnapshot(
            currentTrack: WatchCompanionTrackSnapshot(
                id: incomingTrack.id,
                sourceKey: incomingTrack.sourceKey,
                title: incomingTrack.title,
                artistName: incomingTrack.artistName,
                albumTitle: incomingTrack.albumTitle,
                artworkData: currentArtwork,
                albumID: incomingTrack.albumID,
                artistID: incomingTrack.artistID,
                trackNumber: incomingTrack.trackNumber,
                discNumber: incomingTrack.discNumber,
                duration: incomingTrack.duration,
                isFavorite: incomingTrack.isFavorite
            ),
            playbackState: incoming.playbackState,
            playbackError: incoming.playbackError,
            currentTime: incoming.currentTime,
            duration: incoming.duration,
            currentQueueIndex: incoming.currentQueueIndex,
            queueCount: incoming.queueCount,
            isShuffleEnabled: incoming.isShuffleEnabled,
            repeatMode: incoming.repeatMode,
            updatedAt: incoming.updatedAt,
            queueRevision: incoming.queueRevision,
            isAutoplayEnabled: incoming.isAutoplayEnabled,
            enabledSourceKeys: incoming.enabledSourceKeys,
            isQueueProtected: incoming.isQueueProtected,
            supportsCollections: incoming.supportsCollections
        )
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let totalSeconds = max(0, Int(time))
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    private func configureSystemRemoteCommands() {
        guard remoteCommandTargets.isEmpty else { return }
        let commandCenter = MPRemoteCommandCenter.shared()
        addSystemRemoteTarget(to: commandCenter.playCommand, kind: .togglePlayPause)
        addSystemRemoteTarget(to: commandCenter.pauseCommand, kind: .togglePlayPause)
        addSystemRemoteTarget(to: commandCenter.togglePlayPauseCommand, kind: .togglePlayPause)
        addSystemRemoteTarget(to: commandCenter.nextTrackCommand, kind: .next)
        addSystemRemoteTarget(to: commandCenter.previousTrackCommand, kind: .previous)

        let shuffleTarget = commandCenter.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let isEnabled = event.shuffleType == .items || event.shuffleType == .collections
            Task { @MainActor in
                self?.send(.toggleShuffle, booleanValue: isEnabled)
            }
            return .success
        }
        remoteCommandTargets.append((commandCenter.changeShuffleModeCommand, shuffleTarget))

        let repeatTarget = commandCenter.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode = Self.repeatMode(for: event.repeatType)
            Task { @MainActor in
                self?.send(.cycleRepeatMode, repeatMode: mode)
            }
            return .success
        }
        remoteCommandTargets.append((commandCenter.changeRepeatModeCommand, repeatTarget))
    }

    private func addSystemRemoteTarget(
        to command: MPRemoteCommand,
        kind: WatchCompanionCommandKind
    ) {
        let target = command.addTarget { [weak self] _ in
            Task { @MainActor in
                guard self?.isSystemNowPlayingProxyEnabled == true else { return }
                self?.send(kind)
            }
            return .success
        }
        remoteCommandTargets.append((command, target))
    }

    private func removeSystemRemoteCommands() {
        for (command, target) in remoteCommandTargets {
            command.removeTarget(target)
        }
        remoteCommandTargets.removeAll()
    }

    private func updateSystemNowPlayingProxy() {
        guard isSystemNowPlayingProxyEnabled else { return }
        guard let snapshot, let track = snapshot.currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            MPRemoteCommandCenter.shared().changeShuffleModeCommand.isEnabled = false
            MPRemoteCommandCenter.shared().changeRepeatModeCommand.isEnabled = false
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyPlaybackDuration: snapshot.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: snapshot.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: snapshot.playbackState == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyExternalContentIdentifier: track.id,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: snapshot.currentQueueIndex,
            MPNowPlayingInfoPropertyPlaybackQueueCount: snapshot.queueCount
        ]
        if let artistName = track.artistName { info[MPMediaItemPropertyArtist] = artistName }
        if let albumTitle = track.albumTitle { info[MPMediaItemPropertyAlbumTitle] = albumTitle }
        if let artwork = systemArtwork(for: track.artworkData) {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = snapshot.playbackState == .playing ? .playing : .paused

        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.playCommand.isEnabled = snapshot.playbackState != .playing
        commandCenter.pauseCommand.isEnabled = snapshot.playbackState == .playing
        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.nextTrackCommand.isEnabled = canPlayNext
        commandCenter.previousTrackCommand.isEnabled = true
        commandCenter.changeShuffleModeCommand.isEnabled = true
        commandCenter.changeRepeatModeCommand.isEnabled = true
        commandCenter.changeShuffleModeCommand.currentShuffleType = snapshot.isShuffleEnabled ? .items : .off
        commandCenter.changeRepeatModeCommand.currentRepeatType = Self.repeatType(for: snapshot.repeatMode)
    }

    nonisolated private static func repeatMode(for type: MPRepeatType) -> WatchCompanionRepeatMode {
        switch type {
        case .all: .all
        case .one: .one
        case .off: .off
        @unknown default: .off
        }
    }

    nonisolated private static func repeatType(for mode: WatchCompanionRepeatMode) -> MPRepeatType {
        switch mode {
        case .all: .all
        case .one: .one
        case .off: .off
        }
    }

    private func systemArtwork(for data: Data?) -> MPMediaItemArtwork? {
        guard let data else {
            systemArtwork = nil
            return nil
        }
        if systemArtwork?.data == data { return systemArtwork?.artwork }
        guard let image = UIImage(data: data) else { return nil }
        let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        systemArtwork = (data, artwork)
        return artwork
    }
}

extension WatchSessionModel: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor [weak self] in
            self?.isReachable = session.isReachable
            if let error {
                self?.statusMessage = error.localizedDescription
            }
            self?.handleApplicationContext(session.receivedApplicationContext)
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            isReachable = session.isReachable
            if !isReachable, isCommandInFlight, inFlightCommandID == nil {
                failCommand("Waiting for iPhone connection.")
            }
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        Task { @MainActor [weak self] in
            self?.handleApplicationContext(applicationContext)
        }
    }
}
