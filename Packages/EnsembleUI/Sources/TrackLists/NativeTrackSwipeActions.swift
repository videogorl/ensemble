#if os(iOS)
import EnsembleCore
import SwiftUI
import UIKit

@MainActor
enum NativeTrackSwipeActions {
    static func make(
        from configured: [TrackSwipeAction?],
        track: Track,
        model: @escaping () -> TrackRowInteractionModel?,
        toastCenter: ToastCenter,
        dedupeNamespace: String
    ) -> [UIContextualAction] {
        guard track.isLibraryAvailable, let initialModel = model() else { return [] }
        let initialActions = initialModel.resolve(for: track)
        let isFavorited = initialActions.isFavorited
        return configured.compactMap { candidate in
            guard let action = candidate, TrackActionPresentation.isSupported(action, resolvedActions: initialActions)
            else {
                return nil
            }
            let contextual = UIContextualAction(
                style: .normal,
                title: TrackActionPresentation.title(for: action, isFavorited: isFavorited)
            ) { _, _, completion in
                guard let currentModel = model() else {
                    completion(false)
                    return
                }
                let resolved = currentModel.resolve(for: track)
                guard TrackActionPresentation.isSupported(action, resolvedActions: resolved) else {
                    completion(false)
                    return
                }
                if action == .favoriteToggle {
                    toastCenter.show(
                        TrackActionPresentation.favoriteLoadingToast(
                            for: track, willFavorite: !resolved.isFavorited, dedupeNamespace: dedupeNamespace
                        ))
                }
                TrackActionPresentation.execute(action, resolvedActions: resolved)
                if let toast = TrackActionPresentation.confirmationToast(
                    for: action, track: track, dedupeNamespace: dedupeNamespace
                ) {
                    toastCenter.show(toast)
                }
                completion(true)
            }
            contextual.backgroundColor = UIColor(TrackActionPresentation.tint(for: action, isFavorited: isFavorited))
            contextual.image = UIImage(
                systemName: TrackActionPresentation.systemImage(for: action, isFavorited: isFavorited))
            return contextual
        }
    }
}
#endif
