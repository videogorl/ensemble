import Foundation
import Intents
import EnsembleSiriShared
import OSLog

public final class UpdateMediaAffinityIntentHandler: NSObject, INUpdateMediaAffinityIntentHandling {

    private let logger = Logger(
        subsystem: "com.videogorl.ensemble.siri-intents",
        category: "UpdateMediaAffinityIntentHandler"
    )

    // MARK: - INUpdateMediaAffinityIntentHandling

    public func resolveMediaItems(
        for intent: INUpdateMediaAffinityIntent,
        with completion: @escaping ([INUpdateMediaAffinityMediaItemResolutionResult]) -> Void
    ) {
        logger.info("resolveMediaItems: returning success for current track")
        // We act on whatever is currently playing -- no resolution needed.
        completion([.success(with: SiriMatchingHelpers.currentTrackMediaItem())])
    }

    public func resolveAffinityType(
        for intent: INUpdateMediaAffinityIntent,
        with completion: @escaping (INMediaAffinityTypeResolutionResult) -> Void
    ) {
        let affinityType = intent.affinityType
        logger.info("resolveAffinityType: \(affinityType.rawValue, privacy: .public)")

        switch affinityType {
        case .like:
            completion(.success(with: .like))
        case .dislike:
            completion(.success(with: .dislike))
        default:
            // Default to like for "love this song" / "heart this"
            completion(.success(with: .like))
        }
    }

    public func handle(
        intent: INUpdateMediaAffinityIntent,
        completion: @escaping (INUpdateMediaAffinityIntentResponse) -> Void
    ) {
        logger.info("handle: affinityType=\(intent.affinityType.rawValue, privacy: .public)")

        let payload = SiriAffinityRequestPayload(affinityType: intent.affinityType == .dislike ? .dislike : .love)
        guard SiriPendingIntentBridge.writePayload(
            payload,
                filename: SiriSharedConstants.pendingAffinityFilename,
            logger: logger,
            context: "affinity"
        ) else {
            completion(INUpdateMediaAffinityIntentResponse(code: .failure, userActivity: nil))
            return
        }

        SiriPendingIntentBridge.postDarwinNotification(
            named: SiriSharedConstants.darwinAffinityNotificationName,
            logger: logger,
            context: "affinity"
        )

        logger.info("handle: wrote pending affinity file + posted Darwin notification, returning success")
        completion(INUpdateMediaAffinityIntentResponse(code: .success, userActivity: nil))
    }
}
