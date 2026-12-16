import EnsembleDesignTokens
import EnsembleCore
import CoreTransferable
import SwiftUI

public struct SearchView: View {
    @available(iOS 27.0, macOS 27.0, *)
    private struct PinnedReorderTransfer: Identifiable, Transferable {
        let id: String

        static var transferRepresentation: some TransferRepresentation {
            ProxyRepresentation(exporting: \.id)
        }
    }
    @State private var viewModel: SearchViewModel
    let nowPlayingVM: NowPlayingViewModel
    @FocusState private var isSearchFieldFocused: Bool
    private let pinnedVM: PinnedViewModel
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(MediaSourceActionPresenter.self) private var sourceActionPresenter
    @State private var isPinnedExpanded = false
    @State private var collapsesPinsAfterDrag = false
    @State private var pinDragSource: ResolvedPin?
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var libraryItemInfoRequest: LibraryItemInfoRequest?
    // Targeted singleton observation for empty/no-results states
    private let accountManager: AccountManager
    private let syncCoordinator: SyncCoordinator
    @State private var hasAnySources: Bool
    @State private var isSyncing: Bool
    @State private var hasEnabledLibrariesState: Bool
    @State private var isRestoringCloudSources: Bool
    // Targeted NVM observation: only re-evaluate on track/playlist target changes
    @State private var currentTrackId: String?
    @State private var nvmRecentPlaylistTitle: String?
    // Targeted observation: only re-evaluate when these specific values change
    private var activeDownloadTrackIdentities: Set<String> { deps.offlineDownloadService.activeDownloadTrackIdentities }
    private var availabilityGeneration: UInt64 { deps.trackAvailabilityResolver.availabilityGeneration }
    @State private var wasSearchTabActive = false
    @State private var preservesSearchChromeDuringTabExit = false
    @Environment(\.dismissSearch) private var dismissSearch
    @Environment(DependencyContainer.self) private var deps
    private let resultSection: SearchSection?

    public init(
        nowPlayingVM: NowPlayingViewModel,
        viewModel: SearchViewModel,
        pinnedVM: PinnedViewModel,
        dependencies container: DependencyContainer,
        resultSection: SearchSection? = nil
    ) {
        accountManager = container.accountManager
        syncCoordinator = container.syncCoordinator
        _viewModel = State(initialValue: viewModel)
        self.nowPlayingVM = nowPlayingVM
        self.pinnedVM = pinnedVM
        self.resultSection = resultSection
        _hasAnySources = State(initialValue: container.accountManager.hasAnySources)
        _isSyncing = State(initialValue: container.syncCoordinator.isSyncing)
        _hasEnabledLibrariesState = State(
            initialValue: !container.accountManager.enabledSources().isEmpty
        )
        _isRestoringCloudSources = State(initialValue: container.accountManager.isAwaitingCloudSources)
    }

    public var body: some View {
        let baseContent = VStack(spacing: EnsembleDesign.Spacing.none) {
            #if os(iOS)
            if resultSection == nil,
               viewModel.isAppleMusicScopeAvailable,
               isSearchFieldFocused || !viewModel.searchQuery.isEmpty {
                Picker("Search", selection: $viewModel.scope) {
                    ForEach(SearchScope.allCases, id: \.self) { scope in
                        Text(scope.rawValue).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, EnsembleDesign.Spacing.sm)
            }
            #endif

            // Content - either explore or search results
            if resultSection != nil {
                searchResultsView
            } else if viewModel.searchQuery.isEmpty {
                exploreView
            } else if viewModel.isSearching {
                loadingView
            } else if let searchError = viewModel.searchError {
                searchErrorView(searchError)
            } else if viewModel.orderedSections.isEmpty {
                noResultsView
            } else {
                searchResultsView
            }
        }
        .onReceive(viewModel.focusRequested) {
            guard shouldShowSearchChrome else { return }
            isSearchFieldFocused = true
        }
        .task {
            viewModel.start()
            await viewModel.loadExploreContentIfNeeded()
            await pinnedVM.loadPinnedItemsIfNeeded()
        }
        .miniPlayerBottomSpacing()
        .nowPlayingTrackListObservation(
            nowPlayingVM: nowPlayingVM,
            currentTrackId: $currentTrackId,
            recentPlaylistTitle: $nvmRecentPlaylistTitle
        )
        .onChange(of: accountManager.sourceConfigurationSnapshot, initial: true) { _, snapshot in
            if snapshot.hasAnySources != hasAnySources { hasAnySources = snapshot.hasAnySources }
            let enabledLibs = !snapshot.enabledSources.isEmpty
            if enabledLibs != hasEnabledLibrariesState { hasEnabledLibrariesState = enabledLibs }
        }
        .onChange(of: syncCoordinator.isSyncing, initial: true) { _, syncing in
            if syncing != isSyncing { isSyncing = syncing }
        }
        .onChange(of: accountManager.isAwaitingCloudSources, initial: true) { _, awaiting in
            if awaiting != isRestoringCloudSources { isRestoringCloudSources = awaiting }
        }
        .onChange(of: navigationCoordinator.selectedTab, initial: true) { _, tab in
            let isActive = tab == .search
            if wasSearchTabActive && !isActive {
                preservesSearchChromeDuringTabExit = true
            } else if isActive {
                preservesSearchChromeDuringTabExit = false
            }
            if isActive != wasSearchTabActive { wasSearchTabActive = isActive }
        }
        .onChange(of: shouldShowSearchChrome) { shouldShow in
            EnsembleLogger.debug(
                "🔎 SearchView search chrome active=\(shouldShow) (tabActive: \(isSearchTabActive), pathEmpty: \(isSearchPathEmpty), moreRoot: \(isMoreSearchRootActive))"
            )
            if !shouldShow {
                collapseSearchPresentation()
            }
        }
        .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: nowPlayingVM)
        .libraryItemInfoPresentation(request: $libraryItemInfoRequest)
        // Keep the search controller mounted through the native tab handoff so
        // Search does not relayout under the outgoing tab transition frame.
        .task(id: preservesSearchChromeDuringTabExit) {
            guard preservesSearchChromeDuringTabExit else { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, !isSearchTabActive else { return }
            preservesSearchChromeDuringTabExit = false
        }
        .navigationTitle(resultSection?.displayTitle ?? "Search")
        // Search chrome belongs to the active root Search screen only.
        // Leaving it attached while Search is offscreen or pushed into detail
        // leaks stale toolbar/search-controller state into other tabs/destinations.
        let content = baseContent.if(shouldShowSearchChrome) { view in
            #if os(iOS)
                view
                    .searchable(
                        text: $viewModel.searchQuery,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Songs, artists, albums, playlists"
                    )
                    .onSubmit(of: .search) {
                        viewModel.commitCurrentSearch()
                    }
            #else
                view
                    .searchable(text: $viewModel.searchQuery, prompt: "Songs, artists, albums, playlists")
                    .onSubmit(of: .search) {
                        viewModel.commitCurrentSearch()
                    }
            #endif
        }
        #if os(tvOS)
        content
        #else
        if #available(iOS 18.0, macOS 15.0, *) {
            if shouldShowSearchChrome {
                content.searchFocused($isSearchFieldFocused)
            } else {
                content
            }
        } else {
            content
        }
        #endif
    }

    private var isSearchTabActive: Bool {
        navigationCoordinator.selectedTab == .search
    }

    private var isSearchPathEmpty: Bool {
        navigationCoordinator.searchPath.isEmpty
    }

    private var isMoreSearchRootActive: Bool {
        Self.isMoreSearchRootPath(navigationCoordinator.settingsPath)
    }

    private var shouldShowSearchChrome: Bool {
        // Search chrome should be visible on both the dedicated Search tab root
        // and the More -> Search root destination.
        ((isSearchTabActive || preservesSearchChromeDuringTabExit) && isSearchPathEmpty) || isMoreSearchRootActive
    }

    private static func isMoreSearchRootPath(
        _ path: [NavigationCoordinator.Destination]
    ) -> Bool {
        guard path.count == 1 else { return false }
        if case .view(.search) = path[0] {
            return true
        }
        return false
    }

    private func handleSearchResultNavigation() {
        viewModel.commitCurrentSearch()
        collapseSearchPresentation()
    }

    private func routeSearchResult(to destination: NavigationCoordinator.Destination) {
        if EnsemblePlatformFeaturePolicy.current.usesNativeBrowse {
            handleSearchResultNavigation()
            navigationCoordinator.navigateFromExternalSearch(to: destination)
        } else {
            let tab = Self.resultNavigationTab(isMoreSearchRootActive: isMoreSearchRootActive)
            navigationCoordinator.beginRouteTransition(in: tab)
            navigationCoordinator.push(destination, in: tab)
            handleSearchResultNavigation()
        }
    }

    internal static func resultNavigationTab(isMoreSearchRootActive: Bool) -> TabItem {
        isMoreSearchRootActive ? .settings : .search
    }

    internal static func playlistDestination(
        for displayPlaylist: DisplayPlaylist
    ) -> NavigationCoordinator.Destination {
        if displayPlaylist.isMerged {
            return .mergedPlaylist(
                title: displayPlaylist.title,
                isSmart: displayPlaylist.isSmart
            )
        }
        return .playlistDetail(displayPlaylist.primaryPlaylist)
    }

    private func collapseSearchPresentation() {
        dismissSearch()
        #if !os(tvOS)
        if #available(iOS 18.0, macOS 15.0, *) {
            isSearchFieldFocused = false
        }
        #endif
    }

    // MARK: - Explore View (Empty State)

    @ViewBuilder
    private var exploreView: some View {
        if isRestoringCloudSources {
            EnsembleLibraryEmptyStateScaffold(
                title: "Start exploring your music",
                iconSystemName: EnsembleDesign.Icon.playlist,
                recovery: .restoringCloudSources,
                addSource: { navigationCoordinator.showingAddAccount = true },
                manageSources: { navigationCoordinator.openProfile() }
            )
        } else if !hasAnySources {
            EnsembleLibraryEmptyStateScaffold(
                title: "Start exploring your music",
                iconSystemName: EnsembleDesign.Icon.playlist,
                recovery: .noSources,
                addSource: { navigationCoordinator.showingAddAccount = true },
                manageSources: { navigationCoordinator.openProfile() }
            )
        } else {
            let content = ScrollView {
                VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.exploreSectionSpacing) {
                    // Recent Searches
                    if !viewModel.recentSearches.isEmpty {
                        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
                            HStack {
                                EnsembleContentSectionHeader("Recent Searches")

                                Spacer()

                                Button {
                                    viewModel.clearRecentSearches()
                                } label: {
                                    Text("Clear")
                                        .font(EnsembleDesign.Typography.stateMessage)
                                        .foregroundColor(EnsembleDesign.Color.accent)
                                }
                            }
                            .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)

                            // List for swipeActions support, with scrolling disabled
                            recentSearchesList
                                .cornerRadius(EnsembleScaffold.Discovery.recentSearchCornerRadius)
                                .padding(.horizontal)
                        }
                    }

                    // Pinned Items (always show header)
                    pinnedSection

                    // Recently Played Albums
                    if !viewModel.recentlyPlayedDisplayAlbums.isEmpty {
                        exploreSection(
                            title: "Recently Played Albums",
                            items: viewModel.recentlyPlayedDisplayAlbums,
                            id: \.id
                        ) { displayAlbum in
                            navigationCoordinator.routeLink(to: .albumDetail(displayAlbum)) {
                                MediaCard(album: displayAlbum)
                                    .albumDragExport(displayAlbum.primaryAlbum)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                albumContextMenu(for: displayAlbum)
                            }
                        }
                    }

                    // Recommended
                    if !recommendedDisplayItems.isEmpty {
                        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
                            EnsembleContentSectionHeader("Recommended for You")
                                .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)

                            LazyVGrid(columns: gridColumns, spacing: EnsembleScaffold.Discovery.gridSpacing) {
                                ForEach(recommendedDisplayItems) { item in
                                    recommendedItemCard(item)
                                }
                            }
                            .padding(.horizontal)
                        }
                    }

                    // Browse Moods (with loading state)
                    if viewModel.isLoadingExplore && viewModel.allMoods.isEmpty {
                        VStack(spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
                            ProgressView()
                                .frame(height: EnsembleScaffold.Discovery.loadingPlaceholderHeight)
                            Text("Loading moods...")
                                .font(EnsembleDesign.Typography.stateMessage)
                                .foregroundColor(EnsembleDesign.Color.secondaryText)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, EnsembleScaffold.Discovery.loadingVerticalPadding)
                    } else if !viewModel.allMoods.isEmpty {
                        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
                            EnsembleContentSectionHeader("Moods")
                                .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)

                            LazyVGrid(columns: gridColumns, spacing: EnsembleScaffold.Discovery.gridSpacing) {
                                ForEach(viewModel.allMoods) { mood in
                                    navigationCoordinator.routeLink(to: .moodTracks(mood: mood)) {
                                        MediaCard(genre: Genre(id: mood.id, key: mood.key, title: mood.title))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                        }
                    }

                    // Empty state if no explore content (excluding pinned since we always show it)
                    if viewModel.recentlyPlayedDisplayAlbums.isEmpty &&
                        viewModel.recentlyAddedDisplayAlbums.isEmpty &&
                        viewModel.recommendedItems.isEmpty &&
                        viewModel.allMoods.isEmpty &&
                        viewModel.recentSearches.isEmpty
                    {
                        emptyExploreView
                    }
                }
                .padding(.vertical)
            }
            .foregroundScrollActivity()
            .onAppear {
                pinDragSource = nil
                pinnedVM.draggingPin = nil
                pinnedVM.draggingPinId = nil
                if collapsesPinsAfterDrag {
                    isPinnedExpanded = false
                    collapsesPinsAfterDrag = false
                }
            }
            .refreshable {
                await viewModel.loadExploreContent()
            }
            .refreshCommand {
                await viewModel.loadExploreContent()
            }
            // Native reordering owns pin drops on iOS 27; a second drop target here takes them from it.
            #if os(tvOS)
            content
            #else
            if #available(iOS 27.0, macOS 27.0, *) {
                content
            } else {
                content.onDrop(
                    of: [.text],
                    delegate: PinnedGridBackgroundDropDelegate(
                        viewModel: pinnedVM,
                        begin: beginPinDrag,
                        finish: { finishPinDrag() }
                    )
                )
            }
            #endif
        }
    }

    /// Recent searches with an iOS 27 native swipe container and a List fallback.
    @ViewBuilder
    private var recentSearchesList: some View {
        let items = Array(viewModel.recentSearches.prefix(3))

        #if os(tvOS)
        // tvOS has no swipe actions; deleting a recent search comes with the TV search step.
        VStack(spacing: 0) {
            recentSearchRows(items)
        }
        .background(EnsembleDesign.Color.neutralBadge)
        #else
        if #available(iOS 27.0, macOS 27.0, watchOS 27.0, *) {
            VStack(spacing: 0) {
                recentSearchRows(items)
            }
            .background(EnsembleDesign.Color.neutralBadge)
            .swipeActionsContainer()
        } else {
            legacyRecentSearchesList(items)
        }
        #endif
    }

    @ViewBuilder
    private func recentSearchRows(_ items: [String]) -> some View {
        ForEach(items, id: \.self) { search in
            Button {
                viewModel.searchQuery = search
            } label: {
                HStack {
                    Image(systemName: EnsembleDesign.Icon.search)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                    Text(search)
                        .foregroundColor(EnsembleDesign.Color.primaryText)
                    Spacer()
                    Image(systemName: EnsembleDesign.Icon.recentSearchReuse)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .font(EnsembleDesign.Typography.rowSecondary)
                }
                .padding(.horizontal)
                .frame(height: EnsembleScaffold.Discovery.recentSearchRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            #if !os(tvOS)
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    viewModel.removeRecentSearch(search)
                } label: {
                    Label("Delete", systemImage: EnsembleDesign.Icon.delete)
                }
            }
            #endif
        }
    }

    #if !os(tvOS)
    private func legacyRecentSearchesList(_ items: [String]) -> some View {
        let listHeight = CGFloat(items.count) * EnsembleScaffold.Discovery.recentSearchRowHeight
            + EnsembleScaffold.Discovery.recentSearchExtraHeight
        let list = List {
            ForEach(items, id: \.self) { search in
                Button {
                    viewModel.searchQuery = search
                } label: {
                    HStack {
                        Image(systemName: EnsembleDesign.Icon.search)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                        Text(search)
                            .foregroundColor(EnsembleDesign.Color.primaryText)
                        Spacer()
                        Image(systemName: EnsembleDesign.Icon.recentSearchReuse)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                            .font(EnsembleDesign.Typography.rowSecondary)
                    }
                }
                .listRowBackground(EnsembleDesign.Color.neutralBadge)
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        viewModel.removeRecentSearch(search)
                    } label: {
                        Label("Delete", systemImage: EnsembleDesign.Icon.delete)
                    }
                }
            }
        }
        .listStyle(.plain)
        .frame(height: listHeight)

        return AnyView(list.scrollDisabled(true))
    }
    #endif

    private func exploreSection<T: Identifiable, ID: Hashable, Content: View>(
        title: String,
        items: [T],
        id: KeyPath<T, ID>,
        @ViewBuilder content: @escaping (T) -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            EnsembleContentSectionHeader(title)
                .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)

            LazyVGrid(columns: gridColumns, spacing: EnsembleScaffold.Discovery.gridSpacing) {
                ForEach(items, id: id) { item in
                    content(item)
                }
            }
            .padding(.horizontal)
        }
    }

    private func recommendedItemCard(_ displayItem: DisplayHubItem) -> some View {
        return Group {
            if let displayAlbum = displayItem.displayAlbum {
                navigationCoordinator.routeLink(to: .albumDetail(displayAlbum)) {
                    MediaCard(album: displayAlbum)
                        .albumDragExport(displayAlbum.primaryAlbum)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    albumContextMenu(for: displayAlbum)
                }
            } else if let displayArtist = displayItem.displayArtist {
                navigationCoordinator.routeLink(
                    to: .artistNamed(
                        name: displayArtist.name,
                        fallbackID: displayArtist.primaryArtist.id,
                        sourceKey: displayArtist.primaryArtist.sourceCompositeKey
                    )
                ) {
                    MediaCard(artist: displayArtist)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    ArtistActionsContextMenu(
                        artist: displayArtist.primaryArtist,
                        sourceArtists: displayArtist.artists,
                        nowPlayingVM: nowPlayingVM,
                        customPinAction: { isPinned in
                            if isPinned {
                                deps.pinManager.unpinAll(identities: Set(displayArtist.artists.map(\.sourceScopedID)))
                            } else {
                                deps.pinManager.pinAll(items: displayArtist.artists.map { artist in
                                    (id: artist.id, sourceKey: artist.sourceCompositeKey ?? "", type: .artist, title: displayArtist.name)
                                })
                            }
                        },
                        customIsPinned: {
                            displayArtist.artists.allSatisfy {
                                deps.pinManager.isPinned(id: $0.id, sourceKey: $0.sourceCompositeKey ?? "")
                            }
                        }
                    )
                }
            } else if let displayPlaylist = displayItem.displayPlaylist {
                navigationCoordinator.routeLink(to: .playlist(for: displayPlaylist)) {
                    MediaCard(playlist: displayPlaylist)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    PlaylistActionsContextMenu(
                        playlist: displayPlaylist.primaryPlaylist,
                        nowPlayingVM: nowPlayingVM,
                        onGetInfo: {
                            libraryItemInfoRequest = .playlist(displayPlaylist.primaryPlaylist)
                        },
                        presentPlaylistPicker: { playlistActionRequest = $0 }
                    )
                }
            }
        }
    }

    // MARK: - Pinned Section

    /// Collapsible pinned items grid — shows 6 by default, all when expanded
    /// Always shows header with empty state message when no pins exist
    private var pinnedSection: some View {
        let displayItems = isPinnedExpanded
            ? pinnedVM.resolvedPins
            : Array(pinnedVM.resolvedPins.prefix(6))

        return VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            // Section header with expand/collapse chevron
            Button {
                withAnimation {
                    isPinnedExpanded.toggle()
                }
            } label: {
                HStack {
                    Text("Pinned")
                        .font(EnsembleDesign.Typography.sectionTitle)
                        .foregroundColor(EnsembleDesign.Color.primaryText)

                    Spacer()

                    if pinnedVM.resolvedPins.count > 6 {
                        Image(systemName: isPinnedExpanded ? EnsembleDesign.Icon.chevronUp : EnsembleDesign.Icon.chevronDown)
                            .font(EnsembleDesign.Typography.stateMessage)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal)

            if pinnedVM.resolvedPins.isEmpty {
                // Empty state message
                Text("Pin your favorite playlists, artists, and albums for quick access.")
                    .font(EnsembleDesign.Typography.stateMessage)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
                    .padding(.horizontal)
            } else {
                #if os(tvOS)
                legacyPinnedGrid(displayItems)
                #else
                if #available(iOS 27.0, macOS 27.0, *) {
                    nativePinnedGrid(displayItems)
                } else {
                    legacyPinnedGrid(displayItems)
                }
                #endif
            }
        }
    }

    #if !os(tvOS)
    @available(iOS 27.0, macOS 27.0, *)
    private func nativePinnedGrid(_ displayItems: [ResolvedPin]) -> some View {
        let items = displayItems.map { PinnedReorderTransfer(id: $0.id) }

        return LazyVGrid(columns: gridColumns, spacing: EnsembleScaffold.Discovery.gridSpacing) {
            ForEach(items) { item in
                VStack(spacing: 0) {
                    if let pin = pinnedVM.resolvedPins.first(where: { $0.id == item.id }) {
                        pinnedItemCard(pin, usesNativeReordering: true)
                    }
                }
            }
            .reorderable()
        }
        .reorderContainer(for: PinnedReorderTransfer.self) { difference in
            let destinationID: String?
            switch difference.destination.position {
            case let .before(id):
                destinationID = id
            case .end:
                destinationID = nil
            }
            pinnedVM.move(itemIDs: difference.sources, before: destinationID)
            finishPinDrag(persistsOrder: false)
        }
        .dragContainer(for: PinnedReorderTransfer.self) { draggedID -> [PinnedReorderTransfer] in
            guard let pin = pinnedVM.resolvedPins.first(where: { $0.id == draggedID }) else { return [] }
            // Lifting a pin asks for this payload even when the press ends in the context menu, so the
            // dragging state starts only once the session is moving and always ends with the session.
            pinDragSource = pin
            return [PinnedReorderTransfer(id: draggedID)]
        }
        .onDragSessionUpdated { session in
            switch session.phase {
            case .active:
                beginPinDrag()
            case .ended, .dataTransferCompleted:
                finishPinDrag(persistsOrder: false)
            default:
                break
            }
        }
        .padding(.horizontal)
    }
    #endif

    private func legacyPinnedGrid(_ displayItems: [ResolvedPin]) -> some View {
        LazyVGrid(columns: gridColumns, spacing: EnsembleScaffold.Discovery.gridSpacing) {
            ForEach(displayItems) { pin in
                pinnedItemCard(pin)
            }
        }
        .padding(.horizontal)
    }

    #if !os(tvOS)
    /// Background drop delegate to ensure dragging state is cleared even if dropped outside an item
    private struct PinnedGridBackgroundDropDelegate: DropDelegate {
        let viewModel: PinnedViewModel
        let begin: () -> Void
        let finish: () -> Void

        func dropEntered(info _: DropInfo) {
            begin()
            // Restore dragging ID if we entered the background while dragging
            if let draggingPin = viewModel.draggingPin {
                withAnimation(.spring()) {
                    viewModel.draggingPinId = draggingPin.id
                }
            }
        }

        func performDrop(info _: DropInfo) -> Bool {
            finish()
            return true
        }

        func dropUpdated(info _: DropInfo) -> DropProposal? {
            return DropProposal(operation: .move)
        }

        func dropExited(info _: DropInfo) {
            // Safety cleanup
            withAnimation(.spring()) {
                viewModel.draggingPinId = nil
            }
        }
    }

    #endif

    /// Renders the appropriate route-owned card for a resolved pin.
    @ViewBuilder
    private func pinnedItemCard(_ pin: ResolvedPin, usesNativeReordering: Bool = false) -> some View {
        switch pin {
        case let .album(album, _):
            navigationCoordinator.routeLink(to: .albumDetail(.single(album))) {
                pinnedItemCardLabel(
                    MediaCard(album: album),
                    pin: pin,
                    usesNativeReordering: usesNativeReordering
                )
            }
            .buttonStyle(.plain)
        case let .mergedAlbum(displayAlbum, _):
            navigationCoordinator.routeLink(to: .albumDetail(displayAlbum)) {
                pinnedItemCardLabel(
                    MediaCard(album: displayAlbum),
                    pin: pin,
                    usesNativeReordering: usesNativeReordering
                )
            }
            .buttonStyle(.plain)
        case let .artist(artist, _):
            navigationCoordinator.routeLink(to: .artistDetail(artist)) {
                pinnedItemCardLabel(MediaCard(artist: artist), pin: pin, usesNativeReordering: usesNativeReordering)
            }
            .buttonStyle(.plain)
        case let .mergedArtist(displayArtist, _):
            navigationCoordinator.routeLink(to: .displayArtist(id: displayArtist.id)) {
                pinnedItemCardLabel(
                    MediaCard(artist: displayArtist),
                    pin: pin,
                    usesNativeReordering: usesNativeReordering
                )
            }
            .buttonStyle(.plain)
        case let .playlist(playlist, _):
            // Opens as the playlist list shows it: merged with its same-named copies when merging is on.
            navigationCoordinator.routeLink(to: playlist.cloudPlaylistID.map { .cloudPlaylist(id: $0) }
                ?? .playlist(id: playlist.id, sourceKey: playlist.sourceCompositeKey)) {
                pinnedItemCardLabel(
                    MediaCard(playlist: playlist, status: deps.cloudPlaylistService.joinedStatusText(for: playlist))
                        .sharedPlaylistMenu(playlist, nowPlayingVM: nowPlayingVM),
                    pin: pin,
                    usesNativeReordering: usesNativeReordering
                )
            }
            .buttonStyle(.plain)
        case let .mergedPlaylist(displayPlaylist, _):
            navigationCoordinator.routeLink(
                to: .mergedPlaylist(title: displayPlaylist.title, isSmart: displayPlaylist.isSmart)
            ) {
                pinnedItemCardLabel(
                    MediaCard(playlist: displayPlaylist),
                    pin: pin,
                    usesNativeReordering: usesNativeReordering
                )
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func pinnedItemCardLabel<Content: View>(
        _ content: Content,
        pin: ResolvedPin,
        usesNativeReordering: Bool
    ) -> some View {
        let label = content
            .contextMenu {
                Button(role: .destructive) {
                    pinnedVM.unpinAll(pin)
                } label: {
                    Label("Unpin", systemImage: EnsembleDesign.Icon.unpin)
                }
                MediaMenuInfoSections.pinned(pin, among: [], deps: deps)
            }
            .prefetchingMenuStats { .pinned(pin, among: [], deps: $0) }
            .opacity(pinnedVM.draggingPinId == pin.id ? 0.1 : 1.0)
            .accessibilityIdentifier("search.pin.\(pin.id)")

        #if os(tvOS)
        label
        #else
        if usesNativeReordering {
            label
        } else {
            label.onDrag {
                pinDragSource = pin
                return NSItemProvider(object: pin.pinnedItem.id as NSString)
            }
            .onDrop(
                of: [.text],
                delegate: PinnedDropDelegate(
                    item: pin,
                    viewModel: pinnedVM,
                    begin: beginPinDrag,
                    finish: { finishPinDrag() }
                )
            )
        }
        #endif
    }

    #if !os(tvOS)
    /// Delegate for handling interactive grid reordering
    private struct PinnedDropDelegate: DropDelegate {
        let item: ResolvedPin
        let viewModel: PinnedViewModel
        let begin: () -> Void
        let finish: () -> Void

        func dropEntered(info _: DropInfo) {
            begin()
            // Restore dragging state if we entered an item while dragging
            if let draggingPin = viewModel.draggingPin {
                withAnimation(.spring()) {
                    viewModel.draggingPinId = draggingPin.id
                }

                if draggingPin.id != item.id {
                    viewModel.move(draggingItem: draggingPin, toTarget: item)
                }
            }
        }

        func dropUpdated(info _: DropInfo) -> DropProposal? {
            return DropProposal(operation: .move)
        }

        func performDrop(info _: DropInfo) -> Bool {
            finish()
            return true
        }
    }
    #endif

    private func beginPinDrag() {
        guard pinnedVM.draggingPin == nil, let pinDragSource else { return }
        collapsesPinsAfterDrag = !isPinnedExpanded
        pinnedVM.draggingPin = pinDragSource
        pinnedVM.draggingPinId = pinDragSource.id
        if collapsesPinsAfterDrag {
            withAnimation(.spring()) {
                isPinnedExpanded = true
            }
        }
    }

    private func finishPinDrag(persistsOrder: Bool = true) {
        if persistsOrder {
            pinnedVM.persistOrder()
        }
        pinnedVM.draggingPin = nil
        pinnedVM.draggingPinId = nil
        pinDragSource = nil
        if collapsesPinsAfterDrag {
            withAnimation(.spring()) {
                isPinnedExpanded = false
                collapsesPinsAfterDrag = false
            }
        }
    }

    private var emptyExploreView: some View {
        EnsembleLibraryEmptyStateScaffold(
            title: "Start exploring your music",
            iconSystemName: EnsembleDesign.Icon.playlist,
            recovery: exploreEmptyRecovery,
            addSource: { navigationCoordinator.showingAddAccount = true },
            manageSources: { navigationCoordinator.openProfile() }
        )
    }

    private var exploreEmptyRecovery: EnsembleLibraryEmptyStateScaffold.Recovery {
        if isRestoringCloudSources {
            return .restoringCloudSources
        }
        if usesLibrarySyncRecovery {
            return .syncing
        }
        if !hasEnabledLibrariesState {
            return .noEnabledLibraries
        }
        return .empty(message: "Start typing to search your library")
    }

    // MARK: - Search Results View

    @ViewBuilder
    private var searchResultsView: some View {
        if resultSection == .songs {
            songsResultsSection
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundScrollActivity()
        } else {
            mixedOrExpandedResults
        }
    }

    private var mixedOrExpandedResults: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.sectionSpacing) {
                ForEach(resultSection.map { [$0] } ?? viewModel.orderedSections, id: \.self) { section in
                    searchResultSection(for: section)
                }
            }
            .padding(.vertical)
        }
        .foregroundScrollActivity()
    }

    @ViewBuilder
    private func searchResultSection(for section: SearchSection) -> some View {
        switch section {
        case .artists:
            if !viewModel.displayArtistResults.isEmpty {
                compactSection(
                    section: .artists,
                    title: "Artists",
                    count: viewModel.displayArtistResults.count,
                    items: displayedResults(viewModel.displayArtistResults)
                ) { displayArtist in
                    Button {
                        routeSearchResult(to: .artistDetail(displayArtist.primaryArtist))
                    } label: {
                        CompactArtistRow(displayArtist: displayArtist)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if displayArtist.isMerged {
                            MergedArtistHiddenContextMenu(displayArtist: displayArtist)
                        } else {
                            ArtistActionsContextMenu(artist: displayArtist.primaryArtist, nowPlayingVM: nowPlayingVM)
                        }
                    }
                }
            }

        case .albums:
            if !viewModel.displayAlbumResults.isEmpty {
                compactSection(
                    section: .albums,
                    title: "Albums",
                    count: viewModel.displayAlbumResults.count,
                    items: displayedResults(viewModel.displayAlbumResults)
                ) { displayAlbum in
                    Button {
                        routeSearchResult(to: .albumDetail(displayAlbum))
                    } label: {
                        CompactAlbumRow(displayAlbum: displayAlbum)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        albumContextMenu(for: displayAlbum)
                    }
                }
            }

        case .playlists:
            if !viewModel.displayPlaylistResults.isEmpty {
                compactSection(
                    section: .playlists,
                    title: "Playlists",
                    count: viewModel.displayPlaylistResults.count,
                    items: displayedResults(viewModel.displayPlaylistResults)
                ) { displayPlaylist in
                    Button {
                        routeSearchResult(
                            to: Self.playlistDestination(for: displayPlaylist)
                        )
                    } label: {
                        CompactPlaylistRow(displayPlaylist: displayPlaylist)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        playlistContextMenu(for: displayPlaylist)
                    }
                }
            }

        case .songs:
            if !viewModel.trackResults.isEmpty {
                songsResultsSection
            }
        }
    }

    private var songsResultsSection: some View {
        let tracks = limitedTrackResults
        let expanded = resultSection == .songs
        let height: CGFloat? = expanded ? nil : CGFloat(tracks.count) * TrackListLayoutMetrics.defaultRowHeight

        return VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.md) {
            if resultSection == nil {
                HStack {
                    Text("Songs (\(viewModel.trackResults.count))")
                        .font(EnsembleDesign.Typography.detailSubtitle.weight(.bold))

                    showAllButton(for: .songs, count: viewModel.trackResults.count)
                }
                .padding(.horizontal)
            }

            TrackListHost(
                tracks: tracks,
                configuration: NativeTrackListConfiguration(
                    managesOwnScrolling: expanded,
                    bottomContentInset: expanded ? TrackListLayoutMetrics.miniPlayerBottomSpacing : 0,
                    currentTrackId: currentTrackId,
                    availabilityGeneration: availabilityGeneration,
                    activeDownloadTrackIdentities: activeDownloadTrackIdentities,
                    interactionModel: trackInteractionModel
                )
            ) { track, _ in
                playSearchResult(track)
            }
            .frame(height: height)
        }
    }

    private var limitedTrackResults: [Track] {
        displayedResults(viewModel.trackResults)
    }

    private func displayedResults<T>(_ results: [T]) -> [T] {
        resultSection == nil ? Array(results.prefix(5)) : results
    }

    private var trackInteractionModel: TrackRowInteractionModel {
        .nowPlayingActions(
            nowPlayingVM: nowPlayingVM,
            deps: deps,
            navigationCoordinator: navigationCoordinator,
            recentPlaylistTitle: nvmRecentPlaylistTitle,
            mutationCandidates: viewModel.mutationCandidates(for:),
            sourceActionPresenter: sourceActionPresenter
        ) { tracks in
            presentPlaylistPicker(with: tracks)
        } onGetInfo: { track in
            libraryItemInfoRequest = .track(track)
        }
    }

    private func playSearchResult(_ track: Track) {
        handleSearchResultNavigation()
        if let index = viewModel.trackResults.firstIndex(where: { $0.playbackIdentity == track.playbackIdentity }) {
            nowPlayingVM.play(tracks: viewModel.trackResults, startingAt: index)
        }
    }

    private func presentPlaylistPicker(with tracks: [Track]) {
        playlistActionRequest = PlaylistActionPresentationHost.request(for: tracks)
    }

    private func albumContextMenu(for displayAlbum: DisplayAlbum) -> some View {
        let album = displayAlbum.primaryAlbum
        return AlbumActionsContextMenu(
            album: album,
            sourceAlbums: displayAlbum.albums,
            nowPlayingVM: nowPlayingVM,
            presentPlaylistPicker: { tracks, title in
                playlistActionRequest = PlaylistActionPresentationHost.request(for: tracks, title: title)
            },
            onGetInfo: {
                libraryItemInfoRequest = .album(album)
            },
            customPinAction: { isPinned in
                if isPinned {
                    deps.pinManager.unpinAll(identities: Set(displayAlbum.albums.map(\.sourceScopedID)))
                } else {
                    deps.pinManager.pinAll(items: displayAlbum.albums.map { album in
                        (id: album.id, sourceKey: album.sourceCompositeKey ?? "", type: .album, title: displayAlbum.title)
                    })
                }
            },
            customIsPinned: {
                displayAlbum.albums.allSatisfy {
                    deps.pinManager.isPinned(id: $0.id, sourceKey: $0.sourceCompositeKey ?? "")
                }
            }
        )
    }

    @ViewBuilder
    private func playlistContextMenu(for displayPlaylist: DisplayPlaylist) -> some View {
        if displayPlaylist.isMerged {
            MergedPlaylistActionsContextMenu(
                displayPlaylist: displayPlaylist,
                nowPlayingVM: nowPlayingVM,
                toastNamespace: "search-merged-playlist-menu",
                context: .search,
                onGetInfo: { libraryItemInfoRequest = .playlist(displayPlaylist.primaryPlaylist, sources: displayPlaylist.playlists) },
                presentPlaylistPicker: { playlistActionRequest = $0 }
            )
        } else {
            let playlist = displayPlaylist.primaryPlaylist
            PlaylistActionsContextMenu(
                playlist: playlist,
                nowPlayingVM: nowPlayingVM,
                toastNamespace: "search-playlist-menu",
                onGetInfo: {
                    libraryItemInfoRequest = .playlist(playlist)
                },
                presentPlaylistPicker: { playlistActionRequest = $0 }
            )
        }
    }

    private func compactSection<T: Identifiable, Content: View>(
        section: SearchSection,
        title: String,
        count: Int,
        items: [T],
        @ViewBuilder content: @escaping (T) -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.md) {
            if resultSection == nil {
                HStack {
                    Text("\(title) (\(count))")
                        .font(EnsembleDesign.Typography.detailSubtitle.weight(.bold))

                    showAllButton(for: section, count: count)
                }
                .padding(.horizontal)
            }

            LazyVStack(spacing: EnsembleDesign.Spacing.none) {
                ForEach(items.indices, id: \.self) { index in
                    content(items[index])

                    if index < items.count - 1 {
                        Divider()
                            .padding(.leading, TrackListLayoutMetrics.artworkLeadingInset)
                    }
                }
            }
            .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)
        }
    }

    @ViewBuilder
    private func showAllButton(for section: SearchSection, count: Int) -> some View {
        if resultSection == nil, count > 5 {
            Spacer()

            Button("Show All") {
                routeSearchResult(to: .searchResults(section: section))
            }
            .font(EnsembleDesign.Typography.rowSecondary.weight(.semibold))
        }
    }

    // MARK: - Loading & Empty States

    private var loadingView: some View {
        EnsembleStateScaffold(kind: .loading, title: "Searching…")
    }

    private func searchErrorView(_ message: String) -> some View {
        EnsembleStateScaffold(
            kind: .error,
            title: "Unable to Search",
            message: message
        ) {
            Button {
                viewModel.retrySearch()
            } label: {
                EnsembleStateActionLabel("Retry", systemImage: EnsembleDesign.Icon.retry)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var noResultsView: some View {
        if isRestoringCloudSources || !hasAnySources || usesLibrarySyncRecovery || !hasEnabledLibrariesState {
            EnsembleLibraryEmptyStateScaffold(
                title: "No Results",
                iconSystemName: EnsembleDesign.Icon.musicNote,
                recovery: noResultsRecovery,
                addSource: { navigationCoordinator.showingAddAccount = true },
                manageSources: { navigationCoordinator.openProfile() }
            )
        } else {
            EnsembleStateScaffold(
                kind: .empty,
                title: "No Results",
                message: "Try a different search term",
                iconSystemName: EnsembleDesign.Icon.musicNote
            )
        }
    }

    private var noResultsRecovery: EnsembleLibraryEmptyStateScaffold.Recovery {
        if isRestoringCloudSources {
            return .restoringCloudSources
        }
        if !hasAnySources {
            return .noSources
        }
        if usesLibrarySyncRecovery {
            return .syncing
        }
        if !hasEnabledLibrariesState {
            return .noEnabledLibraries
        }
        return .empty(message: "Try a different search term")
    }

    // MARK: - Grid Configuration

    private var gridColumns: [GridItem] {
        AlbumCardLayoutMetrics.compact.gridColumns
    }

    private var usesLibrarySyncRecovery: Bool {
        viewModel.scope == .library && isSyncing
    }

    private var recommendedDisplayItems: [DisplayHubItem] {
        DisplayHubItem.group(
            viewModel.recommendedItems.filter { item in
            item.album != nil || item.artist != nil || item.playlist != nil
            },
            preferences: deps.settingsManager.mergingPreferences
        )
    }
}
