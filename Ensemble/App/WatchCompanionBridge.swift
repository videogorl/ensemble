#if os(iOS)
import AsyncAlgorithms
import Combine
import EnsembleCore
import EnsembleDomain
import EnsembleSiriShared
import EnsembleSupport
import Foundation
import MediaPlayer
import UIKit
import WatchConnectivity

@MainActor
final class WatchCompanionBridge: NSObject, WCSessionDelegate {
    static let shared = WatchCompanionBridge()

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var deps: DependencyContainer?
    private var cancellables = Set<AnyCancellable>()
    private var subscriptions: [StreamSubscription] = []
    private var lastPublishedSnapshot: WatchCompanionSessionSnapshot?
    private var hasActivatedSession = false
    private var cachedArtwork: (trackID: String, source: MPMediaItemArtwork, data: Data)?
    private var artworkEncoding: (trackID: String, source: MPMediaItemArtwork, task: Task<Void, Never>)?
    private let queueArtworkCache = NSCache<NSString, NSData>()

    private override init() {
        super.init()
        queueArtworkCache.countLimit = 100
    }

    func configure(dependencies: DependencyContainer) {
        guard WCSession.isSupported() else {
            AppLogger.debug("WATCH: WCSession is not supported on this device")
            return
        }

        if deps == nil {
            deps = dependencies
            bindPlayback(dependencies.playbackService)
        }

        let session = WCSession.default
        if session.delegate !== self {
            session.delegate = self
        }

        if !hasActivatedSession {
            session.activate()
            hasActivatedSession = true
        }

        publishSnapshot()
    }

    func refresh() {
        guard WCSession.isSupported() else { return }
        publishSnapshot()
    }

    private func bindPlayback(_ playbackService: PlaybackService) {
        // The watch mirrors the current item, state, queue, and modes.
        let playbackChanged = playbackService.snapshots()
            .removeDuplicates { old, new in
                old.currentTrack == new.currentTrack
                    && old.playbackState == new.playbackState
                    && old.queue == new.queue
                    && old.currentQueueIndex == new.currentQueueIndex
                    && old.isShuffleEnabled == new.isShuffleEnabled
                    && old.repeatMode == new.repeatMode
            }

        subscriptions.append(playbackChanged.debounce(for: .milliseconds(100)).observe(self) { bridge, _ in
            bridge.publishSnapshot()
        })

        playbackService.currentTimePublisher
            .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                // Position-only ticks matter just while the watch app is on screen; any other
                // change publishes separately and reachability changes refresh the position.
                guard WCSession.default.isReachable else { return }
                self?.publishSnapshot(includeArtwork: false)
            }
            .store(in: &cancellables)
    }

    private func publishSnapshot(includeArtwork: Bool = true) {
        guard WCSession.isSupported(),
              WCSession.default.activationState == .activated,
              WCSession.default.isPaired,
            WCSession.default.isWatchAppInstalled
        else { return }

        if let lastPublishedSnapshot,
            makeSnapshot(includeArtwork: includeArtwork, updatedAt: lastPublishedSnapshot.updatedAt)
                == lastPublishedSnapshot
        {
            return
        }
        guard let snapshot = makeSnapshot(includeArtwork: includeArtwork) else { return }

        do {
            let payload = try encoder.encode(snapshot)
            try WCSession.default.updateApplicationContext([WatchCompanionPayloadKey.snapshot: payload])
            lastPublishedSnapshot = snapshot
        } catch {
            AppLogger.debug("WATCH: Failed to publish watch snapshot: \(error.localizedDescription)")
        }
    }

    private func makeSnapshot(includeArtwork: Bool = true, updatedAt: Date = Date()) -> WatchCompanionSessionSnapshot? {
        guard let playbackService = deps?.playbackService else { return nil }

        let track = playbackService.currentTrack.map {
            WatchCompanionTrackSnapshot(
                id: $0.id,
                sourceKey: $0.sourceCompositeKey,
                title: $0.title,
                artistName: $0.artistName,
                albumTitle: $0.albumName,
                artworkData: includeArtwork ? currentArtworkData(for: $0) : nil,
                albumID: $0.albumRatingKey,
                artistID: $0.artistRatingKey,
                trackNumber: $0.trackNumber,
                discNumber: $0.discNumber,
                duration: $0.duration,
                isFavorite: $0.isFavorite
            )
        }

        let playbackState: WatchCompanionPlaybackState
        let playbackError: String?
        switch playbackService.playbackState {
        case .stopped:
            playbackState = .stopped
            playbackError = nil
        case .loading:
            playbackState = .loading
            playbackError = nil
        case .buffering:
            playbackState = .buffering
            playbackError = nil
        case .playing:
            playbackState = .playing
            playbackError = nil
        case .paused:
            playbackState = .paused
            playbackError = nil
        case .failed(let message):
            playbackState = .failed
            playbackError = message
        }

        return WatchCompanionSessionSnapshot(
            currentTrack: track,
            playbackState: playbackState,
            playbackError: playbackError,
            currentTime: playbackService.currentTimeValue,
            duration: playbackService.duration,
            currentQueueIndex: playbackService.currentQueueIndex,
            queueCount: playbackService.queue.count,
            isShuffleEnabled: playbackService.isShuffleEnabled,
            repeatMode: WatchCompanionRepeatMode(rawValue: playbackService.repeatMode.rawValue) ?? .off,
            updatedAt: updatedAt,
            queueRevision: currentQueueRevision(for: playbackService),
            isAutoplayEnabled: playbackService.isAutoplayEnabled,
            enabledSourceKeys: deps?.accountManager.sourceConfigurationSnapshot.enabledSourceKeys.sorted(),
            isQueueProtected: playbackService.shouldConfirmQueueReplacement(),
            supportsCollections: true
        )
    }

    private func currentQueueRevision(for playbackService: PlaybackService) -> Int {
        playbackService.queueStateRevision
    }

    private func makeQueueSnapshot(
        for playbackService: PlaybackService,
        includeArtwork: Bool = false
    ) async -> WatchCompanionQueueSnapshot {
        let currentIndex = playbackService.currentQueueIndex
        let revision = currentQueueRevision(for: playbackService)
        let upcomingStart = max(0, currentIndex + 1)
        let totalUpcomingCount = max(0, playbackService.queue.count - upcomingStart)
        let snapshotStart = currentIndex >= 0 ? currentIndex : upcomingStart
        let visibleItems = Array(
            playbackService.queue
                .dropFirst(snapshotStart)
                .prefix(EnsembleQueuePolicy.displayLimit + (currentIndex >= 0 ? 1 : 0))
        )
        var items: [WatchCompanionQueueItemSnapshot] = []
        items.reserveCapacity(visibleItems.count)
        for item in visibleItems {
            let artworkData = includeArtwork
                ? await self.queueArtworkData(for: item.track)
                : currentArtworkData(for: item.track)
            items.append(WatchCompanionQueueItemSnapshot(
                id: item.id,
                sourceKey: item.track.sourceCompositeKey,
                playlistItemID: item.track.playbackIdentity,
                source: item.source.rawValue,
                title: item.track.title,
                artistName: item.track.artistName,
                albumTitle: item.track.albumName,
                artworkData: artworkData
            ))
        }
        return WatchCompanionQueueSnapshot(
            items: items,
            currentQueueIndex: currentIndex >= 0 ? 0 : -1,
            revision: revision,
            totalUpcomingCount: totalUpcomingCount
        )
    }

    private func queueArtworkData(for track: Track) async -> Data? {
        let cacheKey = Self.artworkTrackID(for: track) as NSString
        if let cached = queueArtworkCache.object(forKey: cacheKey) { return cached as Data }
        if let currentArtwork = currentArtworkData(for: track) {
            queueArtworkCache.setObject(currentArtwork as NSData, forKey: cacheKey)
            return currentArtwork
        }
        guard let artworkLoader = deps?.artworkLoader,
              let artworkURL = await artworkLoader.resolvedImage(for: ArtworkRequest(
                  track: track,
                  tier: .thumbnail,
                  priority: .normal
              ))?.url else { return nil }

        let data: Data?
        if artworkURL.isFileURL {
            data = try? Data(contentsOf: artworkURL)
        } else {
            data = try? await URLSession.shared.data(from: artworkURL).0
        }
        guard let data, data.count <= 40_000 else { return nil }
        queueArtworkCache.setObject(data as NSData, forKey: cacheKey)
        return data
    }

    private static func artworkTrackID(for track: Track) -> String {
        SystemMediaReference.sourceScopedIdentifier(
            kind: .track, id: track.id, sourceCompositeKey: track.sourceCompositeKey)
    }

    private func currentArtworkData(for track: Track) -> Data? {
        let trackID = Self.artworkTrackID(for: track)
        guard let info = MPNowPlayingInfoCenter.default().nowPlayingInfo,
            info[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String == trackID,
              let artwork = info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork else {
            return nil
        }
        if let cachedArtwork,
           cachedArtwork.trackID == trackID,
           cachedArtwork.source === artwork {
            return cachedArtwork.data
        }
        if artworkEncoding?.trackID == trackID,
           artworkEncoding?.source === artwork {
            return nil
        }

        let size = CGSize(width: 96, height: 96)
        guard let image = artwork.image(at: size) else { return nil }

        artworkEncoding?.task.cancel()
        let sendableImage = SendableWatchArtworkImage(image)
        let task = Task { [weak self] in
            let data = await Task.detached(priority: .utility) {
                guard !Task.isCancelled,
                      let data = sendableImage.value.jpegData(compressionQuality: 0.3),
                      data.count <= 40_000 else { return nil as Data? }
                return data
            }.value

            guard !Task.isCancelled,
                  let self,
                  self.artworkEncoding?.trackID == trackID,
                  self.artworkEncoding?.source === artwork else { return }
            self.artworkEncoding = nil
            guard let data else { return }
            self.cachedArtwork = (trackID, artwork, data)
            self.publishSnapshot()
        }
        artworkEncoding = (trackID, artwork, task)
        return nil
    }

    private func handle(_ command: WatchCompanionCommand) async -> WatchCompanionCommandResponse {
        guard let playbackService = deps?.playbackService else {
            return WatchCompanionCommandResponse(
                commandID: command.id,
                accepted: false,
                errorMessage: "Playback is not ready."
            )
        }

        switch command.kind {
        case .togglePlayPause:
            switch playbackService.playbackState {
            case .playing:
                playbackService.pause()
            case .failed:
                await playbackService.retryCurrentTrack()
            default:
                playbackService.resume()
            }

        case .next:
            playbackService.next()

        case .previous:
            playbackService.previous()

        case .seek:
            guard let time = command.time else {
                return WatchCompanionCommandResponse(
                    commandID: command.id,
                    accepted: false,
                    errorMessage: "Missing seek time."
                )
            }
            playbackService.seek(to: time)

        case .play, .shuffle, .radio, .playNext, .playLast:
            guard command.collection != nil || command.tracks?.isEmpty == false else {
                return rejected(command, message: "Missing tracks.")
            }
            guard sourceKeysAreEnabled(requestedSourceKeys(of: command)) else {
                return rejected(command, message: "This source is not enabled on iPhone.")
            }
            if command.kind == .play || command.kind == .shuffle || command.kind == .radio {
                let revision = currentQueueRevision(for: playbackService)
                if !EnsembleCompanionQueuePolicy.acceptsReplacement(
                    commandRevision: command.queueRevision,
                    currentRevision: revision,
                    isProtected: playbackService.shouldConfirmQueueReplacement(),
                    isConfirmed: command.booleanValue == true
                ) {
                    return WatchCompanionCommandResponse(
                        commandID: command.id,
                        accepted: false,
                        errorMessage: "The iPhone queue changed. Review it before replacing.",
                        snapshot: makeSnapshot(),
                        queue: await makeQueueSnapshot(for: playbackService)
                    )
                }
            }
            guard let (tracks, playlistOrigins) = await requestedPlayback(for: command),
                  let startIndex = startIndex(for: command, in: tracks) else {
                return needsTracks(command)
            }
            let context = PlaybackStartContext(playlistOrigins: playlistOrigins)
            switch command.kind {
            case .play:
                await playbackService.play(tracks: tracks, startingAt: startIndex, context: context)
            case .shuffle:
                await playbackService.shufflePlay(tracks: tracks, context: context)
            case .radio:
                await playbackService.enableRadio(tracks: tracks)
            case .playNext:
                playbackService.playNext(tracks, playlistOrigins: playlistOrigins)
            case .playLast:
                playbackService.playLast(tracks, playlistOrigins: playlistOrigins)
            default:
                break
            }

        case .toggleShuffle:
            if let isEnabled = command.booleanValue {
                playbackService.setShuffleEnabled(isEnabled)
            } else {
                playbackService.toggleShuffle()
            }

        case .cycleRepeatMode:
            if let repeatMode = command.repeatMode,
               let mode = RepeatMode(rawValue: repeatMode.rawValue) {
                playbackService.setRepeatMode(mode)
            } else {
                playbackService.cycleRepeatMode()
            }

        case .requestQueue:
            break

        case .requestQueueArtwork:
            break

        case .playQueueItem:
            guard let itemID = command.itemID else {
                return WatchCompanionCommandResponse(
                    commandID: command.id,
                    accepted: false,
                    errorMessage: "Missing queue item."
                )
            }
            let index = EnsembleCompanionQueuePolicy.matchingIndex(
                itemID: itemID,
                sourceKey: command.itemSourceKey,
                stableItemID: command.itemPlaylistItemID,
                in: playbackService.queue.map {
                    EnsembleCompanionQueueIdentity(
                        id: $0.id,
                        sourceKey: $0.track.sourceCompositeKey,
                        playlistItemID: $0.track.playbackIdentity
                    )
                }
            )
            guard let index else {
                return WatchCompanionCommandResponse(
                    commandID: command.id,
                    accepted: false,
                    snapshot: makeSnapshot(),
                    queue: await makeQueueSnapshot(for: playbackService)
                )
            }
            await playbackService.playQueueIndex(index)

        case .toggleAutoplay:
            playbackService.toggleAutoplay()

        case .requestPlaylistTargets:
            break

        case .setItemFavorite:
            guard let track = selectedTracks(for: command, in: playbackService).first,
                  let shouldFavorite = command.booleanValue else {
                return rejected(command, message: "That item is no longer available.")
            }
            do {
                _ = try await deps?.mutationCoordinator.rateTrack(
                    track,
                    rating: shouldFavorite ? 10 : nil
                )
                await playbackService.applyRatingLocally(track: track, rating: shouldFavorite ? 10 : 0)
            } catch {
                return rejected(command, message: error.localizedDescription)
            }

        case .addItemsToPlaylist:
            guard let deps,
                  let playlistID = command.targetID,
                  let playlistSourceKey = command.targetSourceKey,
                  let cached = try? await deps.playlistRepository.fetchPlaylist(
                    ratingKey: playlistID,
                    sourceCompositeKey: playlistSourceKey
                  ) else {
                return rejected(command, message: "That playlist is no longer available.")
            }
            guard sourceKeysAreEnabled(requestedSourceKeys(of: command)) else {
                return rejected(command, message: "Those items are no longer available on iPhone.")
            }
            let tracks: [Track]
            if command.collection != nil {
                guard let resolved = await requestedTracks(for: command) else { return needsTracks(command) }
                tracks = resolved
            } else {
                tracks = selectedTracks(for: command, in: playbackService)
            }
            guard sourceKeysAreEnabled([playlistSourceKey]),
                  !tracks.isEmpty,
                  sourceKeysAreEnabled(tracks.compactMap(\.sourceCompositeKey)),
                  tracks.allSatisfy({
                      EnsembleSourceScope.isCompatible($0.sourceCompositeKey, playlistSourceKey)
                  }) else {
                return rejected(command, message: "Those items are no longer available on iPhone.")
            }
            do {
                _ = try await deps.mutationCoordinator.addTracks(tracks, to: Playlist(from: cached))
            } catch {
                return rejected(command, message: error.localizedDescription)
            }

        case .createPlaylist:
            guard let deps,
                  let title = command.targetTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty,
                  let serverSourceKey = command.targetSourceKey else {
                return rejected(command, message: "Choose a source and enter a playlist name.")
            }
            let tracks = selectedTracks(for: command, in: playbackService)
            guard sourceKeysAreEnabled([serverSourceKey]),
                  !tracks.isEmpty,
                  tracks.allSatisfy({
                      EnsembleSourceScope.isCompatible($0.sourceCompositeKey, serverSourceKey)
                  }) else {
                return rejected(command, message: "Those items are no longer available on iPhone.")
            }
            do {
                _ = try await deps.mutationCoordinator.createPlaylist(
                    title: title,
                    tracks: tracks,
                    serverSourceKey: serverSourceKey
                )
            } catch {
                return rejected(command, message: error.localizedDescription)
            }

        case .deleteCurrentItem:
            guard let deps,
                  let track = currentTrack(matching: command, in: playbackService),
                  sourceKeysAreEnabled([track.sourceCompositeKey].compactMap { $0 }) else {
                return rejected(command, message: "The current item changed.")
            }
            do {
                _ = try await deps.metadataMutationService.deleteTrack(track)
            } catch {
                return rejected(command, message: error.localizedDescription)
            }
        }

        publishSnapshot()
        let snapshot = makeSnapshot()
        let queue: WatchCompanionQueueSnapshot?
        switch command.kind {
        case .requestQueue, .requestQueueArtwork, .playQueueItem, .next, .previous,
             .play, .shuffle, .radio, .playNext, .playLast,
             .toggleShuffle, .cycleRepeatMode, .toggleAutoplay:
            queue = await makeQueueSnapshot(
                for: playbackService,
                includeArtwork: command.kind == .requestQueueArtwork
            )
        default:
            queue = nil
        }
        let playlistTargets: [WatchCompanionPlaylistTargetSnapshot]?
        if command.kind == .requestPlaylistTargets || command.kind == .createPlaylist {
            playlistTargets = await makePlaylistTargets()
        } else {
            playlistTargets = nil
        }
        return WatchCompanionCommandResponse(
            commandID: command.id,
            accepted: true,
            snapshot: snapshot,
            queue: queue,
            playlistTargets: playlistTargets
        )
    }

    private func makePlaylistTargets() async -> [WatchCompanionPlaylistTargetSnapshot]? {
        guard let deps else { return nil }
        return (try? await deps.syncCoordinator.fetchPlaylists())?.compactMap { playlist in
            guard !playlist.isSmart, let sourceKey = playlist.sourceCompositeKey else { return nil }
            return WatchCompanionPlaylistTargetSnapshot(
                id: playlist.id,
                title: playlist.title,
                sourceKey: sourceKey,
                updatedAt: playlist.dateModified?.timeIntervalSince1970
            )
        }
    }

    private func sourceKeysAreEnabled(_ sourceKeys: [String]) -> Bool {
        guard let deps else { return false }
        let enabled = deps.accountManager.sourceConfigurationSnapshot.enabledSourceKeys
        return sourceKeys.allSatisfy { sourceKey in
            enabled.contains { EnsembleSourceScope.isCompatible(sourceKey, $0) }
        }
    }

    private func currentTrack(
        matching command: WatchCompanionCommand,
        in playbackService: PlaybackService
    ) -> Track? {
        guard let track = playbackService.currentTrack,
              command.itemID == track.id,
              command.itemSourceKey == track.sourceCompositeKey else { return nil }
        return track
    }

    private func selectedTracks(
        for command: WatchCompanionCommand,
        in playbackService: PlaybackService
    ) -> [Track] {
        if let payloads = command.tracks, !payloads.isEmpty,
           sourceKeysAreEnabled(payloads.map(\.sourceKey)) {
            return payloads.map(Self.track(from:))
        }
        return currentTrack(matching: command, in: playbackService).map { [$0] } ?? []
    }

    /// The command's tracks: its collection read from this library, else the tracks it carries. Nil when the
    /// collection is not in this library.
    private func requestedTracks(for command: WatchCompanionCommand) async -> [Track]? {
        await requestedPlayback(for: command)?.tracks
    }

    /// The command's tracks with the playlists they came from, when the Watch sent a playlist; the Watch
    /// itself shows nothing of them.
    private func requestedPlayback(
        for command: WatchCompanionCommand
    ) async -> (tracks: [Track], playlistOrigins: PlaylistQueueOrigins)? {
        guard let collection = command.collection else {
            return ((command.tracks ?? []).map(Self.track(from:)), PlaylistQueueOrigins())
        }
        guard let deps else { return nil }
        do {
            let playback = try await deps.siriPlaybackCoordinator.companionPlayback(for: collection)
            return playback.tracks.isEmpty ? nil : playback
        } catch {
            AppLogger.debug("WATCH: could not read a \(collection.kind.rawValue) collection: \(error.localizedDescription)")
            return nil
        }
    }

    private func requestedSourceKeys(of command: WatchCompanionCommand) -> [String] {
        command.collection.map { $0.members.map(\.sourceKey) } ?? (command.tracks ?? []).map(\.sourceKey)
    }

    /// Where `.play` starts: the tapped track in a collection, else the index the Watch sent. Nil when the tapped
    /// track is not in the collection this library holds.
    private func startIndex(for command: WatchCompanionCommand, in tracks: [Track]) -> Int? {
        guard command.collection != nil else {
            return EnsembleCompanionQueuePolicy.startIndex(command.startIndex, trackCount: tracks.count)
        }
        guard command.kind == .play, let itemID = command.itemID else { return 0 }
        // A playlist's tracks carry the server's key on the Watch and the library's key here.
        return tracks.firstIndex {
            $0.id == itemID && EnsembleSourceScope.isCompatible($0.sourceCompositeKey, command.itemSourceKey)
        }
    }

    private func needsTracks(_ command: WatchCompanionCommand) -> WatchCompanionCommandResponse {
        WatchCompanionCommandResponse(
            commandID: command.id,
            accepted: false,
            errorMessage: "iPhone couldn't find that list.",
            snapshot: makeSnapshot(),
            needsTracks: true
        )
    }

    private func rejected(
        _ command: WatchCompanionCommand,
        message: String
    ) -> WatchCompanionCommandResponse {
        WatchCompanionCommandResponse(
            commandID: command.id,
            accepted: false,
            errorMessage: message,
            snapshot: makeSnapshot()
        )
    }

    private static func track(from payload: WatchCompanionTrackPayload) -> Track {
        Track(
            id: payload.id,
            key: payload.streamKey ?? "/library/metadata/\(payload.id)",
            title: payload.title,
            artistName: payload.artistName,
            albumName: payload.albumTitle,
            albumRatingKey: payload.albumID,
            artistRatingKey: payload.artistID,
            trackNumber: payload.trackNumber ?? 0,
            discNumber: payload.discNumber ?? 1,
            duration: payload.duration,
            thumbPath: payload.artworkPath,
            streamKey: payload.streamKey,
            sourceCompositeKey: payload.sourceKey
        )
    }

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor in
            if let error {
                AppLogger.debug("WATCH: WCSession activation failed: \(error.localizedDescription)")
            }
            if activationState == .activated { lastPublishedSnapshot = nil }
            publishSnapshot()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            publishSnapshot()
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            publishSnapshot()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        Task { @MainActor in
            guard let commandData = message[WatchCompanionPayloadKey.command] as? Data else {
                replyHandler([:])
                return
            }

            do {
                let command = try decoder.decode(WatchCompanionCommand.self, from: commandData)
                let response = await handle(command)
                let responseData = try encoder.encode(response)
                replyHandler([WatchCompanionPayloadKey.response: responseData])
            } catch {
                let response = WatchCompanionCommandResponse(
                    commandID: (try? decoder.decode(WatchCompanionCommand.self, from: commandData))?.id,
                    accepted: false,
                    errorMessage: error.localizedDescription
                )
                let responseData = try? encoder.encode(response)
                replyHandler(responseData.map { [WatchCompanionPayloadKey.response: $0] } ?? [:])
            }
        }
    }
}

private struct SendableWatchArtworkImage: @unchecked Sendable {
    let value: UIImage

    init(_ value: UIImage) {
        self.value = value
    }
}
#endif
