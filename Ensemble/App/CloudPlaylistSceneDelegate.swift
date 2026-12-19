import CloudKit
import EnsembleCore
#if os(iOS)
import UIKit

final class CloudPlaylistSceneDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let metadata = connectionOptions.cloudKitShareMetadata {
            handleAcceptedCloudPlaylistShare(metadata)
        }
    }

    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        handleAcceptedCloudPlaylistShare(metadata)
    }
}
#endif

@MainActor
func handleAcceptedCloudPlaylistShare(_ metadata: CKShare.Metadata) {
    // Retain the invite across launch. AppRoot initializes the container on access,
    // and join waits for the CloudKit account check.
    Task { @MainActor in await AppRoot.container.joinSharedPlaylist(metadata) }
}
