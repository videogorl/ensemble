import CloudKit
import EnsembleCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

#if canImport(AppKit)
import AppKit
#endif

/// Presents a system share sheet with the given items.
/// Uses imperative presentation via the topmost window scene rather than .sheet(item:)
/// because context menus dismiss before callbacks fire, making SwiftUI sheet binding unreliable.
public enum ShareSheetPresenter {

    /// Present a share sheet with the given activity items.
    /// - Parameters:
    ///   - items: Items to share (URLs, strings, etc.)
    ///   - completion: Called after the share sheet is dismissed
    @MainActor
    public static func present(items: [Any], completion: (() -> Void)? = nil) {
        #if os(iOS)
        presentIOS(items: items, completion: completion)
        #elseif os(macOS)
        presentMacOS(items: items, completion: completion)
        #else
        completion?() // tvOS has no share sheet.
        #endif
    }

    #if os(iOS)
    @MainActor
    private static func presentIOS(items: [Any], completion: (() -> Void)?) {
        let activityVC = UIActivityViewController(activityItems: items, applicationActivities: nil)

        activityVC.completionWithItemsHandler = { _, _, _, _ in
            completion?()
        }

        guard let presenter = activePresenter else {
            completion?()
            return
        }
        presentIOS(activityVC, from: presenter)
    }

    @MainActor
    private static var activePresenter: UIViewController? {
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let root = windowScene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return nil
        }
        var presenter = root
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        return presenter
    }

    @MainActor
    private static func presentIOS(_ controller: UIViewController, from presenter: UIViewController) {
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        presenter.present(controller, animated: true)
    }
    #endif

    #if os(macOS)
    @MainActor
    private static func presentMacOS(items: [Any], completion: (() -> Void)?) {
        guard let window = NSApplication.shared.keyWindow,
              let contentView = window.contentView else {
            completion?()
            return
        }

        let picker = NSSharingServicePicker(items: items)
        // Present from center of the window
        let rect = CGRect(
            x: contentView.bounds.midX,
            y: contentView.bounds.midY,
            width: 1, height: 1
        )
        picker.show(relativeTo: rect, of: contentView, preferredEdge: .minY)
        completion?()
    }
    #endif
}

#if os(iOS) || os(macOS)
extension ShareSheetPresenter {
    @MainActor
    static func prepareCloudPlaylistShare(target: SharedPlaylistActionTarget, deps: DependencyContainer) {
        let service = deps.cloudPlaylistService
        let toasts = deps.toastCenter
        #if os(iOS)
        guard let presenter = activePresenter else { return }
        #else
        guard let presenter = NSApplication.shared.keyWindow else { return }
        #endif

        let reportFailure: @MainActor (String?) -> Void = { message in
            toasts.show(ToastPayload(
                style: .error, iconSystemName: "exclamationmark.triangle",
                title: "Could not share playlist", message: message,
                dedupeKey: "cloud-playlist-share-error"
            ))
        }

        Task { @MainActor [weak presenter] in
            do {
                let thumbnail = await PlaylistCoverImage.shareThumbnail(of: target.id, deps: deps)
                let share = try await service.prepareShare(
                    target.id, thumbnail: thumbnail, generation: target.generation)
                guard service.generation == target.generation, let presenter else { return }
                let refresh: @MainActor () -> Void = { service.scheduleRefresh(.shareChanged) }
                #if os(iOS)
                guard presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else { return }
                let controller = PlaylistCloudSharingController(share: share, container: .default())
                controller.availablePermissions = [.allowPrivate, .allowPublic, .allowReadOnly, .allowReadWrite]
                controller.events.playlistTitle = target.title
                controller.events.thumbnail = share[CKShare.SystemFieldKey.thumbnailImageData] as? Data
                controller.events.refresh = refresh
                controller.events.onFailure = { reportFailure(nil) }
                controller.delegate = controller.events
                controller.modalPresentationStyle = .formSheet
                presentIOS(controller, from: presenter)
                #else
                guard presenter.isVisible else { return }
                guard let sharingService = NSSharingService(named: .cloudSharing) else {
                    reportFailure("iCloud sharing is unavailable.")
                    return
                }
                let provider = NSItemProvider()
                provider.registerCKShare(share, container: .default(), allowedSharingOptions: CKAllowedSharingOptions(
                    allowedParticipantPermissionOptions: .any, allowedParticipantAccessOptions: .any
                ))
                guard sharingService.canPerform(withItems: [provider]) else {
                    reportFailure("iCloud sharing is unavailable.")
                    return
                }
                PlaylistCloudSharingDelegate.perform(
                    sharingService, provider: provider, window: presenter, refresh: refresh,
                    onFailure: { reportFailure(nil) }
                )
                #endif
            } catch CloudPlaylistServiceError.couldNotConfirm {
                reportFailure("Couldn’t confirm the share. Refresh the playlist and try again.")
            } catch {
                reportFailure("Check your connection and try again.")
            }
        }
    }
}
#endif

#if os(iOS)
private final class PlaylistCloudSharingController: UICloudSharingController {
    /// The delegate is a separate object the controller keeps alive. A controller that is its own delegate
    /// forwards UIKit's private delegate calls to itself without end and overflows the stack.
    let events = PlaylistCloudSharingEvents()

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { events.refresh?() }
    }
}

private final class PlaylistCloudSharingEvents: NSObject, UICloudSharingControllerDelegate {
    var playlistTitle: String?
    var thumbnail: Data?
    var refresh: (() -> Void)?
    var onFailure: (() -> Void)?

    func itemTitle(for csc: UICloudSharingController) -> String? { playlistTitle }

    func itemThumbnailData(for csc: UICloudSharingController) -> Data? { thumbnail }

    func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: Error) {
        onFailure?()
    }

    func cloudSharingControllerDidSaveShare(_ csc: UICloudSharingController) { refresh?() }

    func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) { refresh?() }
}
#elseif os(macOS)
@MainActor
private final class PlaylistCloudSharingDelegate: NSObject, NSCloudSharingServiceDelegate {
    // AppKit holds its delegate weakly. Keep each window's operation alive until it completes.
    private static var active: [ObjectIdentifier: PlaylistCloudSharingDelegate] = [:]

    private let service: NSSharingService
    private weak var window: NSWindow?
    private let refresh: () -> Void
    private let onFailure: () -> Void

    private init(service: NSSharingService, window: NSWindow, refresh: @escaping () -> Void, onFailure: @escaping () -> Void) {
        self.service = service
        self.window = window
        self.refresh = refresh
        self.onFailure = onFailure
    }

    static func perform(
        _ service: NSSharingService, provider: NSItemProvider, window: NSWindow,
        refresh: @escaping () -> Void, onFailure: @escaping () -> Void
    ) {
        let delegate = PlaylistCloudSharingDelegate(service: service, window: window, refresh: refresh, onFailure: onFailure)
        active[ObjectIdentifier(service)] = delegate
        service.delegate = delegate
        service.perform(withItems: [provider])
    }

    func sharingService(
        _ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>
    ) -> NSWindow? { window }

    nonisolated func sharingService(_ sharingService: NSSharingService, didCompleteForItems items: [Any], error: Error?) {
        let failure = (error as NSError?).map {
            $0.domain != NSCocoaErrorDomain || $0.code != NSUserCancelledError
        } ?? false
        Task { @MainActor in
            refresh()
            if failure { onFailure() }
            Self.active.removeValue(forKey: ObjectIdentifier(service))
        }
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didStopSharing share: CKShare) {
        Task { @MainActor in refresh() }
    }
}
#endif
