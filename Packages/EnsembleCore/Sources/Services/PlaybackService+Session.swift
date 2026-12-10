import AVFoundation
import Combine
import EnsembleAPI
import EnsemblePersistence
import EnsembleSiriShared
import Foundation
import EnsembleDomain
import MediaPlayer
import Nuke
#if canImport(QuartzCore)
    import QuartzCore
#endif
#if canImport(UIKit)
    import UIKit
#endif
#if os(macOS)
    import AppKit
#endif

// Playback commands, engine events, item failure, and the transition background task.
extension PlaybackService {
    nonisolated static func shouldPrepareEndTransitionLease(
        playbackState: PlaybackState,
        currentTime: TimeInterval,
        duration: TimeInterval,
        hasContinuousProviderSuccessor: Bool,
        isFinalEntryReset: Bool = false,
        leadTime: TimeInterval = 4
    ) -> Bool {
        guard playbackState == .playing,
              !hasContinuousProviderSuccessor else { return false }
        if isFinalEntryReset { return true }
        guard currentTime.isFinite,
              duration.isFinite,
              duration > 0,
              leadTime > 0 else { return false }
        return currentTime >= max(0, duration - leadTime)
    }

    nonisolated static func shouldContinuePlaybackRequest(
        generation: UInt64,
        currentGeneration: UInt64,
        queuedTrack: Track,
        queue: [QueueItem],
        currentQueueIndex: Int
    ) -> Bool {
        generation == currentGeneration &&
            queue.indices.contains(currentQueueIndex) &&
            queue[currentQueueIndex].track.playbackIdentity == queuedTrack.playbackIdentity
    }

    enum AudioEnginePreparation: Equatable {
        case reuseExisting
        case createMissing
        case recreateFailed
    }

    /// Decides whether a playback request can reuse the current engine or must
    /// rebuild it first. This keeps "play after stop()" on the normal launch path
    /// instead of falling through to a nil-engine failure after transport resolves.
    nonisolated static func audioEnginePreparation(
        hasAudioEngine: Bool,
        playbackState: PlaybackState
    ) -> AudioEnginePreparation {
        guard hasAudioEngine else {
            return .createMissing
        }
        if case .failed = playbackState {
            return .recreateFailed
        }
        return .reuseExisting
    }

    /// The session and queue item an automatic or toast retry belongs to. Next, Pause, Stop,
    /// or another load starts a new session, so the retry no longer applies (G11).
    struct RetryBinding: Equatable {
        let generation: UInt64
        let itemID: String
    }

    @MainActor
    var currentRetryBinding: RetryBinding? {
        currentQueueItemID.map { RetryBinding(generation: sessionGeneration, itemID: $0) }
    }

    /// A stream that fails after it loaded is retried from where it stopped for
    /// `maximumRebufferSeconds` (the engine's no-audio limit) from its first failure, so a real
    /// network switch does not skip a good track; then the item fails (G11, G12).
    /// Invalid audio data fails the item at once: the server sends the same bytes again,
    /// and a retry from an offset has no length for the short-transcode check to judge.
    @MainActor
    func recoverCurrentStream(after error: Error) {
        guard currentTrack != nil, let binding = currentRetryBinding else { return }
        // Pending work for this session and item already owns the failure. Pending work for a
        // superseded one (Next, a new play) must not hide this stream's failure: drop it.
        if stallRecoveryTask != nil {
            guard stallRecoveryBinding != binding else { return }
            cancelStreamRecovery()
        }
        let itemID = binding.itemID
        // A failed paused load is retried paused.
        let shouldStartPlayback = playbackState == .loading ? playbackPreparationShouldStart : true

        let now = streamRecoveryClock()
        let known = streamRecovery?.itemID == itemID ? streamRecovery : nil
        let startedAt = known?.startedAt ?? now
        // Invalid audio fails at once. A damaged or unstreamable original falls back to a transcode:
        // the reload below resolves to it.
        var isInvalidAudio = false
        switch error as? ProgressiveStreamError {
        case .invalidPayload?:
            isInvalidAudio = true
        case .damagedOriginal?, .unstreamableOriginal?:
            isInvalidAudio = !(currentTrack.map {
                transportCoordinator.fallBackToTranscode(after: error, trackId: $0.playbackIdentity)
            } ?? false)
        default:
            break
        }
        // Reloads are paced: a server that sends enough to start and then drops must not be
        // reloaded in a tight loop.
        let wait = max(0, Self.streamRecoveryMinInterval - (now - (known?.lastReloadAt ?? -.infinity)))
        guard !isInvalidAudio, streamRecoveryWindowAllowsReload(startedAt: startedAt, now: now + wait) else {
            streamRecovery = nil
            scheduleItemFailure(error, binding: binding)
            return
        }
        streamRecovery = StreamRecovery(itemID: itemID, startedAt: startedAt, fromTime: currentTime, lastReloadAt: known?.lastReloadAt)
        EnsembleLogger.playback("ENGINE: stream interrupted -- retrying from \(String(format: "%.1f", currentTime))s, \(String(format: "%.1f", now - startedAt))s into recovery (\(error.localizedDescription))")
        audioEngine?.pause()
        playbackState = .buffering
        updateNowPlayingInfo()

        stallRecoveryBinding = binding
        stallRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var slotReleased = false
            // Once released or replaced, the slot may hold newer work that this task must not clear.
            defer { if !slotReleased, self.stallRecoveryBinding == binding { self.freeStreamRecoverySlot() } }
            if wait > 0 { do { try await self.streamRecoverySleep(wait) } catch { return } }
            guard self.currentRetryBinding == binding else { return }
            // The pacing wait may have used up the window: check it as the reload launches.
            let launchTime = self.streamRecoveryClock()
            if let recovery = self.streamRecovery, recovery.itemID == itemID,
               !self.streamRecoveryWindowAllowsReload(startedAt: recovery.startedAt, now: launchTime) {
                slotReleased = true
                self.streamRecovery = nil
                self.scheduleItemFailure(error, binding: binding)
                return
            }
            self.streamRecovery?.lastReloadAt = launchTime
            await self.retryCurrentTrack(
                forceConnectionRefresh: false,
                reason: "stream-interrupted",
                shouldStartPlayback: shouldStartPlayback,
                binding: binding,
                recoverySlotRelease: {
                    // The reload's source is starting or has failed: a new failure is a new
                    // recovery, not one to drop, and Pause no longer has a pending retry to cancel.
                    slotReleased = true
                    self.freeStreamRecoverySlot()
                }
            )
        }
    }

    /// Drops pending recovery or failure work: its reload or failure is superseded by Next, a new
    /// play, Stop or Pause. A paused stream is refreshed by Play, not by this work.
    @MainActor
    func cancelStreamRecovery() {
        stallRecoveryTask?.cancel()
        freeStreamRecoverySlot()
    }

    /// Frees the slot for the task that is running in it, which must not cancel itself.
    @MainActor
    func freeStreamRecoverySlot() {
        stallRecoveryTask = nil
        stallRecoveryBinding = nil
    }

    /// A reload starts only while the recovery window, the engine's no-audio limit counted from
    /// the first failure, has at least `streamRecoveryMinRemaining` left when it would start.
    @MainActor
    func streamRecoveryWindowAllowsReload(startedAt: TimeInterval, now: TimeInterval) -> Bool {
        AudioPlaybackEngine.maximumRebufferSeconds - (now - startedAt) >= Self.streamRecoveryMinRemaining
    }

    /// Hands an item's failure to `handleItemFailure` after the current event, as pending work
    /// that Pause or a newer item cancels. It stops being pending once it runs: the failure
    /// decision does not suspend, and the skipped-to item's load and autoplay work that follow
    /// must not hold off that item's own failure.
    @MainActor
    func scheduleItemFailure(_ error: Error, binding: RetryBinding) {
        stallRecoveryBinding = binding
        stallRecoveryTask = Task { @MainActor [weak self] in
            // A cancelled task no longer owns the slot; its canceller cleared it.
            guard let self, !Task.isCancelled else { return }
            self.freeStreamRecoverySlot()
            await self.handleItemFailure(error.localizedDescription, binding: binding, cause: error)
        }
    }

    /// Destroys the current audio engine and creates a fresh instance.
    @MainActor
    func recreatePlayer() {
        EnsembleLogger.playback("RECREATE_ENGINE: destroying audio engine and creating fresh instance")
        cleanup()
        setupPlayer()
    }

    /// Ensures a playable AudioPlaybackEngine exists before a new launch request
    /// starts mutating state or waiting on network/file resolution.
    @MainActor
    func prepareAudioEngineForPlaybackIfNeeded() -> Bool {
        switch Self.audioEnginePreparation(
            hasAudioEngine: audioEngine != nil,
            playbackState: playbackState
        ) {
        case .reuseExisting:
            return true
        case .createMissing:
            EnsembleLogger.playback("ENGINE: creating missing audio engine before playback")
            setupPlayer()
        case .recreateFailed:
            recreatePlayer()
        }

        guard audioEngine != nil else {
            EnsembleLogger.playback("ENGINE: failed to prepare audio engine before playback")
            playbackState = .failed("Audio engine not initialized")
            return false
        }

        return true
    }

    /// The session engine events must carry to be acted on.
    var activeEngineSession: PlaybackSessionID {
        PlaybackSessionID(rawValue: sessionGeneration)
    }

    /// Starts a new session: every load request, a stop, a paused load, and a
    /// change of the loaded item. Events and async work from older sessions are stale.
    @discardableResult
    func beginSession() -> UInt64 {
        endScanning()
        sessionGeneration &+= 1
        return sessionGeneration
    }

    /// Which playback states each event is acted on in, for both engines.
    /// Apple Music reports its end while paused at the last frame; the native
    /// engine never ends while paused, so a late native end after a pause is dropped.
    nonisolated static func acceptsEngineEvent(
        _ event: PlaybackEngineEvent,
        from engine: PlaybackEngineKind,
        playbackState: PlaybackState
    ) -> Bool {
        let isActive = switch playbackState {
        case .loading, .buffering, .playing: true
        case .paused, .stopped, .failed: false
        }
        switch event {
        case .progress, .itemChanged, .metadataChanged, .upcomingChanged, .externalPrevious:
            return isActive
        case .ended:
            return isActive || (playbackState == .paused && engine == .appleMusic)
        case .externallyPaused:
            return playbackState == .playing || playbackState == .buffering
        case .externallyResumed:
            return playbackState == .paused
        case .started, .buffered, .stalled, .transitionActive, .failed:
            return true
        }
    }

    /// The single entry for engine events. Staleness is decided here, once.
    @MainActor
    func handleEngineEvent(_ envelope: PlaybackEngineEventEnvelope) {
        guard envelope.session == activeEngineSession else {
            if case .progress = envelope.event { return }
            EnsembleLogger.debug(
                "[EngineEvent] dropped \(envelope.engine) event from session \(envelope.session)"
                    + " active=\(activeEngineSession)"
            )
            return
        }
        guard Self.acceptsEngineEvent(envelope.event, from: envelope.engine, playbackState: playbackState) else {
            return
        }

        switch envelope.event {
        case let .started(trackID):
            handleEngineStarted(trackID: trackID, session: envelope.session)
        case let .progress(trackID, position):
            handleEngineProgress(trackID: trackID, position: position, engine: envelope.engine)
        case let .buffered(trackID, fraction):
            guard currentTrack?.playbackIdentity == trackID else { return }
            let bounded = min(max(fraction, 0), 1)
            guard bounded >= bufferedProgress, abs(bufferedProgress - bounded) > 0.002 else { return }
            bufferedProgress = bounded
        case let .stalled(isStalled):
            guard playbackState == .playing || playbackState == .buffering else { return }
            playbackState = isStalled ? .buffering : .playing
        case let .itemChanged(trackID, kind):
            commitEngineItemChange(trackID: trackID, via: kind, engine: envelope.engine)
        case let .transitionActive(isActive):
            guard isSmartMixTransitionActive != isActive else { return }
            isSmartMixTransitionActive = isActive
            if !isActive { applyPendingShuffleReorder() }
        case .ended:
            handleEngineEnded(session: envelope.session)
        case .externallyPaused:
            applyPauseForHandoff(reason: .system)
        case .externallyResumed:
            EnsembleLogger.info("[EngineEvent] reconciled externally resumed playback")
            // Someone else resumed the queue, so a preview's claim on its pause is over.
            releaseExternalPreview()
            playbackState = .playing
            updateNowPlayingInfo()
        case .externalPrevious:
            previous()
        case let .metadataChanged(track):
            guard let currentTrack,
                  currentTrack.playbackIdentity == track.playbackIdentity,
                  currentTrack != track else { return }
            self.currentTrack = track
            updateNowPlayingInfo()
        case let .upcomingChanged(tracks):
            handleStationUpcomingChanged(tracks)
        case let .failed(error):
            handleEngineFailure(error, session: envelope.session)
        }
    }

    @MainActor
    func handleEngineStarted(trackID: String, session: PlaybackSessionID) {
        guard let track = currentTrack, track.playbackIdentity == trackID else { return }
        // A fresh start reports "playing", as a resume already does (D4).
        reportingController.reportState(track: track, state: "playing", time: currentTime)
        noteItemStarted()
        noteReducedQuality(trackID: trackID)
        applyPendingSeek()
        guard playbackState == .loading || playbackState == .buffering else { return }
        playbackState = .playing
        updateNowPlayingInfo()
        endTrackTransitionBackgroundTask(for: session.rawValue)
    }

    /// Position updates from either engine.
    @MainActor
    func handleEngineProgress(trackID: String?, position: TimeInterval, engine: PlaybackEngineKind) {
        guard position.isFinite, position >= 0 else { return }
        if let trackID, trackID != currentTrack?.playbackIdentity { return }
        let previousTime = currentTime
        let hasContinuousSuccessor = engineHasContinuousSuccessor(engine)
        let isFinalEntryReset = AppleMusicPlaybackEndPolicy.shouldReportFinalEntryReset(
            playbackTime: position,
            lastPlayingTime: previousTime,
            duration: duration,
            isFinalEntry: !hasContinuousSuccessor,
            wasPlaying: playbackState == .playing
        )
        updatePlaybackTimes(rawTime: position)
        if let recovery = streamRecovery, recovery.itemID == currentQueueItemID,
           position - recovery.fromTime >= Self.streamRecoveryProgressSeconds {
            streamRecovery = nil
            healthRetriedItemID = nil
        }
        let scanRate = self.scanRate
        let rate = playbackState == .playing ? scanRate ?? 1 : 0
        let publishedRate = nowPlayingBridge.publishedPlaybackRate ?? rate
        if position < previousTime || scanRate == 0 || publishedRate != rate {
            updateNowPlayingInfo()
        }
        // Only the native engine schedules successors; MusicKit queues its own.
        if engine == .native { scheduleGaplessIfNeeded() }
        updateEndTransitionLease(shouldHold: Self.shouldPrepareEndTransitionLease(
            playbackState: playbackState,
            currentTime: position,
            duration: duration,
            hasContinuousProviderSuccessor: hasContinuousSuccessor,
            isFinalEntryReset: isFinalEntryReset
        ))
        persistPlaybackSnapshotIfNeeded(forObservedTime: position)
        reportingController.observePlayingProgress(
            track: currentTrack,
            time: position,
            duration: duration,
            isNetworkConnected: lastObservedNetworkState?.isConnected == true
        )
    }

    @MainActor
    func engineHasContinuousSuccessor(_ engine: PlaybackEngineKind) -> Bool {
        switch engine {
        case .native:
            guard let audioEngine else { return false }
            return !audioEngine.scheduledTrackIdsInOrder.isEmpty || audioEngine.isSmartMixTransitionActive
        case .appleMusic:
            #if os(iOS) || os(tvOS)
                if #available(iOS 18, *) {
                    return appleMusicEngineAdapter?.hasContinuousSuccessor == true
                }
            #endif
            return false
        }
    }

    /// The current item changed inside an engine: a gapless boundary, a SmartMix
    /// midpoint, a MusicKit-owned advance, or a station pick. One bookkeeping path
    /// for all of them (Q4).
    @MainActor
    func commitEngineItemChange(
        trackID: String,
        via kind: PlaybackEngineAdvanceKind,
        engine: PlaybackEngineKind
    ) {
        var index: Int?
        var newTrack: Track?
        switch kind {
        case .gapless:
            // A manual skip or an interruption owns the transition; it loads the right item.
            guard !shouldSuppressAutomaticAdvanceDuringHandoff else {
                EnsembleLogger.playback("GAPLESS_ADVANCE: ignored for trackId \(trackID) (handoff active)")
                return
            }
            index = Self.queueIndexForAdvance(
                matching: trackID,
                in: queue,
                after: currentQueueIndex,
                repeatCurrent: repeatMode == .one
            )
            if index == currentQueueIndex, repeatMode != .one { return }
        case .crossfade:
            index = Self.smartMixPromotionQueueIndex(
                matching: trackID,
                currentTrackIdentity: currentTrack?.playbackIdentity,
                in: queue,
                after: currentQueueIndex
            )
            if index == currentQueueIndex { return }
        case .engineOwned:
            guard currentTrack?.playbackIdentity != trackID else { return }
            index = Self.queueIndexForAdvance(matching: trackID, in: queue, after: currentQueueIndex)
            if index == currentQueueIndex { return }
        case let .station(track):
            guard isAppleMusicStationActive else { return }
            if queue.indices.contains(currentQueueIndex),
               queue[currentQueueIndex].source == .autoplay,
               currentTrack?.playbackIdentity == track.playbackIdentity {
                currentTrack = track
                updateNowPlayingInfo()
                return
            }
            // A station Previous returns to an item already in the queue (D5).
            index = Self.futureQueueIndex(matching: trackID, in: queue, after: currentQueueIndex)
                ?? queue.firstIndex { $0.track.playbackIdentity == trackID }
            if index == nil {
                queue.append(makeQueueItem(track: track, source: .autoplay))
                index = queue.count - 1
                queueController.markAutoGeneratedTrack(id: trackID)
            }
            newTrack = track
        }
        guard let index, queue.indices.contains(index) else {
            EnsembleLogger.debug("[EngineEvent] item change to \(trackID) not found in queue")
            return
        }

        EnsembleLogger.playback(
            "ITEM_CHANGED: '\(currentTrack?.title ?? "nil")' (idx \(currentQueueIndex))"
                + " → '\(queue[index].track.title)' (idx \(index)) via \(kind)"
        )
        if queue.indices.contains(currentQueueIndex) {
            recordToHistory(queue[currentQueueIndex])
        }
        failureSkipItemID = nil
        currentQueueIndex = index
        currentTrack = newTrack ?? queue[index].track
        let position = kind == .crossfade ? (audioEngine?.currentTime() ?? 0) : 0
        resetForNewItem(at: position, isFullyBuffered: engine == .native)
        noteReducedQuality(trackID: currentTrack?.playbackIdentity)
        if playbackState != .playing {
            playbackState = .playing
        }
        updateEndTransitionLease(shouldHold: false)
        if kind != .crossfade { applyPendingShuffleReorder() }
        updateNowPlayingInfo()
        savePlaybackState()
        if engine == .native {
            Task { await prefetchNextItem() }
        }
        if !isAppleMusicStationActive {
            Task { await checkAndRefreshAutoplayQueue() }
        }
    }

    /// Per-item state that every new item resets, whichever engine plays it (Q4, D3).
    @MainActor
    func resetForNewItem(at position: TimeInterval, isFullyBuffered: Bool) {
        trackStartWallTime = CACurrentMediaTime()
        updatePlaybackTimes(rawTime: position)
        if isFullyBuffered { bufferedProgress = 1.0 }
        waveformHeights = []
        reportingController.resetForTrack()
        guard let track = currentTrack else { return }
        generateWaveform(for: track.playbackIdentity)
    }

    /// An item finished with nothing scheduled after it.
    @MainActor
    func handleEngineEnded(session: PlaybackSessionID) {
        #if os(iOS)
            endTransitionLeaseGeneration = nil
        #endif
        failureSkipItemID = nil
        let generation = session.rawValue
        beginTrackTransitionBackgroundTask(for: generation)
        Task { @MainActor [self] in
            defer { self.endTrackTransitionBackgroundTask(for: generation) }
            guard session == self.activeEngineSession else { return }
            await self.handleQueueExhausted()
        }
    }

    @MainActor
    func handleEngineFailure(_ error: Error, session: PlaybackSessionID) {
        if audioEngine?.isStreamingSourceActive == true, playbackState == .paused {
            handlePausedStreamFailure(error)
            return
        }
        if audioEngine?.isStreamingSourceActive == true,
           playbackState == .playing || playbackState == .buffering || playbackState == .loading {
            recoverCurrentStream(after: error)
            return
        }
        EnsembleLogger.playback("ENGINE: error -- \(error.localizedDescription)")
        guard playbackState == .playing || playbackState == .loading,
              stallRecoveryTask == nil, let binding = currentRetryBinding else { return }
        scheduleItemFailure(error, binding: binding)
    }

    /// A stream that fails while paused is refreshed by Play, never started by the failure. A damaged or
    /// unstreamable original is marked first, so that reload is the forced transcode.
    @MainActor
    func handlePausedStreamFailure(_ error: Error) {
        EnsembleLogger.playback("ENGINE: paused stream failed -- refreshing on Play (\(error.localizedDescription))")
        if let track = currentTrack {
            _ = transportCoordinator.fallBackToTranscode(after: error, trackId: track.playbackIdentity)
        }
        pausedStreamNeedsRefresh = true
    }

    enum ItemFailureResponse: Equatable {
        case skipToNext
        case halt
    }

    /// G11 and G12: a failed item is skipped once while the intent is to play.
    /// If the item reached by that skip fails too, or the intent was to stay
    /// paused, playback halts on the error and offers Retry. No counter.
    nonisolated static func itemFailureResponse(intendsToPlay: Bool, reachedBySkippingFailure: Bool) -> ItemFailureResponse {
        intendsToPlay && !reachedBySkippingFailure ? .skipToNext : .halt
    }

    @MainActor
    var currentQueueItemID: String? {
        queue.indices.contains(currentQueueIndex) ? queue[currentQueueIndex].id : nil
    }

    @MainActor
    func applyPendingSeek() {
        guard let pending = pendingSeek else { return }
        pendingSeek = nil
        guard pending.itemID == currentQueueItemID else { return }
        seek(to: pending.time)
    }

    @MainActor
    func clearItemFailureMarkers() {
        failureSkipItemID = nil
        tlsRefreshedItemID = nil
        healthRetriedItemID = nil
    }

    /// An item produced audio. The item reached by a failure skip keeps its mark, so its own
    /// later failure halts (G11). A health retry stays used until it makes the progress that
    /// resets stream recovery.
    @MainActor
    func noteItemStarted() {
        tlsRefreshedItemID = nil
        if let itemID = healthRetriedItemID, streamRecovery == nil {
            streamRecovery = StreamRecovery(itemID: itemID, startedAt: streamRecoveryClock(), fromTime: currentTime)
        }
    }

    /// The failure-skip mark and the health retry last while their item stays current,
    /// compared by item ID. Runs when the current track is set and after a queue mutation
    /// (not from the index setter: a queue and index are written back separately).
    @MainActor
    func reconcileItemFailureMarkers() {
        if failureSkipItemID != currentQueueItemID { failureSkipItemID = nil }
        if healthRetriedItemID != currentQueueItemID { healthRetriedItemID = nil }
    }

    /// The one path for an item that could not play, whichever engine or stage failed. It acts
    /// only while `binding`'s session and item are current: a newer item, Pause, or Stop wins.
    @MainActor
    func handleItemFailure(_ message: String, binding: RetryBinding, cause: Error?) async {
        endTrackTransitionBackgroundTask(for: binding.generation)
        guard binding == currentRetryBinding else {
            EnsembleLogger.playback("ITEM_FAILED: superseded by a newer item or session (\(message))")
            return
        }
        audioEngine?.pause()

        let response = Self.itemFailureResponse(
            intendsToPlay: playbackPreparationShouldStart,
            reachedBySkippingFailure: failureSkipItemID != nil && failureSkipItemID == currentQueueItemID
        )
        if response == .skipToNext, case let .item(index, _) = queueAdvance(.next) {
            EnsembleLogger.playback(
                "ITEM_FAILED: '\(currentTrack?.title ?? "nil")' (\(message)) — skipping to idx \(index)"
            )
            showSkipToast(trackTitle: currentTrack?.title, message: message)
            failureSkipItemID = queue[index].id
            tlsRefreshedItemID = nil
            await performQueueAdvance(.item(index: index, wrapped: false), caller: "itemFailed-skip")
            return
        }

        EnsembleLogger.playback("ITEM_FAILED: '\(currentTrack?.title ?? "nil")' (\(message)) — halting")
        let waitsForServer = healthRetriedItemID != currentQueueItemID
            && cause.map(PlaybackSessionStateMachine.isServerUnreachable) == true
        clearItemFailureMarkers()
        playbackState = .failed(message)
        haltWaitsForServer = waitsForServer
        updateNowPlayingInfo()
    }

    #if DEBUG
        /// For the automation probe: the current track's fallback status, whether the item was reached
        /// by skipping a failed one, and the toast on screen.
        public var automationFallbackStatus: String {
            currentTrack.map { transportCoordinator.fallbackStatus(trackId: $0.playbackIdentity) } ?? ""
        }
        public var automationReachedBySkippingFailure: Bool {
            failureSkipItemID != nil && failureSkipItemID == currentQueueItemID
        }
        /// `stream` while the track plays from a progressive download, `file` once from a complete file.
        public var automationPlaybackSource: String { audioEngine?.isStreamingSourceActive == true ? "stream" : "file" }
        public var automationToastTitle: String? { toastCenter?.currentToast?.title }
    #endif

    /// Tells the user, quietly and once per track, that a track whose original cannot be played as it is
    /// plays as a transcode.
    @MainActor
    func noteReducedQuality(trackID: String?) {
        guard let trackID, transportCoordinator.hasFallenBackToTranscode(trackId: trackID),
              reducedQualityNotifiedTrackIDs.insert(trackID).inserted else { return }
        toastCenter?.show(ToastPayload(
            style: .info,
            iconSystemName: "exclamationmark.circle",
            title: "Playing at reduced quality",
            message: "This file can't be played at its original quality.",
            duration: 4
        ))
    }

    /// Halting on an error offers Retry and stays until acted on or replaced.
    @MainActor
    func showHaltToast(_ message: String) {
        let binding = currentRetryBinding
        showFailureToast(ToastPayload(
            style: .error,
            iconSystemName: "exclamationmark.triangle",
            title: "Playback stopped",
            message: message,
            action: ToastAction(title: "Retry") { [weak self] in
                Task { @MainActor in await self?.retryHaltedItem(binding) }
            },
            isPersistent: true
        ))
    }

    /// The halt toast's Retry, which acts only while that item is still halted in that session.
    @MainActor
    func retryHaltedItem(_ binding: RetryBinding?) async {
        guard case .failed = playbackState, let binding, currentRetryBinding == binding else { return }
        clearItemFailureMarkers()
        await retryCurrentTrack(forceConnectionRefresh: true, reason: "manual", binding: binding)
    }

    @MainActor
    func showSkipToast(trackTitle: String?, message: String) {
        showFailureToast(ToastPayload(
            style: .warning,
            iconSystemName: "exclamationmark.triangle",
            title: "Skipped \(trackTitle ?? "track")",
            message: message
        ))
    }

    @MainActor
    func dismissFailureToast() {
        guard let id = failureToastID else { return }
        failureToastID = nil
        toastCenter?.dismiss(id: id)
    }

    @MainActor
    private func showFailureToast(_ toast: ToastPayload) {
        dismissFailureToast()
        guard let toastCenter else { return }
        failureToastID = toast.id
        // Playback errors are timely; another toast must not hold them back.
        toastCenter.showNow(toast)
    }

    /// Begins a background task to keep the app alive during track transitions.
    /// Without this, iOS may suspend the app between tracks (when no audio is
    /// actively playing), preventing the next track from loading and starting.
    func beginTrackTransitionBackgroundTask(for generation: UInt64) {
        #if os(iOS)
            if endTransitionLeaseGeneration != generation {
                endTransitionLeaseGeneration = nil
            }
            guard trackTransitionBackgroundTaskOwnership.begin(for: generation) else { return }
            let identifier = UIApplication.shared.beginBackgroundTask(
                withName: "TrackTransition"
            ) { [weak self] in
                self?.expireTrackTransitionBackgroundTask()
            }
            guard identifier != .invalid else {
                _ = trackTransitionBackgroundTaskOwnership.end(for: generation)
                EnsembleLogger.error(
                    "Background task denied for track transition"
                        + " appState=\(UIApplication.shared.applicationState.rawValue)"
                        + " remaining=\(UIApplication.shared.backgroundTimeRemaining)"
                )
                return
            }
            trackTransitionBackgroundTask = identifier
            EnsembleLogger.debug("🔒 Background task started for track transition")
        #endif
    }

    /// Holds a finite task only while playback is close enough to an
    /// unscheduled provider boundary to need one.
    func updateEndTransitionLease(shouldHold: Bool) {
        #if os(iOS)
            guard shouldHold else {
                releaseEndTransitionLease()
                return
            }

            let generation = sessionGeneration
            if let leaseGeneration = endTransitionLeaseGeneration {
                guard leaseGeneration != generation else { return }
                releaseEndTransitionLease()
            }
            guard trackTransitionBackgroundTaskOwnership.generation == nil else { return }
            endTransitionLeaseGeneration = generation
            beginTrackTransitionBackgroundTask(for: generation)
        #endif
    }

    func releaseEndTransitionLease() {
        #if os(iOS)
            guard let generation = endTransitionLeaseGeneration else { return }
            endTransitionLeaseGeneration = nil
            endTrackTransitionBackgroundTask(for: generation)
        #endif
    }

    /// Ends the background task only for the request that currently owns it.
    func endTrackTransitionBackgroundTask(for generation: UInt64) {
        #if os(iOS)
            if endTransitionLeaseGeneration == generation {
                endTransitionLeaseGeneration = nil
            }
            guard trackTransitionBackgroundTaskOwnership.end(for: generation) else { return }
            endTrackTransitionBackgroundTaskToken()
        #endif
    }

    /// Ends whichever transition owns the task during stop, pause, or expiration.
    func endTrackTransitionBackgroundTask() {
        #if os(iOS)
            endTransitionLeaseGeneration = nil
            guard trackTransitionBackgroundTaskOwnership.forceEnd() else { return }
            endTrackTransitionBackgroundTaskToken()
        #endif
    }

    /// Prevents an expired near-end lease from immediately chaining another
    /// UIKit task for the same playback generation.
    func expireTrackTransitionBackgroundTask() {
        #if os(iOS)
            let endGeneration = endTransitionLeaseGeneration
            endTrackTransitionBackgroundTask()
            endTransitionLeaseGeneration = endGeneration
        #endif
    }

    func endTrackTransitionBackgroundTaskToken() {
        #if os(iOS)
            guard trackTransitionBackgroundTask != .invalid else { return }
            EnsembleLogger.debug("🔓 Background task ended for track transition")
            UIApplication.shared.endBackgroundTask(trackTransitionBackgroundTask)
            trackTransitionBackgroundTask = .invalid
        #endif
    }

    func resetHandoffForUserPlaybackIntent() {
        releaseExternalPreview()
        startupCoordinator.recordMutation()
        _ = handoffCoordinator.handle(.explicitPlaybackStart, playbackState: playbackState)
    }

    public func play(track: Track, context: PlaybackStartContext) async {
        var resolvedContext = context.reference == nil
            ? PlaybackStartContext(
                origin: context.origin,
                source: .track,
                reference: Self.systemMediaReference(for: track, kind: .track),
                playlistOrigins: context.playlistOrigins
            )
            : context
        resolvedContext.queueItemIDs = context.queueItemIDs
        resolvedContext.request = context.request
        await play(tracks: [track], startingAt: 0, context: resolvedContext)
    }

    public func play(tracks: [Track], startingAt index: Int) async {
        await play(tracks: tracks, startingAt: index, context: .userInitiated)
    }

    @MainActor
    public func play(tracks: [Track], startingAt index: Int, context: PlaybackStartContext) async {
        guard !tracks.isEmpty, tracks.indices.contains(index), isCurrentPlaybackRequest(context) else { return }
        endScanning()
        if context.request == nil { beginPlaybackRequest() }
        listeningRecorder?.context = ListeningRecorder.Context(context)
        playbackPreparationCount += 1
        updateNetworkWorkPressure()
        defer {
            playbackPreparationCount -= 1
            updateNetworkWorkPressure()
        }

        let startedAt = Date()
        let markedAudioCritical = await beginAudioCriticalInteractionIfNeeded(for: context)
        defer {
            if markedAudioCritical {
                scheduleAudioCriticalInteractionEnd()
            }
        }
        guard isCurrentPlaybackRequest(context) else { return }
        UserJourneyLogger.log(
            context: "playback",
            event: "startRequested",
            details: [
                "mode": "play",
                "origin": context.origin.rawValue,
                "source": context.source.rawValue,
                "count": "\(tracks.count)",
                "startIndex": "\(index)"
            ]
        )

        resetHandoffForUserPlaybackIntent()

        // Queue injection resets instrumental mode (sync both UI flag and engine state)
        if isInstrumentalModeActive {
            setInstrumentalMode(false)
        }

        let resolvedQueue = await resolvePlayableQueue(tracks: tracks, preferredStartIndex: index)
        guard isCurrentPlaybackRequest(context) else { return }
        guard let playableQueue = resolvedQueue else {
            // Stop any currently playing audio before showing error state
            await stop()
            queue = makeQueueItems(
                tracks: tracks, source: .continuePlaying, playlistOrigins: context.playlistOrigins, ids: context.queueItemIDs
            )
            originalQueue = queue
            currentQueueIndex = index
            currentTrack = tracks[index]
            let isDeviceOffline = await MainActor.run {
                !networkMonitor.networkState.isConnected || syncCoordinator.isOffline
            }
            let isCellularStreamingDisabled = await MainActor.run {
                !isDeviceOffline && !isPlexStreamingAllowedOnCurrentNetwork()
            }
            playbackState = .failed(Self.noPlayableTracksMessage(
                isDeviceOffline: isDeviceOffline,
                isCellularStreamingDisabled: isCellularStreamingDisabled
            ))
            haltWaitsForServer = !isCellularStreamingDisabled
            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1_000)
            UserJourneyLogger.log(
                context: "playback",
                event: "startFailed",
                details: [
                    "mode": "play",
                    "origin": context.origin.rawValue,
                    "source": context.source.rawValue,
                    "elapsedMs": "\(elapsedMs)",
                    "reason": "noPlayableTracks",
                    "offline": "\(isDeviceOffline)"
                ]
            )
            return
        }
        let queueTracks = playableQueue.tracks

        // Disable shuffle on regular play
        if isShuffleEnabled {
            isShuffleEnabled = false
            UserDefaults.standard.set(false, forKey: PlaybackPreferenceKey.shuffleEnabled)
        }

        if playableQueue.skippedCount > 0 {
            EnsembleLogger.debug(
                "🎵 Offline queue filter applied: requested=\(tracks.count), playable=\(queueTracks.count), skipped=\(playableQueue.skippedCount)"
            )
        }

        queue = makeQueueItems(
            tracks: queueTracks, source: .continuePlaying, playlistOrigins: context.playlistOrigins,
            ids: context.queueItemIDs, inputIndices: playableQueue.inputIndices
        )
        originalQueue = queue
        hasPendingShuffleReorder = false
        currentQueueIndex = playableQueue.startIndex
        setQueueProtection(false, reason: "play")

        // Clear history for fresh session, but preserve cached player items
        // for tracks that appear in the new queue (e.g. tapping the next track
        // from AlbumDetailView shouldn't discard its prefetched player item).
        playbackHistory.removeAll()
        queueController.clearAutoGeneratedTrackIds()
        let newTrackIds = Set(queueTracks.map(\.playbackIdentity))
        await MainActor.run { evictPlayerItemsNotIn(newTrackIds) }

        await playCurrentQueueItem(caller: "play(tracks:)")
        let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1_000)
        UserJourneyLogger.log(
            context: "playback",
            event: "startPrepared",
            details: [
                "mode": "play",
                "origin": context.origin.rawValue,
                "source": context.source.rawValue,
                "elapsedMs": "\(elapsedMs)",
                "queueCount": "\(queueTracks.count)",
                "startIndex": "\(playableQueue.startIndex)"
            ]
        )
        savePlaybackState()
        await donatePlaybackStartIfNeeded(
            context: context,
            fallbackTrack: queueTracks[playableQueue.startIndex],
            shuffle: false
        )

        schedulePostPlaybackAutoplayRefresh()
    }

    func beginAudioCriticalInteractionIfNeeded(for context: PlaybackStartContext) async -> Bool {
        guard Self.shouldMarkAudioCritical(for: context),
              let foregroundWorkScheduler else {
            return false
        }

        await foregroundWorkScheduler.beginInteraction(.audioCritical)
        return true
    }

    func scheduleAudioCriticalInteractionEnd() {
        guard let foregroundWorkScheduler else { return }
        audioCriticalInteractionEndTask?.cancel()
        audioCriticalInteractionEndTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.audioCriticalInteractionHoldNs)
            guard !Task.isCancelled else { return }
            foregroundWorkScheduler.endInteraction(.audioCritical)
            self?.audioCriticalInteractionEndTask = nil
        }
    }

    nonisolated static func shouldMarkAudioCritical(for context: PlaybackStartContext) -> Bool {
        switch context.origin {
        case .appUI, .siri, .appShortcut, .remoteCommand:
            return true
        case .autoplay, .gaplessAdvance, .queueRestoration, .backgroundRecovery:
            return false
        }
    }

    public func shufflePlay(tracks: [Track]) async {
        await shufflePlay(tracks: tracks, context: .userInitiated)
    }

    public func shufflePlay(tracks: [Track], context: PlaybackStartContext) async {
        guard !tracks.isEmpty, isCurrentPlaybackRequest(context) else { return }
        endScanning()
        if context.request == nil { beginPlaybackRequest() }
        listeningRecorder?.context = ListeningRecorder.Context(context)

        let startedAt = Date()
        let markedAudioCritical = await beginAudioCriticalInteractionIfNeeded(for: context)
        defer {
            if markedAudioCritical {
                scheduleAudioCriticalInteractionEnd()
            }
        }
        guard isCurrentPlaybackRequest(context) else { return }
        UserJourneyLogger.log(
            context: "playback",
            event: "startRequested",
            details: [
                "mode": "shuffle",
                "origin": context.origin.rawValue,
                "source": context.source.rawValue,
                "count": "\(tracks.count)",
                "startIndex": "0"
            ]
        )

        resetHandoffForUserPlaybackIntent()

        // Queue injection resets instrumental mode (sync both UI flag and engine state)
        if isInstrumentalModeActive {
            setInstrumentalMode(false)
        }

        let resolvedQueue = await resolvePlayableQueue(tracks: tracks, preferredStartIndex: 0)
        guard isCurrentPlaybackRequest(context) else { return }
        guard let playableQueue = resolvedQueue else {
            await stop()
            queue = makeQueueItems(
                tracks: tracks, source: .continuePlaying, playlistOrigins: context.playlistOrigins, ids: context.queueItemIDs
            )
            originalQueue = queue
            currentQueueIndex = 0
            currentTrack = tracks[0]
            let isDeviceOffline = await MainActor.run {
                !networkMonitor.networkState.isConnected || syncCoordinator.isOffline
            }
            let isCellularStreamingDisabled = await MainActor.run {
                !isDeviceOffline && !isPlexStreamingAllowedOnCurrentNetwork()
            }
            playbackState = .failed(Self.noPlayableTracksMessage(
                isDeviceOffline: isDeviceOffline,
                isCellularStreamingDisabled: isCellularStreamingDisabled
            ))
            haltWaitsForServer = !isCellularStreamingDisabled
            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1_000)
            UserJourneyLogger.log(
                context: "playback",
                event: "startFailed",
                details: [
                    "mode": "shuffle",
                    "origin": context.origin.rawValue,
                    "source": context.source.rawValue,
                    "elapsedMs": "\(elapsedMs)",
                    "reason": "noPlayableTracks",
                    "offline": "\(isDeviceOffline)"
                ]
            )
            return
        }

        // Enable shuffle
        if !isShuffleEnabled {
            isShuffleEnabled = true
            UserDefaults.standard.set(true, forKey: PlaybackPreferenceKey.shuffleEnabled)
        }

        if playableQueue.skippedCount > 0 {
            EnsembleLogger.debug(
                "🎵 Offline shuffle filter applied: requested=\(tracks.count), playable=\(playableQueue.tracks.count), skipped=\(playableQueue.skippedCount)"
            )
        }

        let items = makeQueueItems(
            tracks: playableQueue.tracks, source: .continuePlaying, playlistOrigins: context.playlistOrigins,
            ids: context.queueItemIDs, inputIndices: playableQueue.inputIndices
        )
        originalQueue = items
        hasPendingShuffleReorder = false

        var shuffled = items
        shuffle(&shuffled)

        queue = shuffled
        currentQueueIndex = 0
        setQueueProtection(false, reason: "shufflePlay")
        refineSmartShuffle()

        // Clear history for fresh session, preserve overlapping cache entries
        playbackHistory.removeAll()
        queueController.clearAutoGeneratedTrackIds()
        let newTrackIds = Set(playableQueue.tracks.map(\.playbackIdentity))
        await MainActor.run { evictPlayerItemsNotIn(newTrackIds) }

        await playCurrentQueueItem(caller: "shufflePlay")
        let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1_000)
        UserJourneyLogger.log(
            context: "playback",
            event: "startPrepared",
            details: [
                "mode": "shuffle",
                "origin": context.origin.rawValue,
                "source": context.source.rawValue,
                "elapsedMs": "\(elapsedMs)",
                "queueCount": "\(queue.count)",
                "startIndex": "0"
            ]
        )
        savePlaybackState()
        await donatePlaybackStartIfNeeded(
            context: context,
            fallbackTrack: queue.first?.track,
            shuffle: true
        )

        schedulePostPlaybackAutoplayRefresh()
    }

    func resolvePlayableQueue(
        tracks: [Track],
        preferredStartIndex: Int
    ) async -> (tracks: [Track], startIndex: Int, skippedCount: Int, inputIndices: [Int]?)? {
        guard !tracks.isEmpty else { return nil }
        let clampedStartIndex = min(max(preferredStartIndex, 0), tracks.count - 1)
        let (isDeviceOffline, plexStreamingAllowed) = await MainActor.run {
            (
                !networkMonitor.networkState.isConnected || syncCoordinator.isOffline,
                isPlexStreamingAllowedOnCurrentNetwork()
            )
        }
        let requiresDownloadedPlexTrack = isDeviceOffline || !plexStreamingAllowed

        // Check per-server availability for the tracks in the queue.
        // Even when the device has network, individual servers may be offline.
        let hasUnavailableTracks: Bool
        if requiresDownloadedPlexTrack {
            hasUnavailableTracks = false
        } else {
            hasUnavailableTracks = await MainActor.run {
                tracks.contains { track in
                    !isTrackPlayableNow(track, plexStreamingAllowed: plexStreamingAllowed)
                }
            }
        }

        // When all servers are available and device is online, keep queue unchanged.
        guard requiresDownloadedPlexTrack || hasUnavailableTracks else {
            return (tracks: tracks, startIndex: clampedStartIndex, skippedCount: 0, inputIndices: nil)
        }

        var playableTracks: [Track] = []
        var originalPlayableIndices: [Int] = []
        playableTracks.reserveCapacity(tracks.count)
        originalPlayableIndices.reserveCapacity(tracks.count)

        for (index, track) in tracks.enumerated() {
            if track.isAppleMusic {
                playableTracks.append(track)
                originalPlayableIndices.append(index)
            } else if requiresDownloadedPlexTrack {
                // Plex streaming is unavailable under the current network policy.
                if let offlineTrack = await resolveOfflinePlayableTrack(track) {
                    playableTracks.append(offlineTrack)
                    originalPlayableIndices.append(index)
                }
            } else if track.isDownloaded {
                // Downloaded tracks are always playable
                playableTracks.append(track)
                originalPlayableIndices.append(index)
            } else if await MainActor.run(body: {
                isTrackPlayableNow(track, plexStreamingAllowed: plexStreamingAllowed)
            }) {
                // Track's server is online — can stream
                playableTracks.append(track)
                originalPlayableIndices.append(index)
            } else if let cachedTrack = await resolveOfflinePlayableTrack(track) {
                playableTracks.append(cachedTrack)
                originalPlayableIndices.append(index)
            }
            // else: server offline and not downloaded — skip
        }

        guard !playableTracks.isEmpty else { return nil }

        let resolvedStartIndex: Int
        if let indexAtOrAfterSelection = originalPlayableIndices.firstIndex(where: { $0 >= clampedStartIndex }) {
            resolvedStartIndex = indexAtOrAfterSelection
        } else if let indexBeforeSelection = originalPlayableIndices.lastIndex(where: { $0 <= clampedStartIndex }) {
            resolvedStartIndex = indexBeforeSelection
        } else {
            resolvedStartIndex = 0
        }

        return (
            tracks: playableTracks,
            startIndex: resolvedStartIndex,
            skippedCount: tracks.count - playableTracks.count,
            inputIndices: originalPlayableIndices
        )
    }

    func resolveOfflinePlayableTrack(_ track: Track) async -> Track? {
        // track.localFilePath is resolved to a current absolute path by the model mapper.
        if let localFilePath = track.localFilePath,
           FileManager.default.fileExists(atPath: localFilePath)
        {
            return track
        }

        let quality = StreamingQuality(
            rawValue: AudioQualityPreference.storedStreamingQuality()
        ) ?? .high
        if let cachedURL = artifactCache.completedArtifact(
            trackIdentity: track.playbackIdentity,
            sourceFingerprint: PlaybackArtifactKey.sourceFingerprint(for: track),
            requestedQuality: quality.rawValue,
            requireDirect: quality == .original
        ) {
            return track.withLocalFilePath(cachedURL.path)
        }

        guard let sourceCompositeKey = track.sourceCompositeKey,
              MediaSourceIdentity.parse(sourceCompositeKey) != nil else { return nil }
        do {
            if let persistedPath = try await downloadManager.getLocalFilePath(
                forTrackRatingKey: track.id,
                sourceCompositeKey: sourceCompositeKey
            ),
                FileManager.default.fileExists(atPath: persistedPath)
            {
                if persistedPath == track.localFilePath {
                    return track
                }
                return track.withLocalFilePath(persistedPath)
            }
        } catch {
            EnsembleLogger.debug(
                "⚠️ Failed resolving offline playable track \(track.id): \(error.localizedDescription)"
            )
        }

        return nil
    }

    public func playQueueIndex(_ index: Int) async {
        guard index >= 0, index < queue.count else { return }
        beginPlaybackRequest()

        // Block playback of tracks from offline servers
        let track = queue[index].track
        let isUnavailable = await MainActor.run {
            !isTrackPlayableNow(track, plexStreamingAllowed: isPlexStreamingAllowedOnCurrentNetwork())
        }
        if isUnavailable { return }

        // Clear scheduled gapless files for the track change
        audioEngine?.clearScheduledFiles()


        // Record current track to history before jumping
        if currentQueueIndex >= 0, currentQueueIndex < queue.count {
            recordToHistory(queue[currentQueueIndex])
        }

        // When jumping forward, record all skipped tracks to history
        // This way tapping "previous" goes back to the skipped tracks, not before the jump
        if index > currentQueueIndex {
            for i in (currentQueueIndex + 1) ..< index {
                if i >= 0, i < queue.count {
                    recordToHistory(queue[i])
                }
            }
        }

        currentQueueIndex = index

        // Don't reset auto-generated tracking - preserve it when jumping within queue
        await playCurrentQueueItem(caller: "jumpToQueueIndex(\(index))")
        savePlaybackState()

        // Check queue after jumping
        await checkAndRefreshAutoplayQueue()
    }

    public func playFromHistory(at historyIndex: Int) async {
        guard historyIndex >= 0, historyIndex < playbackHistory.count else { return }
        beginPlaybackRequest()

        let historyItem = playbackHistory[historyIndex]
        let trackId = historyItem.track.playbackIdentity

        EnsembleLogger.debug("🔙 Playing from history: \(historyItem.track.title)")

        // Check if this track already exists in the queue
        if let existingIndex = queue.firstIndex(where: { $0.track.playbackIdentity == trackId }) {
            // Track exists in queue - just navigate to it
            EnsembleLogger.debug("   Found in queue at index \(existingIndex)")

            // Remove tapped item and everything after from history
            playbackHistory.removeSubrange(historyIndex...)
            currentQueueIndex = existingIndex

            await playCurrentQueueItem(caller: "playFromHistory-existing")
            savePlaybackState()
        } else {
            // Track not in queue - insert it at current position
            EnsembleLogger.debug("   Not in queue, inserting at current position")

            // Remove from history
            playbackHistory.remove(at: historyIndex)

            // Insert at current position
            let insertPosition = max(0, currentQueueIndex)
            queue.insert(historyItem, at: insertPosition)
            currentQueueIndex = insertPosition

            await playCurrentQueueItem(caller: "playFromHistory-inserted")
            savePlaybackState()
        }

        await checkAndRefreshAutoplayQueue()
    }

    public func pause() {
        releaseExternalPreview()
        Task { @MainActor [weak self] in
            self?.pauseInternally(source: .user)
        }
    }

    @MainActor
    func pauseInternally(source: PlaybackHandoffCoordinator.CommandSource) {
        endScanning()
        // Anyone else pausing (a remote command, the user) takes the queue's pause for themselves.
        if !isPausingForExternalPreview { releaseExternalPreview() }
        let outcome = handoffCoordinator.handle(
            .pauseRequested(source),
            playbackState: playbackState
        )
        applyHandoffOutcome(outcome, event: "pauseRequest(\(source.rawValue))")
    }

    public func resume() {
        releaseExternalPreview()
        Task { @MainActor [weak self] in
            self?.resumeInternally(source: .user)
        }
    }

    /// What `beginExternalPreview` found.
    public enum ExternalPreviewClaim: Equatable, Sendable {
        /// The queue was playing; it is paused under this token, which `endExternalPreview` needs to put it back.
        case granted(UUID)
        /// Nothing is playing or starting and no other preview holds the queue: the preview may play.
        case idle
        /// A track is loading, or another preview (a second reel window) holds the queue: the preview must not play.
        case refused

        public var token: UUID? { if case .granted(let token) = self { token } else { nil } }
    }

    /// Pauses the queue for audio that plays outside it (the Stats highlight reel), keeping its place. The pause is
    /// an ordinary one except that it does not top up the autoplay queue; the queue, history, Now Playing and the
    /// listening log are not touched beyond it, and the preview's own audio never goes through this service.
    /// `onReleased` runs when anything else takes the claim away (see `releaseExternalPreview`), so the preview
    /// hears of it even when the queue's published state does not change.
    @MainActor
    public func beginExternalPreview(onReleased: @escaping @MainActor () -> Void = {}) -> ExternalPreviewClaim {
        guard liveExternalPreviewToken == nil else { return .refused }
        switch playbackState {
        case .paused, .stopped, .failed: return .idle
        case .loading: return .refused
        case .playing, .buffering: break
        }
        guard let track = currentTrack else { return .idle }
        isPausingForExternalPreview = true
        pauseInternally(source: .system)
        isPausingForExternalPreview = false
        // After the pause, which may itself start a new session.
        let token = UUID()
        externalPreviewPause = (token, sessionGeneration, track.playbackIdentity, onReleased)
        return .granted(token)
    }

    /// Ends the claim `token` names. With `resume`, the queue continues only if the claim is still live, which is
    /// to say nothing has happened to the queue since: the same session and song, with no play, pause, skip, seek,
    /// Clear Queue, external resume or source removal in between (each drops the claim), and the preview's route
    /// still there. The claim decides, not the published state, which MusicKit can still show as `playing` just
    /// after the pause. A stale or foreign token does nothing. Returns whether the queue was resumed.
    @MainActor
    @discardableResult
    public func endExternalPreview(_ token: UUID, resume: Bool) -> Bool {
        guard liveExternalPreviewToken == token else { return false }
        externalPreviewPause = nil
        guard resume else { return false }
        // The audio session the queue plays under, which the preview changed.
        _ = ensureAudioSessionConfigured(mixWithOthers: currentTrack?.isAppleMusic == true)
        resumeInternally(source: .system)
        return true
    }

    /// Whether `token` is still the live claim.
    public func isExternalPreviewLive(_ token: UUID) -> Bool { liveExternalPreviewToken == token }

    /// The claim, only while it still describes the queue.
    var liveExternalPreviewToken: UUID? {
        guard let held = externalPreviewPause,
              sessionGeneration == held.generation,
              currentTrack?.playbackIdentity == held.trackIdentity else { return nil }
        // Not the published state: MusicKit can publish `playing` for a moment after the pause, and anything that
        // really started the queue again (play, skip, seek, Clear Queue) has released the claim.
        return held.token
    }

    /// Drops the preview's claim and tells its holder: someone else is now steering the queue.
    @MainActor
    func releaseExternalPreview() {
        guard let released = externalPreviewPause else { return }
        externalPreviewPause = nil
        released.onReleased()
    }

    @MainActor
    func resumeInternally(source: PlaybackHandoffCoordinator.CommandSource) {
        // Any resume, by anyone, ends the preview's claim on the pause.
        releaseExternalPreview()
        let outcome = handoffCoordinator.handle(
            .resumeRequested(source),
            playbackState: playbackState
        )
        if outcome.actions.contains(.resumePlayback(source)) { beginPlaybackRequest() }
        applyHandoffOutcome(outcome, event: "resumeRequest(\(source.rawValue))")
    }

    @MainActor
    func resumeCore() {
        guard playbackState == .paused || playbackState == .buffering else { return }

        #if os(iOS) || os(tvOS)
            if #available(iOS 18, *), currentTrack?.isAppleMusic == true {
                let shouldRebuildQueue = isPreBufferPending
                    || appleMusicPlaybackController?.activeQueueGeneration == nil
                isPreBufferPending = false
                playbackState = .buffering
                updateNowPlayingInfo()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if shouldRebuildQueue {
                        await playCurrentQueueItem(
                            seekTo: currentTime,
                            caller: "resumeAppleMusic-rebuild"
                        )
                        return
                    }
                    let generation = sessionGeneration
                    do {
                        guard ensureAudioSessionConfigured(mixWithOthers: true) else {
                            throw AppleMusicSourceError.musicKitPlaybackRequired
                        }
                        try await appleMusicPlaybackController?.resume()
                        guard generation == sessionGeneration,
                              currentTrack?.isAppleMusic == true else { return }
                        playbackState = .playing
                        updateNowPlayingInfo()
                    } catch {
                        guard generation == sessionGeneration,
                              currentTrack?.isAppleMusic == true else { return }
                        await playCurrentQueueItem(
                            seekTo: currentTime,
                            caller: "resumeAppleMusic-recovery"
                        )
                    }
                }
                return
            }
        #endif

        // Clear pre-buffer flag — user is taking action now
        isPreBufferPending = false

        // If no track is loaded in the engine (e.g., after state restoration where
        // pre-buffer hasn't completed yet), check if a pre-buffer is in progress.
        if let currentTrack, audioEngine?.currentTrackId != currentTrack.playbackIdentity {
            if let task = preBufferTask {
                // Pre-buffer is downloading — await it instead of starting a duplicate
                playbackState = .buffering
                let generation = sessionGeneration
                Task { @MainActor [weak self] in
                    await task.value
                    guard let self, generation == self.sessionGeneration,
                          self.playbackState == .buffering else { return }
                    self.preBufferTask = nil
                    if self.audioEngine?.currentTrackId == self.currentTrack?.playbackIdentity {
                        do {
                            self.audioEngine?.adoptPlaybackGeneration(self.sessionGeneration)
                            try self.audioEngine?.resume()
                            self.refreshPresentationLatencyEstimate()
                            self.playbackState = .playing
                            self.updateNowPlayingInfo()
                            Task { await self.prefetchNextItem() }
                            Task { await self.checkAndRefreshAutoplayQueue() }
                            if let track = self.currentTrack {
                                self.reportingController.reportState(
                                    track: track,
                                    state: "playing",
                                    time: self.currentTime
                                )
                            }
                        } catch {
                            EnsembleLogger.playback("ENGINE: resume after pre-buffer failed -- \(error.localizedDescription)")
                            await self.playCurrentQueueItem(seekTo: self.currentTime, caller: "resume-after-prebuffer-fail")
                        }
                    } else {
                        await self.playCurrentQueueItem(seekTo: self.currentTime, caller: "resume-after-prebuffer-fail")
                    }
                }
                return
            }

            // No pre-buffer in progress — start fresh
            Task { @MainActor in
                await playCurrentQueueItem(seekTo: currentTime, caller: "restorePlaybackState")
            }
            return
        }

        #if !os(macOS)
            // The queue's own category first: something else (the Stats reel) may have changed it while paused.
            ensureAudioSessionConfigured(mixWithOthers: false)
            // Ensure session is active before resuming
            try? AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
        #endif

        // A stale paused stream restarts at the same position instead of resuming
        // into a dead connection; a failure there follows the item-failure rule (G18).
        if pausedStreamNeedsRefresh, audioEngine?.isStreamingSourceActive == true {
            pausedStreamNeedsRefresh = false
            EnsembleLogger.playback("ENGINE: refreshing paused stream at \(String(format: "%.1f", currentTime))s")
            playbackState = .buffering
            let resumeTime = currentTime
            Task { @MainActor in
                await playCurrentQueueItem(seekTo: resumeTime, caller: "resume-refreshStream")
            }
            return
        }

        do {
            guard let audioEngine else {
                playbackState = .failed("Audio engine not initialized")
                updateNowPlayingInfo()
                endTrackTransitionBackgroundTask()
                return
            }
            audioEngine.adoptPlaybackGeneration(sessionGeneration)
            try audioEngine.resume()
            updatePlaybackTimes(rawTime: audioEngine.currentTimeSubject.value.time)
        } catch {
            EnsembleLogger.playback("ENGINE: resume failed -- \(error.localizedDescription)")
            audioEngine?.stop()
            playbackState = .failed(error.localizedDescription)
            updateNowPlayingInfo()
            endTrackTransitionBackgroundTask()
            return
        }
        endTrackTransitionBackgroundTask()
        refreshPresentationLatencyEstimate()
        playbackState = .playing
        updateNowPlayingInfo()


        // Check queue population on resume
        Task {
            await checkAndRefreshAutoplayQueue()
        }

        // Prefetch upcoming tracks for gapless playback
        Task { await prefetchNextItem() }

        // Report playing state to Plex
        if let track = currentTrack {
            reportingController.reportState(track: track, state: "playing", time: currentTime)
        }
    }

    @MainActor
    public func stop() {
        releaseExternalPreview()
        beginSession()
        cancelStreamRecovery()

        // Report stopped state to Plex before cleaning up
        if let track = currentTrack {
            reportingController.reportState(track: track, state: "stopped", time: currentTime)
        }

        // Reset instrumental mode (sync both UI flag and engine state)
        if isInstrumentalModeActive {
            setInstrumentalMode(false)
        }

        #if os(iOS) || os(tvOS)
            if #available(iOS 18, *) {
                appleMusicPlaybackController?.stop()
            }
        #endif

        // Cancel any in-flight transport work
        transportCoordinator.clear(removeDecisions: false)
        clearItemFailureMarkers()

        endTrackTransitionBackgroundTask()
        cleanup()
        cancelNowPlayingArtworkLoad(clearArtwork: true)
        currentTrack = nil
        playbackState = .stopped
        updatePlaybackTimes(rawTime: 0)
        bufferedProgress = 0
        queueExhaustedTimestamps.removeAll()
        _ = resolvedFileCache.clear()
        nowPlayingBridge.clearNowPlayingInfo()
    }

    /// Remove deleted tracks from the active queue, original queue, and history.
    /// If the currently playing track was deleted, playback is stopped first so the
    /// audio engine does not hold onto a stale local file.
    @MainActor
    public func removeDeletedTracks(_ trackIdentities: Set<String>) {
        guard !trackIdentities.isEmpty else { return }

        let currentTrackWasDeleted = currentTrack.map { trackIdentities.contains($0.playbackIdentity) } ?? false
        if currentTrackWasDeleted {
            stop()
        }

        let remaining = PlaybackQueueController.removingItems(from: queue, currentQueueIndex: currentQueueIndex) {
            trackIdentities.contains($0.track.playbackIdentity)
        }
        queue = remaining.queue
        currentQueueIndex = remaining.currentQueueIndex
        originalQueue.removeAll { trackIdentities.contains($0.track.playbackIdentity) }
        playbackHistory.removeAll { trackIdentities.contains($0.track.playbackIdentity) }

        if let currentTrack, trackIdentities.contains(currentTrack.playbackIdentity) {
            self.currentTrack = nil
        }

        commitQueueMutation(refreshAutoplay: false)
    }

    /// Retry playing the current track (useful after network errors)
    public func retryCurrentTrack() async {
        beginPlaybackRequest()
        await MainActor.run { clearItemFailureMarkers() }
        await retryCurrentTrack(forceConnectionRefresh: true, reason: "manual")
    }

    @MainActor
    @discardableResult
    public func beginScanning(_ direction: PlaybackScanDirection) -> Bool {
        guard playbackState == .playing, let currentTrack else { return false }
        #if os(iOS) || os(tvOS)
        if currentTrack.isAppleMusic {
            let started = appleMusicPlaybackController?.beginScanning(direction) ?? false
            refreshScanStatus()
            return started
        }
        #endif
        guard let audioEngine, audioEngine.currentTrackId == currentTrack.playbackIdentity,
            audioEngine.beginScanning(direction)
        else { return false }
        updatePlaybackTimes(rawTime: audioEngine.currentTimeSubject.value.time)
        updateNowPlayingInfo()
        return true
    }

    public func endScanning() {
        #if os(iOS) || os(tvOS)
        appleMusicPlaybackController?.endScanning()
        #endif
        let engineEnded = audioEngine?.endScanning() ?? false
        refreshScanStatus()
        guard engineEnded, let audioEngine else { return }
        if audioEngine.currentTrackId == currentTrack?.playbackIdentity {
            updatePlaybackTimes(rawTime: audioEngine.currentTimeSubject.value.time)
            updateNowPlayingInfo()
        }
    }

    public func seek(to time: TimeInterval) {
        guard time.isFinite else { return }
        endScanning()
        releaseExternalPreview()
        audioEngine?.cancelSmartMixTransition(continueIncoming: audioEngine?.hasPromotedSmartMixTransition == true)
        let effectiveDur = duration
        let clampedTime = effectiveDur > 0 ? max(0, min(time, effectiveDur)) : max(0, time)
        #if os(iOS) || os(tvOS)
            if #available(iOS 18, *), currentTrack?.isAppleMusic == true {
                appleMusicEngineAdapter?.noteSeek(to: clampedTime)
                appleMusicPlaybackController?.seek(to: clampedTime)
                updatePlaybackTimes(rawTime: clampedTime)
                updateNowPlayingInfo()
                savePlaybackState()
                return
            }
        #endif
        // A seek during a load applies once the item starts (G5).
        if playbackState == .loading, let itemID = currentQueueItemID {
            pendingSeek = (itemID, clampedTime)
            updatePlaybackTimes(rawTime: clampedTime)
            updateNowPlayingInfo()
            return
        }
        // Seeking to the exact end while paused finishes the item, keeping the pause (G5).
        if playbackState == .paused, effectiveDur > 0, clampedTime >= effectiveDur {
            finishCurrentItemWhilePaused()
            return
        }
        if let trackId = currentTrack?.playbackIdentity {
            PlaybackJourneyLogger.mark("seekRequested", trackId: trackId, detail: "time=\(String(format: "%.2f", clampedTime))")
        }
        do {
            try audioEngine?.seek(to: clampedTime)
            updatePlaybackTimes(rawTime: clampedTime)
            if let trackId = currentTrack?.playbackIdentity {
                PlaybackJourneyLogger.mark("seekCompleted", trackId: trackId, detail: "time=\(String(format: "%.2f", clampedTime))")
            }
            updateNowPlayingInfo()
            savePlaybackState()
        } catch {
            if (error as? AudioPlaybackEngineError) == .streamingSeekUnavailable {
                EnsembleLogger.playback("ENGINE: seek requires stream restart at \(String(format: "%.2f", clampedTime))s")
                let shouldStartPlayback = playbackState == .loading
                    ? playbackPreparationShouldStart : playbackState != .paused
                let generation = sessionGeneration
                Task { @MainActor [weak self] in
                    guard let self, generation == self.sessionGeneration else { return }
                    await self.playCurrentQueueItem(
                        forcingFreshItem: false,
                        seekTo: clampedTime,
                        shouldStartPlayback: shouldStartPlayback,
                        caller: "seek(stream-restart)"
                    )
                }
                return
            }
            EnsembleLogger.playback("ENGINE: seek failed -- \(error.localizedDescription)")
        }
    }

    /// The end-of-track rule, applied without starting playback.
    @MainActor
    func finishCurrentItemWhilePaused() {
        failureSkipItemID = nil
        switch queueAdvance(.naturalEnd) {
        case .repeatCurrent:
            selectQueueItemWhilePaused(at: currentQueueIndex, caller: "seekToEnd-repeatOne")
        case let .item(index, _):
            recordCurrentAndSkippedTracksBeforeJump(to: index)
            selectQueueItemWhilePaused(at: index, caller: "seekToEnd")
        case .continuation, .endOfQueue, .unavailable:
            settleAtEndOfQueue(caller: "seekToEnd")
        }
    }
}
