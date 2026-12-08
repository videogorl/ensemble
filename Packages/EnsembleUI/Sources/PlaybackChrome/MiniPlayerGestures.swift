#if !os(tvOS)
import EnsembleCore
import SwiftUI

#if os(iOS)
import UIKit
#endif

private var supportsCustomMiniPlayerSwipeGestures: Bool {
    #if os(iOS)
    UIDevice.current.userInterfaceIdiom == .phone
    #else
    false
    #endif
}

struct MiniPlayerSwipeModifier: ViewModifier {
    @Environment(DependencyContainer.self) private var dependencies
    @GestureState private var isDragging = false
    @State private var finishInteraction: (@MainActor () -> Void)?

    let animation: Animation
    let onChange: (CGSize) -> Void
    let onCommit: (CGSize) -> Void
    let reset: () -> Void

    func body(content: Content) -> some View {
        if supportsCustomMiniPlayerSwipeGestures {
            content
                .gesture(
                    DragGesture()
                        .updating($isDragging) { _, isDragging, _ in isDragging = true }
                        .onChanged { value in
                            if finishInteraction == nil {
                                finishInteraction = dependencies.foregroundWorkScheduler.beginNowPlayingInteraction()
                            }
                            onChange(value.translation)
                        }
                        .onEnded { value in
                            onCommit(value.translation)
                            finishSwipe()
                        }
                )
                .onChange(of: isDragging) { _, dragging in
                    if !dragging, finishInteraction != nil { finishSwipe() }
                }
                .onDisappear {
                    finishInteraction?()
                    finishInteraction = nil
                }
        } else {
            content
        }
    }

    private func finishSwipe() {
        let finish = finishInteraction
        finishInteraction = nil
        withAnimation(animation, completionCriteria: .removed) {
            reset()
        } completion: {
            finish?()
        }
    }
}
#endif
