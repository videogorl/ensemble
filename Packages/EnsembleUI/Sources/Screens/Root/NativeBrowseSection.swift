import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct NativeBrowseSection<Sidebar: View, FallbackDetail: View>: View {
    /// The browse tab whose list fills the middle column; nil for single-pane sections.
    let tab: TabItem?
    let sidebar: Sidebar
    let fallbackDetail: FallbackDetail
    /// The window title for a single-pane section, whose empty middle column owns the title item.
    var singlePaneTitle = ""
    let nowPlayingVM: NowPlayingViewModel
    let viewModels: RootScreenModels
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Binding var rootSelection: SidebarSelection?
    @Binding var artist: DisplayArtist?
    @Binding var genre: DisplayGenre?
    @Binding var playlist: DisplayPlaylist?
    @Binding var columnVisibility: NavigationSplitViewVisibility
    @State private var compactColumn: NavigationSplitViewColumn = .content

    private struct BrowseSelection: Equatable {
        let tab: TabItem?
        let id: String?
    }

    var body: some View {
        columns
        .onChange(of: BrowseSelection(tab: tab, id: selectedID)) { previous, current in
            guard let tab, rootSelection == .library(tab) else { return }
            // A new item replaces this tab's detail; a tab switch restores its path.
            if previous.tab == current.tab {
                navigationCoordinator.setPath([], for: tab)
            }
            compactColumn = current.id == nil && navigationCoordinator.pathSnapshot(for: tab).isEmpty
                ? .content : .detail
        }
        .onChange(of: detailPathCount) { _, count in
            if let tab, rootSelection == .library(tab), count > 0 {
                compactColumn = .detail
            }
        }
        .onAppear {
            if selectedID != nil || detailPathCount > 0 {
                compactColumn = .detail
            }
        }
    }

    private var detailPathCount: Int {
        tab.map { navigationCoordinator.pathSnapshot(for: $0).count } ?? 0
    }

    /// One permanent three-column split: single-pane sections give the middle
    /// column zero width instead of swapping to a two-column container.
    private var columns: some View {
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
            sidebar
        } content: {
            if tab != nil {
                selectionColumn
                    .rootPage()
                    .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 360)
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #elseif os(macOS)
                    // The title item keeps a ~160 pt minimum, which pushes the
                    // list's buttons past a 240 pt column into the detail.
                    .toolbar(removing: .title)
                    .environment(\.isBrowseListColumn, true)
                    #endif
            } else {
                Color.clear
                    .navigationSplitViewColumnWidth(0)
                    .navigationTitle(singlePaneTitle)
            }
        } detail: {
            detailColumn
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var selectedID: String? {
        switch tab {
        case .artists: return artist?.id
        case .genres: return genre?.id
        case .playlists: return playlist?.id
        default: return nil
        }
    }

    @ViewBuilder
    private var selectionColumn: some View {
        switch tab {
        case .artists:
            ArtistsView(libraryVM: viewModels.library, nowPlayingVM: nowPlayingVM,
                        presentationMode: .selectionColumn, selectedArtist: $artist)
        case .genres:
            GenresView(libraryVM: viewModels.library, nowPlayingVM: nowPlayingVM,
                       presentationMode: .selectionColumn, selectedGenre: $genre)
        case .playlists:
            PlaylistsView(nowPlayingVM: nowPlayingVM, viewModel: viewModels.playlists,
                          presentationMode: .selectionColumn, selectedPlaylist: $playlist)
        default: EmptyView()
        }
    }

    @ViewBuilder
    private var detailColumn: some View {
        if let tab {
            detailStack(for: tab)
                #if os(macOS)
                // The list beside this stack owns the window's one toolbar search.
                // Constant per branch, so a leaving page never flips its search.
                .environment(\.isBesideBrowseList, true)
                #endif
        } else {
            fallbackDetail
        }
    }

    private func detailStack(for tab: TabItem) -> some View {
        NavigationStack(path: navigationCoordinator.pathBinding(for: tab, isActive: { rootSelection == .library(tab) && !navigationCoordinator.routesHiddenTabsThroughMore })) {
            detailRoot(for: tab)
                .rootPage()
                .navigationDestination(for: NavigationCoordinator.Destination.self) { destination in
                    NavigationDestinationFactory.destinationContent(
                        for: destination, nowPlayingVM: nowPlayingVM, viewModels: viewModels
                    )
                    .rootPage()
                    #if os(macOS)
                    // Pushed pages miss the stack's environment; a second toolbar
                    // search here crashes the window's NSToolbar.
                    .environment(\.isBesideBrowseList, true)
                    .navigationBarBackButtonHidden(true)
                    .toolbar {
                        ToolbarItem {
                            Button("Back", systemImage: EnsembleDesign.Icon.back) {
                                navigationCoordinator.setPath(
                                    Array(navigationCoordinator.pathSnapshot(for: tab).dropLast()), for: tab)
                            }
                            .keyboardShortcut("[", modifiers: .command)
                        }
                    }
                    #endif
                }
        }
    }

    @ViewBuilder
    private func detailRoot(for tab: TabItem) -> some View {
        switch tab {
        case .artists:
            if let artist {
                NavigationDestinationFactory.selectionDetail(artist: artist, nowPlayingVM: nowPlayingVM, viewModels: viewModels)
            } else {
                LargeScreenPlaceholderView(systemImage: tab.systemImage, title: "Select an Artist")
            }
        case .genres:
            if let genre {
                NavigationDestinationFactory.selectionDetail(genre: genre, nowPlayingVM: nowPlayingVM, viewModels: viewModels)
            } else {
                LargeScreenPlaceholderView(systemImage: tab.systemImage, title: "Select a Genre")
            }
        case .playlists:
            if let playlist {
                NavigationDestinationFactory.selectionDetail(playlist: playlist, nowPlayingVM: nowPlayingVM, viewModels: viewModels)
            } else {
                LargeScreenPlaceholderView(systemImage: tab.systemImage, title: "Select a Playlist")
            }
        default:
            NavigationDestinationFactory.tabContent(for: tab, nowPlayingVM: nowPlayingVM, viewModels: viewModels)
        }
    }
}

private struct NativeBrowseScrollPositionKey: EnvironmentKey {
    static var defaultValue: Binding<String?> { .constant(nil) }
}

extension EnvironmentValues {
    var nativeBrowseScrollPosition: Binding<String?> {
        get { self[NativeBrowseScrollPositionKey.self] }
        set { self[NativeBrowseScrollPositionKey.self] = newValue }
    }
}

/// Keeps native scroll state alive above the replaceable two/three-column roots.
struct NativeBrowseScrollState<Content: View>: View {
    let tab: TabItem?
    @ViewBuilder var content: Content
    @State private var positions: [TabItem: String] = [:]

    var body: some View {
        content.environment(\.nativeBrowseScrollPosition, Binding(
            get: { tab.flatMap { positions[$0] } },
            set: { if let tab, let id = $0 { positions[tab] = id } }
        ))
    }
}

struct NativeBrowseScrollView<Content: View>: View {
    @Environment(\.nativeBrowseScrollPosition) private var position
    @State private var hasRestoredPosition = false
    @ViewBuilder var content: Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    content
                }
                .scrollTargetLayout()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollPosition(id: position, anchor: .top)
            .restoringScrollPosition { restore(with: proxy) }
            .foregroundScrollActivity()
        }
    }
}

private extension NativeBrowseScrollView {
    func restore(with proxy: ScrollViewProxy) {
        guard !hasRestoredPosition else { return }
        hasRestoredPosition = true
        if let id = position.wrappedValue {
            proxy.scrollTo(id, anchor: .top)
        }
    }
}

private extension View {
    /// iOS 18+ restores once the scroll view reports laid-out content; iOS 17 restores on appear.
    @ViewBuilder
    func restoringScrollPosition(_ restore: @escaping () -> Void) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            onScrollGeometryChange(for: CGSize.self) { $0.contentSize } action: { _, size in
                if size.height > 0 { restore() }
            }
        } else {
            onAppear(perform: restore)
        }
    }
}

/// Register the root region; the shared chrome owner excludes the app sidebar.
struct NativeBrowseChrome: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            GeometryReader { proxy in
                RootChromeFrameRegistrationView(
                    bottomPadding: TrackListLayoutMetrics.detailMiniPlayerBottomLift(
                        safeAreaBottom: proxy.safeAreaInsets.bottom
                    ),
                    showsMiniPlayer: true,
                    priority: 30_000,
                    ownsContentFrame: true
                )
            }
        }
    }
}
