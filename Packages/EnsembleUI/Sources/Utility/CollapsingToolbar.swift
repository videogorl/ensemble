import EnsembleDesignTokens
import SwiftUI
#if os(iOS)
import UIKit
#endif

@MainActor
@Observable
final class CollapsingToolbarScrollState {
    var isTitleVisible = false

    func update(header: CGRect, visibleTop: CGFloat) {
        let isVisible = header.height > 0 && header.maxY <= visibleTop
        if isTitleVisible != isVisible { isTitleVisible = isVisible }
    }
}

private struct CollapsingToolbarScrollStateKey: EnvironmentKey {
    static let defaultValue: CollapsingToolbarScrollState? = nil
}

extension EnvironmentValues {
    var collapsingToolbarScrollState: CollapsingToolbarScrollState? {
        get { self[CollapsingToolbarScrollStateKey.self] }
        set { self[CollapsingToolbarScrollStateKey.self] = newValue }
    }
}

// MARK: - Scroll Offset Title Preference Key

/// PreferenceKey that tracks the maxY position of a title element in scroll coordinates.
/// When the title scrolls above the nav bar threshold, the toolbar title appears.
struct TitleOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = min(value, nextValue())
    }
}

// MARK: - Collapsing Toolbar Title Modifier

/// Modifier that shows a toolbar title when the inline title scrolls out of view.
struct CollapsingToolbarTitleModifier: ViewModifier {
    let title: String
    let threshold: CGFloat  // maxY value below which toolbar title appears
    @Binding var showToolbarTitle: Bool

    var isEnabled: Bool = true

    func body(content: Content) -> some View {
        Group {
            if isEnabled {
                content
                    .onPreferenceChange(TitleOffsetPreferenceKey.self) { maxY in
                        let shouldShow = maxY < threshold
                        if shouldShow != showToolbarTitle {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showToolbarTitle = shouldShow
                            }
                        }
                    }
                    .modifier(CollapsingToolbarChromeModifier(title: title, isVisible: showToolbarTitle))
            } else {
                content
                    .onAppear {
                        showToolbarTitle = false
                    }
            }
        }
    }
}

private struct CollapsingTrackListTitleModifier: ViewModifier {
    let title: String
    @State private var state = CollapsingToolbarScrollState()

    func body(content: Content) -> some View {
        content
            .environment(\.collapsingToolbarScrollState, state)
            .modifier(CollapsingToolbarChromeModifier(title: title, isVisible: state.isTitleVisible))
            .animation(.easeInOut(duration: 0.2), value: state.isTitleVisible)
    }
}

private struct CollapsingDetailHeaderTitleModifier: ViewModifier {
    let title: String
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: DetailScreen<EmptyView, EmptyView>.scrollSpace)
            .collapsingToolbarTitle(title, showToolbarTitle: $isVisible)
    }
}

private struct CollapsingToolbarChromeModifier: ViewModifier {
    let title: String
    let isVisible: Bool

    func body(content: Content) -> some View {
        content
            #if os(iOS)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
            #else
        .navigationTitle("")
            #endif
            .toolbar {
                #if os(macOS)
                if isVisible {
                    ToolbarItem(placement: .principal) { toolbarTitle }
                }
                #else
                ToolbarItem(placement: .principal) {
                    toolbarTitle
                        .opacity(isVisible ? 1 : 0)
                        .accessibilityHidden(!isVisible)
                }
                #endif
            }
            #if os(iOS)
        .modifier(ToolbarBackgroundModifier(isTransparent: !isVisible))
            #endif
    }

    private var toolbarTitle: some View {
        Text(title)
            .font(EnsembleDesign.Typography.toolbarTitle)
            .lineLimit(1)
    }
}

// MARK: - Title Offset Tracker

/// Attaches a GeometryReader background to track the title's position in scroll coordinates.
struct TitleOffsetTracker: View {
    let coordinateSpace: String

    var body: some View {
        GeometryReader { geometry in
            Color.clear
                .preference(
                    key: TitleOffsetPreferenceKey.self,
                    value: geometry.frame(in: .named(coordinateSpace)).maxY
                )
        }
    }
}

// MARK: - Toolbar Background Modifier

#if os(iOS)
/// Uses SwiftUI's `.toolbarBackground` API to hide/show the nav bar background.
/// On iOS 26+ this also suppresses the Liquid Glass bar material.
private struct ToolbarBackgroundModifier: ViewModifier {
    let isTransparent: Bool

    func body(content: Content) -> some View {
        content
            .toolbarBackground(isTransparent ? .hidden : .visible, for: .navigationBar)
    }
}
#endif

// MARK: - View Extension

extension View {
    /// Adds a collapsing toolbar title that appears when the inline title scrolls out of view.
    func collapsingToolbarTitle(
        _ title: String,
        threshold: CGFloat = 0,
        showToolbarTitle: Binding<Bool>,
        isEnabled: Bool = true
    ) -> some View {
        self.modifier(CollapsingToolbarTitleModifier(
            title: title,
            threshold: threshold,
                showToolbarTitle: showToolbarTitle,
                isEnabled: isEnabled
        ))
    }

    func collapsingTrackListTitle(_ title: String) -> some View {
        modifier(CollapsingTrackListTitleModifier(title: title))
    }

    func collapsingDetailHeaderTitle(_ title: String) -> some View {
        modifier(CollapsingDetailHeaderTitleModifier(title: title))
    }

    /// Keeps top-edge content visible behind platform toolbar chrome.
    func toolbarMaterialBleed(hidesTopScrollEdgeEffect: Bool = false) -> some View {
        modifier(ToolbarMaterialBleedModifier(hidesTopScrollEdgeEffect: hidesTopScrollEdgeEffect))
    }

    /// Requests the native toolbar material without making the toolbar fully transparent.
    func toolbarMaterialBackground() -> some View {
        modifier(ToolbarMaterialBackgroundModifier())
    }

    /// Keeps artwork-backed surfaces visible behind platform toolbar chrome.
    func artworkBackedToolbarBleed(hidesTopScrollEdgeEffect: Bool = false) -> some View {
        toolbarMaterialBleed(hidesTopScrollEdgeEffect: hidesTopScrollEdgeEffect)
    }

}

private struct ToolbarMaterialBackgroundModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        #else
        content
        #endif
    }
}

private struct ToolbarMaterialBleedModifier: ViewModifier {
    let hidesTopScrollEdgeEffect: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            content
                .toolbarBackground(.hidden, for: .navigationBar)
        } else {
            phoneContent(content)
        }
        #elseif os(macOS)
        if #available(macOS 26.0, *) {
            content
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .scrollEdgeEffectStyle(.automatic, for: .top)
        } else {
            content
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        #else
        content
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private func phoneContent(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(hidesTopScrollEdgeEffect, for: .top)
        } else {
            content
        }
    }
    #endif
}
