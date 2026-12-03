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
    Task { @MainActor in
        let dependencies = AppRoot.container
        let title = metadata.share[CKShare.SystemFieldKey.title] as? String
        let playlistName = title.map { "“\($0)”" } ?? "this playlist"
        let progress = ToastPayload(
            style: .info,
            iconSystemName: "person.2",
            title: "Joining \(playlistName)…",
            isPersistent: true,
            showsActivityIndicator: true
        )
        dependencies.toastCenter.show(progress)

        let service = dependencies.cloudPlaylistService
        let outcome = await service.join(metadata)
        dependencies.toastCenter.dismiss(id: progress.id)

        let message: String
        var detail: String?
        switch outcome {
        case let .joined(id, generation), let .alreadyOwner(id, generation):
            NavigationCoordinator.routeExternalSearchInActiveScene(to: .cloudPlaylist(id: id)) {
                service.isCurrent(generation: generation)
            }
            return
        case .notASharedPlaylist:
            message = "This link isn't for an Ensemble Shared Playlist."
        case .syncOff, .cloudUnavailable:
            message = "Turn on iCloud Sync to join Shared Playlists."
        case .signedOut:
            message = "Sign in to iCloud to join Shared Playlists."
        case .retryable:
            message = "Couldn't join \(playlistName)."
            detail = "Check your connection and open the link again."
        case .noLongerShared:
            message = "This playlist is no longer shared."
        case .accountChanged:
            message = "Couldn’t confirm the change."
            detail = "Your Shared Playlists will refresh to show what iCloud has."
        }

        dependencies.toastCenter.show(ToastPayload(
            style: .warning,
            iconSystemName: "exclamationmark.triangle",
            title: message,
            message: detail,
            duration: 5
        ))
    }
}
