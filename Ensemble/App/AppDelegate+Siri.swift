#if os(iOS)
import AVFoundation
import Intents
import UIKit
import EnsembleCore
import EnsembleSiriShared

extension AppDelegate {
    func registerForSiriPendingPlaybackNotification() {
        let notifyCenter = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()

        CFNotificationCenterAddObserver(
            notifyCenter,
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let appDelegate = Unmanaged<AppDelegate>.fromOpaque(observer).takeUnretainedValue()
                appDelegate.handleSiriPendingPlaybackNotification()
            },
            Self.darwinNotificationName as CFString,
            nil,
            .deliverImmediately
        )
        AppLogger.info("SIRI_APP: Registered for Darwin notification: \(Self.darwinNotificationName)")
    }

    func registerForSiriAffinityNotification() {
        let notifyCenter = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()

        CFNotificationCenterAddObserver(
            notifyCenter,
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let appDelegate = Unmanaged<AppDelegate>.fromOpaque(observer).takeUnretainedValue()
                appDelegate.handleSiriPendingAffinityNotification()
            },
            Self.darwinAffinityNotificationName as CFString,
            nil,
            .deliverImmediately
        )
        AppLogger.info("SIRI_APP: Registered for Darwin notification: \(Self.darwinAffinityNotificationName)")
    }

    private func handleSiriPendingAffinityNotification() {
        AppLogger.info("SIRI_APP: Received trigger for pending affinity")

        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier
        ) else { return }

        let fileURL = containerURL.appendingPathComponent(Self.pendingAffinityFilename)

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            AppLogger.debug("SIRI_APP: No pending affinity file found")
            return
        }

        do {
            let data = try Data(contentsOf: fileURL)
            try FileManager.default.removeItem(at: fileURL)

            guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let affinityTypeStr = dict["affinityType"] as? String else {
                AppLogger.error("SIRI_APP: Failed to decode affinity payload")
                return
            }

            let affinityType: SiriAffinityType
            switch affinityTypeStr {
            case "love": affinityType = .love
            case "dislike": affinityType = .dislike
            case "remove": affinityType = .remove
            default: affinityType = .love
            }

            let payload = SiriAffinityRequestPayload(affinityType: affinityType)
            AppLogger.info("SIRI_APP: Executing affinity request: \(affinityTypeStr)")

            Task { @MainActor in
                try? await AppRoot.container.siriAffinityCoordinator.execute(payload: payload)
            }
        } catch {
            AppLogger.error("SIRI_APP: Failed to read/process affinity file: \(error.localizedDescription)")
        }
    }

    func registerForSiriAddToPlaylistNotification() {
        let notifyCenter = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()

        CFNotificationCenterAddObserver(
            notifyCenter,
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let appDelegate = Unmanaged<AppDelegate>.fromOpaque(observer).takeUnretainedValue()
                appDelegate.handleSiriPendingAddToPlaylistNotification()
            },
            Self.darwinAddToPlaylistNotificationName as CFString,
            nil,
            .deliverImmediately
        )
        AppLogger.info("SIRI_APP: Registered for Darwin notification: \(Self.darwinAddToPlaylistNotificationName)")
    }

    private func handleSiriPendingAddToPlaylistNotification() {
        AppLogger.info("SIRI_APP: Received trigger for pending add-to-playlist")
        SiriExtensionBreadcrumbs.drain().forEach { AppLogger.info($0.logLine) }

        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier
        ) else { return }

        let fileURL = containerURL.appendingPathComponent(Self.pendingAddToPlaylistFilename)

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            AppLogger.debug("SIRI_APP: No pending add-to-playlist file found")
            return
        }

        do {
            let data = try Data(contentsOf: fileURL)
            try FileManager.default.removeItem(at: fileURL)

            let decoder = JSONDecoder()
            let payload = try decoder.decode(SiriAddToPlaylistRequestPayload.self, from: data)
            AppLogger.info("SIRI_APP: Executing add-to-playlist playlistNameLength=\(payload.playlistDisplayName?.count ?? 0)")

            Task { @MainActor in
                try? await AppRoot.container.siriAddToPlaylistCoordinator.execute(payload: payload)
            }
        } catch {
            AppLogger.error("SIRI_APP: Failed to read/process add-to-playlist file: \(error.localizedDescription)")
        }
    }

    private func handleSiriPendingPlaybackNotification() {
        AppLogger.info("SIRI_APP: Received trigger for pending playback")

        // Read and execute the pending payload
        guard let payload = readAndClearPendingPayload() else {
            // This is expected if multiple triggers (Darwin + Background URL Session) arrive
            // and the first one already cleared the payload.
            AppLogger.debug("SIRI_APP: No pending payload found (already processed or not present)")
            return
        }

        AppLogger.info("SIRI_APP: Executing pending payload kind=\(payload.kind.rawValue) \(payload.playbackOptionsLogDescription)")
        executeSiriPlaybackInBackground(payload: payload, origin: "pendingPlaybackTrigger")
    }

    private func readAndClearPendingPayload() -> SiriPlaybackRequestPayload? {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier
        ) else {
            return nil
        }

        let pendingFile = containerURL.appendingPathComponent(Self.pendingPlaybackFilename)

        guard FileManager.default.fileExists(atPath: pendingFile.path) else {
            return nil
        }

        do {
            let data = try Data(contentsOf: pendingFile)

            // Clear the file immediately to prevent duplicate execution
            try FileManager.default.removeItem(at: pendingFile)

            return try SiriPlaybackActivityCodec.decode(from: data)
        } catch {
            AppLogger.error("SIRI_APP: Failed to read pending payload: \(error.localizedDescription)")
            return nil
        }
    }

    func application(
        _ application: UIApplication,
        handlerFor intent: INIntent
    ) -> Any? {
        AppLogger.info("SIRI_APP: application(handlerFor:) called with intent type: \(String(describing: type(of: intent)))")

        // Mark that a Siri intent is pending so playback restoration is suppressed.
        // This is set synchronously before any async work, preventing the restoration
        // task from overwriting the Siri-initiated queue.
        hasPendingSiriIntent = true

        // INPlayMediaIntent is NOT in the app's Info.plist INIntentsSupported,
        // so iOS routes the initial intent through the Siri extension. The
        // extension returns .handleInApp which triggers AirPlay route setup
        // from HomePod, then iOS forwards the intent here for execution.
        // We must return a handler so the forwarded intent succeeds.
        if intent is INPlayMediaIntent {
            AppLogger.info("SIRI_APP: Returning InAppPlayMediaIntentHandler for forwarded INPlayMediaIntent")
            return InAppPlayMediaIntentHandler()
        }

        if intent is INAddMediaIntent {
            AppLogger.info("SIRI_APP: Returning handler for INAddMediaIntent")
            // INAddMediaIntent is handled via NSUserActivity delivery, not in-app handler
        }

        if intent is INUpdateMediaAffinityIntent {
            AppLogger.info("SIRI_APP: Returning handler for INUpdateMediaAffinityIntent")
            // INUpdateMediaAffinityIntent is handled via NSUserActivity delivery
        }

        AppLogger.info("SIRI_APP: No handler for intent type, returning nil")
        return nil
    }

    func application(
        _ application: UIApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void
    ) -> Bool {
        AppLogger.info("SIRI_APP: AppDelegate.continue(userActivity:) ENTRY - type=\(userActivity.activityType)")

        // Log all details about the incoming activity
        let forwardedIntent: String
        if let intent = userActivity.interaction?.intent {
            forwardedIntent = String(describing: type(of: intent))
        } else {
            forwardedIntent = "nil"
        }
        AppLogger.info("SIRI_APP: activity type=\(userActivity.activityType), intent=\(forwardedIntent)")
        AppLogger.info(
            "SIRI_APP: interaction=\(userActivity.interaction != nil ? "present" : "nil"), userInfo keys=\(String(describing: userActivity.userInfo?.keys.map { "\($0)" } ?? []))"
        )

        if SystemMediaSpotlightRouter.isSpotlightActivity(userActivity) {
            Task { @MainActor in
                _ = SystemMediaSpotlightRouter.route(userActivity)
            }
            return true
        }

        // Log if this is a Siri-initiated activity
        if let interaction = userActivity.interaction {
            AppLogger.info("SIRI_APP: interaction.intentHandlingStatus=\(interaction.intentHandlingStatus.rawValue)")
            if let playMediaIntent = interaction.intent as? INPlayMediaIntent {
                AppLogger.info("SIRI_APP: INPlayMediaIntent found in interaction")
                AppLogger.info(
                    "SIRI_APP: mediaItems count=\(playMediaIntent.mediaItems?.count ?? 0), container=\(playMediaIntent.mediaContainer?.title ?? "nil")"
                )
                if let firstItem = playMediaIntent.mediaItems?.first {
                    AppLogger.info(
                        "SIRI_APP: firstItem title=\(firstItem.title ?? "nil"), identifier=\(firstItem.identifier ?? "nil")"
                    )
                }
            }
        }

        guard let payload = siriPlaybackPayload(from: userActivity) else {
            AppLogger.error("SIRI_APP: Payload decode FAILED - returning false")
            return false
        }

        AppLogger.info("SIRI_APP: Payload decoded - kind=\(payload.kind.rawValue) \(payload.playbackOptionsLogDescription)")

        executeSiriPlaybackInBackground(payload: payload, origin: "continueUserActivity")

        return true
    }

    /// Accepts both extension-supplied user activity payloads and direct Siri forwarded intents.
    private func siriPlaybackPayload(from userActivity: NSUserActivity) -> SiriPlaybackRequestPayload? {
        if let payload = SiriPlaybackActivityCodec.payload(from: userActivity.userInfo) {
            return payload
        }

        guard let playMediaIntent = userActivity.interaction?.intent as? INPlayMediaIntent else {
            return nil
        }

        return forwardedSiriPlaybackPayload(playMediaIntent)
    }
}

func executeSiriPlaybackInBackground(
    payload: SiriPlaybackRequestPayload,
    origin: String,
    intentCompletion: ((INPlayMediaIntentResponse) -> Void)? = nil
) {
    guard let executionSignature = SiriPlaybackExecutionGate.beginExecution(payload: payload) else {
        AppLogger.info(
            "SIRI_APP: [origin=\(origin)] Skipping duplicate Siri payload kind=\(payload.kind.rawValue) \(payload.playbackOptionsLogDescription)"
        )
        intentCompletion?(INPlayMediaIntentResponse(code: .success, userActivity: nil))
        return
    }

    let application = UIApplication.shared
    let backgroundTaskID = application.beginBackgroundTask(withName: "SiriPlayback.\(origin)")

    Task { @MainActor in
        var executionSucceeded = false
        defer {
            SiriPlaybackExecutionGate.finishExecution(signature: executionSignature, succeeded: executionSucceeded)
            if backgroundTaskID != .invalid {
                application.endBackgroundTask(backgroundTaskID)
            }
        }

        // Siri can launch us without the normal UI lifecycle warmup.
        do {
            try await prepareForBackgroundPlayback(origin: origin, serverHealth: .deferUntilPlaybackStarts)
        } catch {
            AppLogger.error("SIRI_APP: [origin=\(origin)] Not ready for playback: \(error.localizedDescription)")
            intentCompletion?(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
            return
        }

        let playbackService = AppRoot.container.playbackService
        let addsToQueue = (payload.queueLocation ?? .now) != .now
        if addsToQueue {
            await restoreQueueSuppressedForSiri(origin: origin)
        }
        // Play Next and Play Later only edit an existing queue, even a paused one (G10): leave the audio session
        // and the route alone. With no current item they start playback, so they take the full start path.
        let startsPlayback = !addsToQueue || playbackService.currentTrack == nil

        do {
            if startsPlayback {
                var categoryConfigured = playbackService.ensureAudioSessionConfigured()
                if !categoryConfigured {
                    for attempt in 1...3 {
                        AppLogger.info("SIRI_APP: [origin=\(origin)] setCategory retry \(attempt)/3")
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        categoryConfigured = playbackService.ensureAudioSessionConfigured()
                        if categoryConfigured { break }
                    }
                    if !categoryConfigured {
                        AppLogger.error("SIRI_APP: [origin=\(origin)] setCategory failed after retries — proceeding anyway")
                    }
                }

                let shouldStartPlayback = await playbackService.preparePlaybackRouteSelection()
                AppLogger.info("SIRI_APP: [origin=\(origin)] prepareRouteSelection: shouldActivate=\(shouldStartPlayback ? 1 : 0)")
                if !shouldStartPlayback {
                    AppLogger.info("SIRI_APP: [origin=\(origin)] System declined route activation — activating anyway")
                }
                await playbackService.activatePlaybackAudioSession(shouldStartPlayback: shouldStartPlayback)

                let initialRoute = playbackService.currentAudioRouteDescription()
                AppLogger.info("SIRI_APP: [origin=\(origin)] Audio session activated; initial route: \(initialRoute)")
            }

            AppLogger.info("SIRI_APP: [origin=\(origin)] Calling coordinator.execute()")
            do {
                try await AppRoot.container.siriPlaybackCoordinator.execute(payload: payload)
                executionSucceeded = true
            } catch {
                startDeferredServerHealthChecks(origin: origin)
                throw error
            }
            startDeferredServerHealthChecks(origin: origin)

            let routeAfter = playbackService.currentAudioRouteDescription()
            AppLogger.info("SIRI_APP: [origin=\(origin)] Coordinator execute SUCCESS; route: \(routeAfter)")

            // Complete the intent response AFTER playback starts. Keeping
            // the intent handler alive until now preserves the system's
            // routing association with the requesting HomePod/AirPlay device.
            intentCompletion?(INPlayMediaIntentResponse(code: .success, userActivity: nil))
            guard startsPlayback else { return }

            // After playback starts, give the system time to establish the
            // AirPlay route to HomePod. Once we see it, nudge the player.
            let switchedAfterExecute = await waitForPotentialExternalRoute(
                origin: origin,
                phase: "postExecute",
                timeoutNanoseconds: 10_000_000_000
            )
            if switchedAfterExecute {
                AppLogger.info("SIRI_APP: [origin=\(origin)] External route appeared post-execute; nudging playback in 500ms")
                try? await Task.sleep(nanoseconds: 500_000_000)
                AppRoot.container.playbackService.nudgeForAirPlayRoute()
            }
        } catch {
            if let siriError = error as? SiriPlaybackCoordinatorError {
                AppLogger.error("SIRI_APP: [origin=\(origin)] Coordinator error: \(siriError.localizedDescription)")
            } else {
                AppLogger.error("SIRI_APP: [origin=\(origin)] Unexpected error: \(error.localizedDescription)")
            }
            intentCompletion?(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
        }
    }
}

/// A cold launch for a Siri request skips restoring the saved queue so it cannot overwrite the requested playback.
/// Play Next and Play Later add to that saved queue instead, so restore it first.
@MainActor
private func restoreQueueSuppressedForSiri(origin: String) async {
    let playbackService = AppRoot.container.playbackService
    guard playbackService.currentTrack == nil,
          let appDelegate = UIApplication.shared.delegate as? AppDelegate else { return }
    await appDelegate.playbackRestoreTask?.value
    guard appDelegate.startupRestoreWasSuppressedForSiri else { return }
    AppLogger.info("SIRI_APP: [origin=\(origin)] Restoring the saved queue before adding to it")
    await playbackService.restorePlaybackState()
}

@MainActor
@discardableResult
private func waitForPotentialExternalRoute(
    origin: String,
    phase: String = "preExecute",
    timeoutNanoseconds: UInt64 = 6_000_000_000
) async -> Bool {
    let session = AVAudioSession.sharedInstance()
    let initialOutputs = session.currentRoute.outputs
    guard !hasExternalOutputRoute(initialOutputs) else {
        return true
    }

    // HomePod requests can establish the AirPlay route shortly after Siri
    // wakes the app. Wait briefly before and after playback setup to avoid
    // racing local speaker playback when route transfer is still in flight.
    let switched = await NotificationCenter.default.waitUntil(
        { hasExternalOutputRoute(session.currentRoute.outputs) },
        after: AVAudioSession.routeChangeNotification,
        timeout: .nanoseconds(Int64(timeoutNanoseconds))
    )
    if switched {
        let route = session.currentRoute.outputs
            .map { "\($0.portType.rawValue):\($0.portName)" }
            .joined(separator: ",")
        AppLogger.info("SIRI_APP: [origin=\(origin)][phase=\(phase)] Route switched to external: \(route)")
        return true
    }

    let route = session.currentRoute.outputs
        .map { "\($0.portType.rawValue):\($0.portName)" }
        .joined(separator: ",")
    AppLogger.info("SIRI_APP: [origin=\(origin)][phase=\(phase)] Route remained local after wait: \(route)")
    return false
}

private func hasExternalOutputRoute(_ outputs: [AVAudioSessionPortDescription]) -> Bool {
    outputs.contains { output in
        output.portType != .builtInSpeaker && output.portType != .builtInReceiver
    }
}

enum SiriPlaybackExecutionGate {
    private static var lastExecutionDates: [String: Date] = [:]
    private static var inFlightSignatures: Set<String> = []
    private static let lock = NSLock()
    private static let duplicateWindow: TimeInterval = 8

    static func beginExecution(payload: SiriPlaybackRequestPayload) -> String? {
        lock.lock()
        defer { lock.unlock() }

        let signature = [
            payload.kind.rawValue,
            payload.entityID,
            payload.shuffle == true ? "shuffle" : "ordered",
            (payload.queueLocation ?? .now).rawValue,
            payload.repeatMode?.rawValue ?? ""
        ].joined(separator: "|")

        let now = Date()
        pruneExpiredEntries(now: now)

        if inFlightSignatures.contains(signature) {
            return nil
        }

        if let lastExecutionDate = lastExecutionDates[signature],
           now.timeIntervalSince(lastExecutionDate) <= duplicateWindow {
            return nil
        }

        inFlightSignatures.insert(signature)
        lastExecutionDates[signature] = now
        return signature
    }

    static func finishExecution(signature: String, succeeded: Bool) {
        lock.lock()
        defer { lock.unlock() }
        inFlightSignatures.remove(signature)
        if !succeeded {
            lastExecutionDates.removeValue(forKey: signature)
        }
    }

    /// Returns true if any Siri playback execution is currently in-flight.
    static var isExecuting: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !inFlightSignatures.isEmpty
    }

    private static func pruneExpiredEntries(now: Date) {
        lastExecutionDates = lastExecutionDates.filter { now.timeIntervalSince($0.value) <= duplicateWindow }
    }
}

// MARK: - In-App Intent Handler

/// Handles INPlayMediaIntent when iOS routes it directly to the app (handleInApp path on iOS 18+)
final class InAppPlayMediaIntentHandler: NSObject, INPlayMediaIntentHandling {
    func handle(intent: INPlayMediaIntent, completion: @escaping (INPlayMediaIntentResponse) -> Void) {
        AppLogger.info("SIRI_APP: InAppPlayMediaIntentHandler.handle() called")

        guard let payload = forwardedSiriPlaybackPayload(intent) else {
            AppLogger.error("SIRI_APP: InAppPlayMediaIntentHandler - failed to decode payload/query from intent")
            completion(INPlayMediaIntentResponse(code: .failureUnknownMediaType, userActivity: nil))
            return
        }

        AppLogger.info(
            "SIRI_APP: InAppPlayMediaIntentHandler - accepted payload kind=\(payload.kind.rawValue) \(payload.playbackOptionsLogDescription)"
        )

        // Return .success immediately so Siri doesn't time out during cold
        // launch. On a fresh start the server health checks + playback setup
        // can take 5-8 seconds, which exceeds Siri's ~8 second timeout.
        // The extension already established the AirPlay route via .handleInApp,
        // so we just need to acknowledge the intent quickly and start playback
        // in the background.
        completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))

        executeSiriPlaybackInBackground(
            payload: payload,
            origin: "inAppIntentHandler",
            intentCompletion: nil
        )
    }
}

/// Builds the playback payload for an `INPlayMediaIntent` iOS hands the app directly: the extension's encoded
/// identifier when present, else the spoken name, else the raw identifier. The live intent's shuffle, queue location
/// and repeat win over the encoded ones where iOS preserves them.
func forwardedSiriPlaybackPayload(_ intent: INPlayMediaIntent) -> SiriPlaybackRequestPayload? {
    let fields = intent.ensembleSiriPlaybackFields

    if let identifier = fields.normalizedIdentifier,
       let data = Data(base64Encoded: identifier),
       let decoded = try? SiriPlaybackActivityCodec.decode(from: data),
       decoded.schemaVersion == SiriPlaybackRequestPayload.currentSchemaVersion {
        return decoded
            .updatingShuffle(fields.playShuffled ?? decoded.shuffle)
            .updatingPlaybackOptions(from: fields)
    }

    if let query = fields.queryText {
        let sanitizedQuery = SiriPhraseNormalizer.normalized(query)
        guard !sanitizedQuery.isEmpty else { return nil }
        AppLogger.info("SIRI_APP: forwarded intent uses fallback queryLength=\(sanitizedQuery.count)")
        return SiriPlaybackRequestPayload(
            kind: fields.primaryKind(fallbackQuery: query),
            entityID: sanitizedQuery,
            displayName: sanitizedQuery,
            artistHint: fields.artistHint,
            shuffle: fields.playShuffled,
            queueLocation: fields.queueLocation,
            repeatMode: fields.repeatMode
        )
    }

    if let rawIdentifier = fields.normalizedIdentifier {
        AppLogger.info("SIRI_APP: forwarded intent uses raw identifier fallback")
        return SiriPlaybackRequestPayload(
            kind: fields.primaryKind(),
            entityID: rawIdentifier,
            displayName: rawIdentifier,
            artistHint: fields.artistHint,
            shuffle: fields.playShuffled,
            queueLocation: fields.queueLocation,
            repeatMode: fields.repeatMode
        )
    }

    return nil
}
#if DEBUG
/// Debug-only harness: `ensemble://debug/siri-play?name=<song>&type=song|album|artist|playlist&location=now|next|later`
/// `&repeat=off|all|one` builds a real `INPlayMediaIntent` and hands it to the in-app handler, the path Siri takes when
/// it forwards the intent, since a voice request cannot be automated.
enum SiriPlayMediaDebugRoute {
    static func handle(_ url: URL) -> Bool {
        guard url.scheme == "ensemble", url.host == "debug", url.path == "/siri-play" else { return false }
        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { $1 }
        )
        let mediaType: INMediaItemType = switch query["type"] {
        case "album": .album
        case "artist": .artist
        case "playlist": .playlist
        case "song": .song
        default: .unknown
        }
        let location: INPlaybackQueueLocation = switch query["location"] {
        case "now": .now
        case "next": .next
        case "later": .later
        default: .unknown
        }
        let repeatMode: INPlaybackRepeatMode = switch query["repeat"] {
        case "off": .none
        case "all": .all
        case "one": .one
        default: .unknown
        }
        let intent = INPlayMediaIntent(
            mediaItems: nil,
            mediaContainer: nil,
            playShuffled: nil,
            playbackRepeatMode: repeatMode,
            resumePlayback: nil,
            playbackQueueLocation: location,
            playbackSpeed: nil,
            mediaSearch: INMediaSearch(mediaType: mediaType, mediaName: query["name"])
        )
        AppLogger.info("SIRI_APP: debug siri-play route accepted")
        InAppPlayMediaIntentHandler().handle(intent: intent) { response in
            AppLogger.info("SIRI_APP: debug siri-play response code=\(response.code.rawValue)")
        }
        return true
    }
}
#endif
#endif
