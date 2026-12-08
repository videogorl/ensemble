import CloudKit
import EnsembleCloud
import Foundation

extension DependencyContainer {
    @MainActor
    public func joinSharedPlaylist(_ metadata: CKShare.Metadata) async {
        let title = metadata.share[CKShare.SystemFieldKey.title] as? String
        let playlistName = title.map { "“\($0)”" } ?? "this playlist"
        let progress = ToastPayload(
            style: .info,
            iconSystemName: "person.2",
            title: "Joining \(playlistName)…",
            isPersistent: true,
            showsActivityIndicator: true
        )
        toastCenter.show(progress)

        let service = cloudPlaylistService
        let outcome = await service.join(metadata)
        toastCenter.dismiss(id: progress.id)
        sharedWithYouStore.refresh()

        let message: String
        var detail: String?
        switch outcome {
        case .joined(let id, let generation), .alreadyOwner(let id, let generation):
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

        toastCenter.show(
            ToastPayload(
                style: .warning,
                iconSystemName: "exclamationmark.triangle",
                title: message,
                message: detail,
                duration: 5
            ))
    }
}
