import EnsembleDesignTokens
import EnsembleCore
import Combine
import SwiftUI

private enum PlaylistMutationEvent {
    case deletionStarted(playlistIdentity: String)
    case deletionSucceeded(playlistIdentity: String)
    case deletionFailed(playlistIdentity: String)
    case renameStarted(playlistIdentity: String, newTitle: String)
    case renameSucceeded(playlistIdentity: String, newTitle: String)
    case renameFailed(playlistIdentity: String)

    private static let notificationName = Notification.Name("playlistMutationEvent")

    static var publisher: AnyPublisher<PlaylistMutationEvent, Never> {
        NotificationCenter.default.publisher(for: notificationName)
            .compactMap { $0.object as? PlaylistMutationEvent }
            .eraseToAnyPublisher()
    }

    func post() {
        NotificationCenter.default.post(name: Self.notificationName, object: self)
    }
}

/// What the New Playlist controls offer. The Shared Playlist options are hidden when iCloud can't hold them
/// (signed out, iCloud Sync off, no CloudKit) and disabled while the account check is unfinished.
private struct PlaylistCreateOptions {
    /// Offer a source playlist. Without sources it is hidden, unless Shared Playlists are hidden too (the sheet then explains).
    let offersSource: Bool
    let offersShared: Bool
    /// The account generation under which the Shared Playlist control was shown.
    let sharedGeneration: Int?

    @MainActor
    init(hasSources: Bool, service: CloudPlaylistService) {
        offersShared = service.editBlockedReason() == nil
        sharedGeneration = offersShared ? service.generation : nil
        offersSource = hasSources || !offersShared
    }
}

struct PlaylistBrowseControls: View {
    @Bindable var viewModel: PlaylistViewModel
    fileprivate let options: PlaylistCreateOptions
    let onNewPlaylist: () -> Void
    let onNewShared: (Int) -> Void

    var body: some View {
        PlaylistsNewButton(options: options, onNewPlaylist: onNewPlaylist, onNewShared: onNewShared)
        EnsembleBrowseSortMenu(
            model: viewModel,
            options: PlaylistSortOption.allCases,
            option: \.playlistSortOption,
            filterOptions: \.filterOptions,
            toggles: [("Shared Playlists Only", $viewModel.filterOptions.showsSharedPlaylistsOnly)],
            grouping: EnsembleBrowseGrouping(
                "Group By",
                options: PlaylistGrouping.allCases.map { ($0.title, $0) },
                selection: $viewModel.filterOptions.groupBy
            )
        )
        .accessibilityLabel("Sort Playlists")
    }
}

public struct PlaylistsView: View {
    public enum PresentationMode: Equatable {
        case compactRoot
        case selectionColumn
    }

    @State private var viewModel: PlaylistViewModel
    let nowPlayingVM: NowPlayingViewModel
    private let presentationMode: PresentationMode
    private let externalSelectedPlaylist: Binding<DisplayPlaylist?>?
    @State private var localSelectedPlaylist: DisplayPlaylist?
    @State private var cloudSurfaceID = UUID()
    /// Whether a pushed page or another tab covers this list, and the Shared Playlist account generation it saw then.
    @State private var isCovered = false
    @State private var coveredGeneration: Int?
    @State private var pendingDeletionPlaylistIdentities: Set<String> = []
    @State private var playlistPendingSwipeDelete: Playlist?
    @State private var playlistForEditSheet: Playlist?
    @State private var libraryItemInfoRequest: LibraryItemInfoRequest?
    @State private var renamePushPlaylists: [Playlist] = []
    @State private var renamePushPlaylistTitle = ""
    @State private var sharedRenaming: SharedPlaylistActionTarget?
    @State private var sharedDeleting: SharedPlaylistActionTarget?
    @State private var sharedLeaving: SharedPlaylistActionTarget?
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var sourceCreate: SourceCreateRequest?
    @State private var sharedCreate: SharedCreateRequest?
    @State private var sharedCreateName = ""
    @State private var isCreatingShared = false
    // Frozen during a server refresh so partial projections can't drop rows or clear the selection.
    @State private var cachedDisplayedPlaylists: [DisplayPlaylist]?
    private var isRestoringCloudSources: Bool { deps.accountManager.isAwaitingCloudSources }
    private var demoModeEnabled: Bool { deps.settingsManager.demoModeEnabled }
    @Environment(DependencyContainer.self) private var deps
    private var settingsManager: SettingsManager { deps.settingsManager }
    private var accountManager: AccountManager { deps.accountManager }
    private var syncCoordinator: SyncCoordinator { deps.syncCoordinator }
    @Environment(MediaSourceActionPresenter.self) private var sourceActionPresenter
    @Environment(\.isStageFlowActive) private var rootStageFlowActive
    @Environment(NavigationCoordinator.self) private var navigationCoordinator

    private var isStageFlowActive: Bool {
        presentationMode == .compactRoot && rootStageFlowActive
    }

    private var shouldShowPlaylistSearch: Bool {
        !isStageFlowActive
    }

    private func filteredDisplayedPlaylists(_ displayPlaylists: [DisplayPlaylist]) -> [DisplayPlaylist] {
        displayPlaylists.filter { dp in
            !dp.playlists.allSatisfy { pendingDeletionPlaylistIdentities.contains($0.sourceScopedID) }
        }
    }

    private func refreshCachedDisplayedPlaylists() {
        let next = filteredDisplayedPlaylists(viewModel.displayPlaylists)
        updateDisplayedPlaylists(next)
    }

    private func updateDisplayedPlaylists(_ displayPlaylists: [DisplayPlaylist]) {
        if cachedDisplayedPlaylists != displayPlaylists {
            cachedDisplayedPlaylists = displayPlaylists
        }
        reconcileSelectedPlaylist(with: displayPlaylists)
    }

    private func reconcileSelectedPlaylist(with displayPlaylists: [DisplayPlaylist]) {
        guard let selectedPlaylist else { return }
        if let refreshedSelection = displayPlaylists.first(where: { $0.id == selectedPlaylist.id }) {
            if refreshedSelection != selectedPlaylist {
                setSelectedPlaylist(refreshedSelection)
            }
        } else {
            setSelectedPlaylist(nil)
        }
    }

    private func handlePlaylistMutationEvent(_ event: PlaylistMutationEvent) {
        switch event {
        case .deletionStarted(let playlistIdentity):
            pendingDeletionPlaylistIdentities.insert(playlistIdentity)
            refreshCachedDisplayedPlaylists()

        case .deletionFailed(let playlistIdentity):
            pendingDeletionPlaylistIdentities.remove(playlistIdentity)
            refreshCachedDisplayedPlaylists()

        case .deletionSucceeded(let playlistIdentity):
            Task {
                await viewModel.loadPlaylists()
                pendingDeletionPlaylistIdentities.remove(playlistIdentity)
                refreshCachedDisplayedPlaylists()
            }

        case .renameStarted(let playlistIdentity, let newTitle):
            viewModel.applyOptimisticRename(forPlaylistIdentity: playlistIdentity, newTitle: newTitle)

        case .renameSucceeded(let playlistIdentity, let newTitle):
            Task {
                await viewModel.awaitRenamedPlaylistMaterialization(
                    forPlaylistIdentity: playlistIdentity,
                    expectedTitle: newTitle
                )
            }

        case .renameFailed(let playlistIdentity):
            viewModel.clearOptimisticRename(forPlaylistIdentity: playlistIdentity)
            Task {
                await viewModel.loadPlaylists()
            }
        }
    }

    public init(
        nowPlayingVM: NowPlayingViewModel,
        viewModel: PlaylistViewModel,
        presentationMode: PresentationMode = .compactRoot,
        selectedPlaylist: Binding<DisplayPlaylist?>? = nil
    ) {
        self._viewModel = State(initialValue: viewModel)
        self.nowPlayingVM = nowPlayingVM
        self.presentationMode = presentationMode
        self.externalSelectedPlaylist = selectedPlaylist
    }

    public var body: some View {
        LibraryBrowseScreen(
            title: "Playlists",
            state: LibraryBrowseState(isLoading: viewModel.isLoading, hasContent: !effectivePlaylists.isEmpty || showsFilterCreateRows),
            empty: LibraryBrowseEmptyState(
                title: "No Playlists",
                icon: EnsembleDesign.Icon.playlist,
                recovery: EnsembleLibraryEmptyStateScaffold.recovery(
                    isRestoringCloudSources: isRestoringCloudSources,
                    hasAnySources: accountManager.hasAnySources,
                    isSyncing: syncCoordinator.isSyncing,
                    hasEnabledLibraries: hasEnabledLibraries,
                    emptyMessage: createOptions.offersShared
                        ? "Create a Shared Playlist to get started."
                        : "Create playlists in your music sources to see them here"
                )
            ),
            search: LibraryBrowseSearch(
                text: $viewModel.filterOptions.searchText,
                prompt: "Filter playlists",
                isVisible: shouldShowPlaylistSearch
            ),
            hidesChrome: isStageFlowActive,
            controlsVisible: !isStageFlowActive,
            refresh: { await viewModel.refreshFromServer() },
            loading: { loadingView },
            controls: {
                PlaylistBrowseControls(
                    viewModel: viewModel,
                    options: createOptions,
                    onNewPlaylist: { sourceCreate = SourceCreateRequest(name: "") },
                    onNewShared: presentSharedCreate
                )
            },
            content: {
                if presentationMode == .compactRoot && isStageFlowActive {
                    landscapeStageFlowView
                } else {
                    rootContent
                }
            }
        )
            .alert("Delete Playlist?", isPresented: Binding(
                get: { playlistPendingSwipeDelete != nil },
                set: { isPresented in
                    if !isPresented {
                        playlistPendingSwipeDelete = nil
                    }
                }
            )) {
                Button("Cancel", role: .cancel) {
                    playlistPendingSwipeDelete = nil
                }
                Button("Delete", role: .destructive) {
                    guard let playlist = playlistPendingSwipeDelete else { return }
                    playlistPendingSwipeDelete = nil
                    startOptimisticDelete(for: playlist)
                }
            } message: {
                Text(playlistDeleteMessage(playlistPendingSwipeDelete, deps: deps))
            }
            .sheet(item: $playlistForEditSheet) { playlist in
                PlaylistDetailView(
                    playlist: playlist,
                    nowPlayingVM: nowPlayingVM, dependencies: deps,
                    startInEditMode: true
                )
                .nativeSheetNavigationContainer()
            }
            .libraryItemInfoPresentation(request: $libraryItemInfoRequest)
            .sharedPlaylistEditing(renaming: $sharedRenaming, deleting: $sharedDeleting, leaving: $sharedLeaving)
            .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: nowPlayingVM)
            .sheet(item: $sourceCreate) { request in
                CreatePlaylistView(
                    initialName: request.name,
                    serverOptions: playlistServerOptionsForDisplay(),
                    isMergeEnabled: viewModel.isMergeEnabled,
                    onCreate: createPlaylistOnServers
                )
            }
            .alert("New Shared Playlist", isPresented: Binding(
                get: { sharedCreate != nil },
                set: { if !$0 { sharedCreate = nil } }
            ), presenting: sharedCreate) { request in
                TextField("Playlist name", text: $sharedCreateName)
                Button("Cancel", role: .cancel) {}
                Button("Create") { createSharedPlaylist(named: sharedCreateName, generation: request.generation, opensIt: true) }
                    .disabled(sharedCreateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: { _ in
                Text("Holds songs from all your music. You can share it with people.")
            }
            // An open alert can't redraw, so a prompt from another account closes and says why.
            .onChange(of: deps.cloudPlaylistService.generation) { _, generation in
                guard let request = sharedCreate, request.generation != generation else { return }
                sharedCreate = nil
                deps.toastCenter.show(ToastPayload(
                    style: .warning,
                    iconSystemName: EnsembleDesign.Icon.sharedPlaylist,
                    title: "Reopen New Shared Playlist to use the current iCloud account."
                ))
            }
            .task {
                viewModel.start()
                await viewModel.loadPlaylistsIfNeeded()
            }
            // A covered list takes no row changes, or a Shared Playlist its owner stopped sharing would be removed
            // from the list as the page above it closes, which crashes SwiftUI's List. It catches up when shown.
            .onAppear {
                isCovered = false
                if !viewModel.isRefreshingFromServer { refreshCachedDisplayedPlaylists() }
            }
            .onDisappear {
                isCovered = true
                coveredGeneration = deps.cloudPlaylistService.generation
            }
            #if !os(tvOS)
            .onAppear { deps.cloudPlaylistService.setSurface(.list, visible: true, id: cloudSurfaceID) }
            .onDisappear { deps.cloudPlaylistService.setSurface(.list, visible: false, id: cloudSurfaceID) }
            .task { await deps.cloudPlaylistService.refresh(.listOpened) }
            #endif
            // Keep cached displayed playlists in sync (avoids recomputing grouping on every body eval)
            .onChange(of: viewModel.displayPlaylists, initial: true) { _, displayPlaylists in
                // A covered list waits to catch up, except for an account change.
                if isCovered, coveredGeneration == deps.cloudPlaylistService.generation { return }
                // During pull-to-refresh, freeze the cached list so intermediate
                // CoreData states (partial data while sync rebuilds records) can't
                // clobber the display. The ViewModel does its own loadPlaylists()
                // after sync finishes, which emits the final correct data.
                // An account change is the exception: the old account's rows must go at once.
                let leftCloudRows = cachedDisplayedPlaylists?.contains { cached in
                    cached.cloudPlaylistID != nil && !displayPlaylists.contains { $0.id == cached.id }
                } ?? false
                guard !viewModel.isRefreshingFromServer || leftCloudRows else { return }

                let next = filteredDisplayedPlaylists(displayPlaylists)
                updateDisplayedPlaylists(next)
            }
            // When refresh completes, catch up immediately rather than waiting for the
            // Combine pipeline's 150ms debounce to produce the next displayPlaylists emission.
            .onChange(of: viewModel.isRefreshingFromServer, initial: true) { _, isRefreshing in
                guard !isRefreshing else { return }
                refreshCachedDisplayedPlaylists()
            }
            .onReceive(PlaylistMutationEvent.publisher) { event in
                handlePlaylistMutationEvent(event)
            }
            .alert("Rename Playlist", isPresented: Binding(
                get: { !renamePushPlaylists.isEmpty },
                set: { if !$0 { renamePushPlaylists = [] } }
            )) {
                TextField("Playlist name", text: $renamePushPlaylistTitle)
                Button("Cancel", role: .cancel) {
                    renamePushPlaylists = []
                }
                Button("Save") {
                    let playlists = renamePushPlaylists
                    let title = renamePushPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    renamePushPlaylists = []
                    for playlist in playlists {
                        renamePlaylist(playlist, to: title)
                    }
                }
                .disabled(renamePushPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("Choose a new playlist name.")
            }
    }

    private struct SourceCreateRequest: Identifiable {
        let id = UUID()
        let name: String
    }

    /// The iCloud account generation the tapped create control showed.
    private struct SharedCreateRequest: Equatable {
        let generation: Int
    }

    private var hasPlaylistSources: Bool { !nowPlayingVM.playlistServerOptions().isEmpty }

    private var createOptions: PlaylistCreateOptions {
        PlaylistCreateOptions(hasSources: hasPlaylistSources, service: deps.cloudPlaylistService)
    }

    private func presentSharedCreate(generation: Int) {
        sharedCreateName = ""
        sharedCreate = SharedCreateRequest(generation: generation)
    }

    /// The filter text, when it matches no playlist: the New Playlist controls then become rows.
    private var filterCreateName: String? {
        let text = viewModel.filterOptions.searchText
        guard !text.isEmpty, text == text.trimmingCharacters(in: .whitespacesAndNewlines),
              !viewModel.isLoading, !viewModel.isRefreshingFromServer, effectivePlaylists.isEmpty,
              viewModel.hasCurrentSearchProjection, filteredDisplayedPlaylists(viewModel.displayPlaylists).isEmpty else { return nil }
        return text
    }

    private var showsFilterCreateRows: Bool {
        filterCreateName != nil && (hasPlaylistSources || createOptions.offersShared)
    }

    @ViewBuilder
    private var filterCreateRows: some View {
        if let name = filterCreateName {
            let options = createOptions
            // Offline, these rows are off like the New Playlist button.
            let isOffline = deps.syncCoordinator.isOffline
            if hasPlaylistSources {
                Button {
                    guard filterCreateName == name, hasPlaylistSources, !deps.syncCoordinator.isOffline else { return }
                    sourceCreate = SourceCreateRequest(name: name)
                } label: {
                    CreateRowLabel(title: "Create Playlist \"\(name)\"", systemImage: EnsembleDesign.Icon.add, isOffline: isOffline)
                }
                .disabled(isOffline)
                .accessibilityIdentifier("playlists.createFromFilter.source")
            }
            if options.offersShared {
                Button {
                    guard filterCreateName == name, !deps.syncCoordinator.isOffline,
                          let generation = options.sharedGeneration else { return }
                    createSharedPlaylist(named: name, generation: generation)
                } label: {
                    CreateRowLabel(title: "Create Shared Playlist \"\(name)\"", systemImage: EnsembleDesign.Icon.sharedPlaylist, isOffline: isOffline)
                }
                .disabled(options.sharedGeneration == nil || isOffline || isCreatingShared)
                .accessibilityIdentifier("playlists.createFromFilter.shared")
            }
        }
    }

    private func playlistServerOptionsForDisplay() -> [PlaylistServerOption] {
        nowPlayingVM.playlistServerOptions().map { option in
            PlaylistServerOption(
                id: option.id,
                name: DemoModeRedaction.serverName(option.name, isEnabled: deps.settingsManager.demoModeEnabled)
            )
        }
    }

    /// - Parameter opensIt: the name prompt opens the new playlist's page. The filter's create row leaves the
    ///   list in place, where the new row takes the create rows' place.
    private func createSharedPlaylist(named title: String, generation: Int, opensIt: Bool = false) {
        guard !isCreatingShared else { return }
        isCreatingShared = true
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let creatingToast = ToastPayload(
            style: .info,
            iconSystemName: EnsembleDesign.Icon.sharedPlaylist,
            title: "Creating \(title)...",
            isPersistent: true,
            dedupeKey: "cloud-create-pending-\(title.lowercased())",
            showsActivityIndicator: true
        )
        deps.toastCenter.show(creatingToast)
        Task {
            defer {
                isCreatingShared = false
                deps.toastCenter.dismiss(id: creatingToast.id)
            }
            let id = await deps.mutationCoordinator.createCloudPlaylist(
                title: title, items: [], service: deps.cloudPlaylistService, generation: generation
            )
            if let id, opensIt { navigationCoordinator.route(to: .cloudPlaylist(id: id)) }
        }
    }

    /// Creates a playlist on one or more sources with a single aggregate toast.
    /// When merge is enabled, the callback may pass multiple source keys.
    private func createPlaylistOnServers(named title: String, serverSourceKeys: [String]) {
        let creatingToast = ToastPayload(
            style: .info,
            iconSystemName: EnsembleDesign.Icon.addCircleOutline,
            title: "Creating \(title)...",
            isPersistent: true,
            dedupeKey: "playlist-create-pending-\(title.lowercased())",
            showsActivityIndicator: true
        )
        deps.toastCenter.show(creatingToast)

        Task {
            defer { deps.toastCenter.dismiss(id: creatingToast.id) }
            _ = await viewModel.createPlaylists(title: title, serverSourceKeys: serverSourceKeys)
        }
    }

    /// StageFlow carousel for landscape mode. MainTabView owns rotation and
    /// root chrome; this screen only swaps its compact root content.
    private var landscapeStageFlowView: some View {
        stageFlowView
    }

    private var loadingView: some View {
        List {
            ForEach(0..<8, id: \.self) { _ in
                PlaylistLoadingRow()
            }
        }
        .listStyle(.plain)
        .redacted(reason: .placeholder)
        .disabled(true)
        .accessibilityLabel("Loading playlists")
        .miniPlayerBottomSpacing()
    }

    @ViewBuilder
    private var rootContent: some View {
        switch presentationMode {
        case .compactRoot:
            playlistListView
        case .selectionColumn:
            NativeBrowseScrollView {
                ForEach(playlistSections(effectivePlaylists)) { section in
                    Section {
                        ForEach(section.rows) { playlist in
                            playlistSelectionRow(playlist)
                                .padding(.horizontal, EnsembleScaffold.BrowseSelection.horizontalPadding)
                                .padding(.vertical, EnsembleScaffold.BrowseSelection.verticalPadding)
                                .browseSelectionBackground(isSelected: selectedPlaylist?.id == playlist.id)
                                .padding(.horizontal, EnsembleScaffold.BrowseSelection.outerHorizontalPadding)
                                .id(playlist.id)
                        }
                    } header: {
                        if let title = section.title { EnsembleBrowseSectionHeader(title) }
                    }
                }
                filterCreateRows
                    .padding(.horizontal, EnsembleScaffold.BrowseSelection.horizontalPadding)
                    .padding(.vertical, EnsembleScaffold.BrowseSelection.verticalPadding)
                playlistCountFooter(count: effectivePlaylists.count)
            }
            .accessibilityIdentifier("browse.playlists")
        }
    }

    private var selectedPlaylist: DisplayPlaylist? {
        externalSelectedPlaylist?.wrappedValue ?? localSelectedPlaylist
    }

    private var selectedPlaylistBinding: Binding<DisplayPlaylist?> {
        Binding(
            get: { selectedPlaylist },
            set: { setSelectedPlaylist($0) }
        )
    }

    private func setSelectedPlaylist(_ displayPlaylist: DisplayPlaylist?) {
        if let externalSelectedPlaylist {
            externalSelectedPlaylist.wrappedValue = displayPlaylist
        } else {
            localSelectedPlaylist = displayPlaylist
        }
    }

    private func playlistSelectionRow(_ playlist: DisplayPlaylist) -> some View {
        let isPendingCreation = viewModel.isDisplayPlaylistPendingCreation(playlist)
        let sharedTarget = sharedActionTarget(for: playlist)
        return PlaylistRow(
            displayPlaylist: playlist,
            chipStyle: chipStyle(for: playlist),
            onTap: isPendingCreation ? nil : { setSelectedPlaylist(playlist) },
            isDisabled: isPendingCreation,
            statusText: isPendingCreation ? "Creating..." : sharedTarget?.summary.joinedStatusText
        )
        .if(sharedTarget != nil) { row in
            row.contextMenu { sharedActionsMenu(for: playlist) }
        }
    }

    private func sharedActionTarget(for playlist: DisplayPlaylist) -> SharedPlaylistActionTarget? {
        playlist.cloudPlaylistID.flatMap { SharedPlaylistActionTarget(id: $0, service: deps.cloudPlaylistService) }
    }

    private func sharedActionsMenu(for playlist: DisplayPlaylist) -> some View {
        SharedPlaylistActionsMenu(
            playlist: playlist.primaryPlaylist, nowPlayingVM: nowPlayingVM,
            renaming: $sharedRenaming, deleting: $sharedDeleting, leaving: $sharedLeaving,
            presentPlaylistPicker: { playlistActionRequest = $0 }
        )
    }

    private var playlistListView: some View {
        let displayedPlaylists = effectivePlaylists

        return List {
            ForEach(playlistSections(displayedPlaylists)) { section in
                Section {
                    ForEach(section.rows) { dp in
                        playlistListRow(dp)
                    }
                } header: {
                    if let title = section.title { Text(title) }
                }
            }

            filterCreateRows
            playlistCountFooter(count: displayedPlaylists.count)
        }
        .listStyle(.plain)
        #if os(iOS)
        .environment(\.closesMenuAfterRating, true)
        #endif
        .foregroundScrollActivity()
        .miniPlayerBottomSpacing()
    }

    private func playlistSections(_ playlists: [DisplayPlaylist]) -> [PlaylistSection] {
        DisplayPlaylist.sections(playlists, by: viewModel.filterOptions.groupBy, now: Date(), calendar: .current)
    }

    @ViewBuilder
    private func playlistListRow(_ dp: DisplayPlaylist) -> some View {
        let isPendingCreation = viewModel.isDisplayPlaylistPendingCreation(dp)
        let sharedTarget = sharedActionTarget(for: dp)
        PlaylistRow(
            displayPlaylist: dp,
            chipStyle: chipStyle(for: dp),
            onTap: isPendingCreation ? nil : { openPlaylist(dp) },
            isDisabled: isPendingCreation,
            statusText: isPendingCreation ? "Creating..." : sharedTarget?.summary.joinedStatusText
        )
        .contextMenu {
            if dp.cloudPlaylistID != nil {
                sharedActionsMenu(for: dp)
            } else if !isPendingCreation {
                if dp.isMerged {
                    MergedPlaylistActionsContextMenu(
                        displayPlaylist: dp,
                        nowPlayingVM: nowPlayingVM,
                        onGetInfo: { libraryItemInfoRequest = .playlist(dp.primaryPlaylist, sources: dp.playlists) },
                        onRename: { playlists in
                            presentRenameAlert(for: playlists)
                        },
                        onDelete: { playlistPendingSwipeDelete = $0 },
                        presentPlaylistPicker: { playlistActionRequest = $0 }
                    )
                } else {
                    PlaylistActionsContextMenu(
                        playlist: dp.primaryPlaylist,
                        nowPlayingVM: nowPlayingVM,
                        onGetInfo: {
                            libraryItemInfoRequest = .playlist(dp.primaryPlaylist)
                        },
                        onRename: { playlist in
                            presentRenameAlert(for: [playlist])
                        },
                        onEdit: { playlistForEditSheet = $0 },
                        onDelete: { playlistPendingSwipeDelete = $0 },
                        presentPlaylistPicker: { playlistActionRequest = $0 }
                    )
                }
            }
        }
        .prefetchingMenuStats { dp.cloudPlaylistID == nil ? .playlists(dp.playlists, deps: $0) : nil }
        .if(sharedTarget?.canDelete == true) { row in
            row.standardDeleteSwipeAction { sharedDeleting = sharedTarget }
        }
        .if(!dp.deletablePlaylists.isEmpty && !isPendingCreation) { row in
            row.standardDeleteSwipeAction {
                if dp.isMerged {
                    sourceMutationAction(
                        title: "Delete Playlist",
                        items: dp.deletablePlaylists,
                        id: \.sourceScopedID,
                        itemTitle: \.title,
                        sourceKey: \.sourceCompositeKey,
                        presenter: sourceActionPresenter,
                        deps: deps
                    ) { playlist in
                        playlistPendingSwipeDelete = playlist
                    }?()
                } else {
                    playlistPendingSwipeDelete = dp.primaryPlaylist
                }
            }
        }
    }

    @ViewBuilder
    private func playlistCountFooter(count: Int) -> some View {
        let footer = LibraryBrowseCountFooter(
            count: count,
            singular: "playlist",
            plural: "playlists",
            bottomClearance: TrackListLayoutMetrics.miniPlayerBottomSpacing
        )
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

        #if os(tvOS)
        footer
        #else
        footer.listRowSeparator(.hidden)
        #endif
    }
    
    private var stageFlowView: some View {
        StageFlowView(
            items: effectivePlaylists.filter { $0.cloudPlaylistID == nil },
            nowPlayingVM: nowPlayingVM,
            itemView: { dp in
                StageFlowItemView(displayPlaylist: dp)
            },
            detailView: { selectedDP in
                if selectedDP.isMerged {
                    StageFlowTrackPanel(
                        contentType: .mergedPlaylist(playlists: selectedDP.playlists),
                        nowPlayingVM: nowPlayingVM
                    )
                } else {
                    StageFlowTrackPanel(
                        contentType: .playlist(id: selectedDP.primaryPlaylist.id, sourceCompositeKey: selectedDP.primaryPlaylist.sourceCompositeKey),
                        nowPlayingVM: nowPlayingVM
                    )
                }
            },
            titleContent: { $0.title },
            subtitleContent: { PlaylistActionService.songCount($0.trackCount) },
            resolvePlayback: { dp in
                (try? await dp.resolvedTracksWithOrigins(using: deps.playlistRepository)) ?? ([], PlaylistQueueOrigins())
            },
            selectedItem: selectedPlaylistBinding
        )
    }

    private var effectivePlaylists: [DisplayPlaylist] {
        // Filter out display playlists whose only constituent is pending deletion
        cachedDisplayedPlaylists
            ?? viewModel.displayPlaylists.filter { dp in
                !dp.playlists.allSatisfy {
                    pendingDeletionPlaylistIdentities.contains($0.sourceScopedID)
                }
            }
    }

    /// Determines the chip style for a DisplayPlaylist row
    private func chipStyle(for dp: DisplayPlaylist) -> PlaylistRowChip.Style? {
        if dp.cloudPlaylistID != nil { return nil }
        if dp.isMerged { return .merged }
        if viewModel.hasNameCollision(dp.title) {
            let name = accountManager.serverName(for: dp.primaryPlaylist.sourceCompositeKey ?? "") ?? "Unknown"
            return .serverName(DemoModeRedaction.serverName(name, isEnabled: demoModeEnabled))
        }
        return nil
    }

    private var hasEnabledLibraries: Bool {
        accountManager.plexAccounts.contains { account in
            account.servers.contains { server in
                server.libraries.contains(where: \.isEnabled)
            }
        }
    }

    private func openPlaylist(_ displayPlaylist: DisplayPlaylist) {
        navigationCoordinator.route(to: .playlist(for: displayPlaylist))
    }

    private func startOptimisticDelete(for playlist: Playlist) {
        let playlistIdentity = playlist.sourceScopedID
        guard !pendingDeletionPlaylistIdentities.contains(playlistIdentity) else { return }
        guard let start = deps.mutationCoordinator.beginDelete(playlist: playlist) else { return }

        viewModel.applyOptimisticDelete(for: playlist)

        let deletingToast = start
        deps.toastCenter.show(deletingToast)

        PlaylistMutationEvent.deletionStarted(playlistIdentity: playlistIdentity).post()

        Task {
            defer { deps.toastCenter.dismiss(id: deletingToast.id) }
            do {
                let result = try await deps.mutationCoordinator.finishDelete(playlist: playlist)
                deps.pinManager.unpin(id: playlist.id, sourceKey: playlist.sourceCompositeKey ?? "")
                PlaylistMutationEvent.deletionSucceeded(playlistIdentity: playlistIdentity).post()
                deps.toastCenter.show(result.successToast)
            } catch {
                PlaylistMutationEvent.deletionFailed(playlistIdentity: playlistIdentity).post()
                viewModel.clearOptimisticDelete(forPlaylistIdentity: playlistIdentity)
                await viewModel.loadPlaylists()
                deps.toastCenter.show(
                    deps.mutationCoordinator.deleteFailureToast(
                        playlist: playlist,
                        error: error
                    )
                )
            }
        }
    }

    private func renamePlaylist(_ playlist: Playlist, to newTitle: String) {
        guard let start = deps.mutationCoordinator.beginRename(playlist: playlist, to: newTitle) else {
            return
        }

        let renamingToast = start.pendingToast
        viewModel.applyOptimisticRename(for: playlist, newTitle: start.trimmedTitle)
        deps.toastCenter.show(renamingToast)

        Task {
            defer { deps.toastCenter.dismiss(id: renamingToast.id) }
            do {
                let result = try await deps.mutationCoordinator.finishRename(
                    playlist: playlist,
                    trimmedTitle: start.trimmedTitle
                )
                if result.outcome == .completed {
                    await viewModel.awaitRenamedPlaylistMaterialization(
                        forPlaylistIdentity: playlist.sourceScopedID,
                        expectedTitle: start.trimmedTitle
                    )
                    deps.pinManager.updateTitle(
                        id: playlist.id,
                        sourceKey: playlist.sourceCompositeKey ?? "",
                        title: start.trimmedTitle
                    )
                }
                deps.toastCenter.show(result.successToast)
            } catch {
                viewModel.clearOptimisticRename(forPlaylistIdentity: playlist.sourceScopedID)
                await viewModel.loadPlaylists()
                deps.toastCenter.show(
                    deps.mutationCoordinator.renameFailureToast(
                        playlist: playlist,
                        error: error
                    )
                )
            }
        }
    }

    private func presentRenameAlert(for playlists: [Playlist]) {
        guard let first = playlists.first else { return }
        renamePushPlaylistTitle = first.title
        renamePushPlaylists = playlists
    }

}

// MARK: - "New Playlist" Toolbar Button

/// Scopes syncCoordinator observation so only this button re-renders on sync state changes,
/// not the entire PlaylistsView list.
private struct PlaylistsNewButton: View {
    @Environment(DependencyContainer.self) private var dependencies
    fileprivate let options: PlaylistCreateOptions
    let onNewPlaylist: () -> Void
    let onNewShared: (Int) -> Void
    private var syncCoordinator: SyncCoordinator { dependencies.syncCoordinator }

    var body: some View {
        Group {
            if options.offersSource && options.offersShared {
                Menu {
                    Button(action: onNewPlaylist) { Label("New Playlist…", systemImage: EnsembleDesign.Icon.add) }
                        .accessibilityIdentifier("playlists.new.source")
                    sharedButton
                } label: {
                    Label("New Playlist", systemImage: EnsembleDesign.Icon.add)
                }
                .accessibilityIdentifier("playlists.new")
            } else if options.offersShared {
                sharedButton
            } else {
                Button(action: onNewPlaylist) { Label("New Playlist", systemImage: EnsembleDesign.Icon.add) }
                    .accessibilityIdentifier("playlists.new")
            }
        }
        .disabled(syncCoordinator.isOffline)
    }

    private var sharedButton: some View {
        Button {
            guard let generation = options.sharedGeneration else { return }
            onNewShared(generation)
        } label: {
            Label("New Shared Playlist…", systemImage: EnsembleDesign.Icon.sharedPlaylist)
        }
        .disabled(options.sharedGeneration == nil)
        .accessibilityIdentifier("playlists.new.shared")
    }
}

/// Stable placeholder rows for the first playlist load. This avoids a full
/// blank-state-to-list view swap when cached playlists arrive a moment later.
private struct PlaylistLoadingRow: View {
    var body: some View {
        HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            RoundedRectangle(cornerRadius: ArtworkCornerRadius.square(for: .small), style: .continuous)
                .fill(EnsembleDesign.Color.secondaryText.opacity(0.16))
                .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                RoundedRectangle(cornerRadius: EnsembleDesign.Radius.compactControl, style: .continuous)
                    .fill(EnsembleDesign.Color.primaryText.opacity(0.16))
                    .frame(width: 180, height: 14)

                RoundedRectangle(cornerRadius: EnsembleDesign.Radius.compactControl, style: .continuous)
                    .fill(EnsembleDesign.Color.secondaryText.opacity(0.14))
                    .frame(width: 92, height: 12)
            }

            Spacer()
        }
        .padding(.vertical, EnsembleDesign.Spacing.xs)
    }
}

// MARK: - Playlist Detail View

public struct PlaylistDetailView: View {
    @State private var viewModel: PlaylistDetailViewModel
    let nowPlayingVM: NowPlayingViewModel

    @State private var showRenamePrompt = false
    @State private var renamePromptText = ""
    @State private var showDeleteConfirmation = false
    @State private var isEditingPlaylist: Bool
    @State private var editedItems: [PlaylistItem] = []
    @State private var isSavingPlaylistEdits = false
    @State private var isDeletingPlaylist = false
    /// When true, Cancel in edit mode dismisses the sheet instead of just toggling edit off
    private let startedInEditMode: Bool
    private let initialArtworkImage: PlatformImage?
    @Environment(\.dismiss) private var dismiss
    @Environment(DependencyContainer.self) private var deps

    public init(
        playlist: Playlist,
        nowPlayingVM: NowPlayingViewModel,
        dependencies: DependencyContainer,
        startInEditMode: Bool = false,
        initialTracks: [Track]? = nil,
        initialItems: [PlaylistItem]? = nil,
        initialArtworkImage: PlatformImage? = nil,
        includesHidden: Bool = false
    ) {
        self._viewModel = State(initialValue: PlaylistDetailViewModel(
            playlist: playlist,
            dependencies: dependencies,
            initialTracks: initialTracks,
            initialItems: initialItems,
            observesExternalChanges: !startInEditMode,
            includesHidden: includesHidden
        ))
        self.nowPlayingVM = nowPlayingVM
        self._isEditingPlaylist = State(initialValue: startInEditMode)
        self.startedInEditMode = startInEditMode
        self.initialArtworkImage = initialArtworkImage
    }

    public init(
        viewModel: PlaylistDetailViewModel,
        nowPlayingVM: NowPlayingViewModel,
        startInEditMode: Bool = false
    ) {
        self._viewModel = State(initialValue: viewModel)
        self.nowPlayingVM = nowPlayingVM
        self._isEditingPlaylist = State(initialValue: startInEditMode)
        self.startedInEditMode = startInEditMode
        self.initialArtworkImage = nil
    }

    public var body: some View {
        let isDownloaded = deps.offlineDownloadService.isPlaylistDownloadEnabled(viewModel.playlist)
        Group {
            if isEditingPlaylist {
                inlinePlaylistEditor
            } else {
                MediaDetailView(
                    viewModel: viewModel,
                    nowPlayingVM: nowPlayingVM,
                    headerData: headerData,
                    navigationTitle: viewModel.playlist.title,
                    configuration: DetailConfiguration(
                        mediaType: .playlist,
                        menu: .playlist(
                            PlaylistDetailMenuActions(
                                rating: MediaRatingControl(playlists: [viewModel.playlist], deps: deps),
                                favoriteAvailability: viewModel.playlist.actionAvailability(for: .favorite),
                                isFavorite: isFavorite,
                                downloadAvailability: resolvedDownloadMenuAvailability(
                                    isDownloaded: isDownloaded,
                                    sourceAvailability: viewModel.playlist.actionAvailability(for: .download)
                                ),
                                isDownloaded: isDownloaded,
                                renameAvailability: viewModel.playlist.actionAvailability(for: .rename),
                                editAvailability: resolvedPlaylistDetailEditAvailability(
                                    actionAvailability: viewModel.playlist.actionAvailability(for: .reorder),
                                    canEditContents: viewModel.canEditPlaylistItems,
                                    unavailableReason: "Playlist contents are not available to edit."
                                ),
                                deleteAvailability: viewModel.playlist.actionAvailability(for: .delete),
                                onToggleFavorite: {
                                    setFavorite(!isFavorite)
                                },
                                onFavorite: {
                                    guard !isFavorite else { return }
                                    setFavorite(true)
                                },
                                onToggleDownload: {
                                    Task {
                                        await deps.offlineDownloadService.setPlaylistDownloadEnabled(
                                            viewModel.playlist,
                                            isEnabled: !isDownloaded
                                        )
                                    }
                                },
                                onRename: {
                                    renamePromptText = viewModel.playlist.title
                                    showRenamePrompt = true
                                },
                                onEdit: {
                                    editedItems = viewModel.playlistItems
                                    isEditingPlaylist = true
                                },
                                onDelete: {
                                    showDeleteConfirmation = true
                                },
                                onPlayNext: {
                                    nowPlayingVM.playNext(
                                        viewModel.filteredTracks.filter(\.isLibraryAvailable),
                                        playlistOrigins: viewModel.playlistOrigins
                                    )
                                },
                                onPlayLast: {
                                    nowPlayingVM.playLast(
                                        viewModel.filteredTracks.filter(\.isLibraryAvailable),
                                        playlistOrigins: viewModel.playlistOrigins
                                    )
                                }
                            )
                        ),
                        hiddenCandidates: viewModel.playlist.hiddenCandidate(deps: deps).map { [$0] } ?? [],
                        hiddenIdentity: HiddenMediaIdentity(viewModel.playlist),
                        menuInfo: .playlists([viewModel.playlist], deps: deps)
                    ),
                    initialArtworkImage: initialArtworkImage
                )
            }
        }
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .navigationBarTrailing) {
                if isEditingPlaylist {
                    Button("Save") {
                        let editedSnapshot = editedItems
                        isSavingPlaylistEdits = true
                        isEditingPlaylist = false
                        editedItems = []
                        Task {
                            await viewModel.saveEditedItems(editedSnapshot)
                            isSavingPlaylistEdits = false
                        }
                    }
                    .disabled(isSavingPlaylistEdits)
                }
            }
            ToolbarItem(placement: .navigationBarLeading) {
                if isEditingPlaylist {
                    Button("Cancel") {
                        if startedInEditMode {
                            dismiss()
                        } else {
                            isEditingPlaylist = false
                            editedItems = []
                        }
                    }
                }
            }
            #else
            ToolbarItemGroup(placement: .primaryActionIfAvailable) {
                if isEditingPlaylist {
                    Button("Save") {
                        let editedSnapshot = editedItems
                        isSavingPlaylistEdits = true
                        isEditingPlaylist = false
                        editedItems = []
                        Task {
                            await viewModel.saveEditedItems(editedSnapshot)
                            isSavingPlaylistEdits = false
                        }
                    }
                    .disabled(isSavingPlaylistEdits)

                    Button("Cancel") {
                        if startedInEditMode {
                            dismiss()
                        } else {
                            isEditingPlaylist = false
                            editedItems = []
                        }
                    }
                }
            }
            #endif
        }
        .alert("Rename Playlist", isPresented: $showRenamePrompt) {
            TextField("Playlist name", text: $renamePromptText)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                renamePlaylistFromPrompt()
            }
            .disabled(renamePromptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Choose a new playlist name.")
        }
        .alert("Delete Playlist?", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                guard !isDeletingPlaylist else { return }
                guard let start = deps.mutationCoordinator.beginDelete(
                    playlist: viewModel.playlist
                ) else { return }
                isDeletingPlaylist = true
                let playlistIdentity = viewModel.playlist.sourceScopedID
                let deletingToast = start
                deps.toastCenter.show(deletingToast)
                PlaylistMutationEvent.deletionStarted(playlistIdentity: playlistIdentity).post()
                dismiss()
                Task {
                    defer {
                        isDeletingPlaylist = false
                        deps.toastCenter.dismiss(id: deletingToast.id)
                    }
                    do {
                        let deleteResult = try await deps.mutationCoordinator.finishDelete(
                            playlist: viewModel.playlist
                        )
                        PlaylistMutationEvent.deletionSucceeded(playlistIdentity: playlistIdentity).post()
                        deps.toastCenter.show(deleteResult.successToast)
                    } catch {
                        PlaylistMutationEvent.deletionFailed(playlistIdentity: playlistIdentity).post()
                        deps.toastCenter.show(
                            deps.mutationCoordinator.deleteFailureToast(
                                playlist: viewModel.playlist,
                                error: error
                            )
                        )
                    }
                }
            }
        } message: {
            Text(playlistDeleteMessage(viewModel.playlist, deps: deps))
        }
        .refreshable {
            await viewModel.refreshFromServer()
        }
        // Ensure tracks load even when starting in edit mode (where MediaDetailView
        // isn't mounted and its .task { loadTracks() } never fires).
        .task {
            if isEditingPlaylist && viewModel.playlistItems.isEmpty {
                await viewModel.loadTracks()
            }
        }
        // When opened in edit mode (from merged playlist picker), populate editedItems
        // once the view model finishes loading playlist memberships.
        .onAppear {
            if startedInEditMode && editedItems.isEmpty && !viewModel.playlistItems.isEmpty {
                editedItems = viewModel.playlistItems
            }
        }
        .onChange(of: viewModel.playlistItems) { items in
            if startedInEditMode && isEditingPlaylist && editedItems.isEmpty && !items.isEmpty {
                editedItems = items
            }
        }
        #if os(iOS)
        .navigationBarBackButtonHidden(isEditingPlaylist)
        #endif
    }

    private var isFavorite: Bool {
        deps.mutationCoordinator.rating(for: viewModel.playlist) == .favorite
    }

    private func setFavorite(_ isFavorite: Bool) {
        let playlist = viewModel.playlist
        Task {
            _ = try? await deps.mutationCoordinator.setRating(isFavorite ? .favorite : .unrated, for: playlist)
        }
    }
    
    private func renamePlaylistFromPrompt() {
        let newTitle = renamePromptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newTitle.isEmpty else { return }

        let playlistIdentity = viewModel.playlist.sourceScopedID
        guard let start = deps.mutationCoordinator.beginRename(
            playlist: viewModel.playlist,
            to: newTitle
        ) else { return }

        let renamingToast = start.pendingToast
        deps.toastCenter.show(renamingToast)
        PlaylistMutationEvent.renameStarted(
            playlistIdentity: playlistIdentity,
            newTitle: start.trimmedTitle
        ).post()

        Task {
            defer { deps.toastCenter.dismiss(id: renamingToast.id) }
            do {
                let renameResult = try await viewModel.renamePlaylist(
                    toTrimmedTitle: start.trimmedTitle
                )
                PlaylistMutationEvent.renameSucceeded(
                    playlistIdentity: playlistIdentity,
                    newTitle: start.trimmedTitle
                ).post()
                deps.toastCenter.show(renameResult.successToast)
            } catch {
                PlaylistMutationEvent.renameFailed(playlistIdentity: playlistIdentity).post()
                deps.toastCenter.show(
                    deps.mutationCoordinator.renameFailureToast(
                        playlist: viewModel.playlist,
                        error: error
                    )
                )
            }
        }
    }

    private var headerData: MediaHeaderData {
        var metadataParts: [String] = []
        let playlist = viewModel.playlist
        
        if playlist.isSmart {
            metadataParts.append("Smart Playlist")
        }
        
        let displayedTrackCount = viewModel.tracks.isEmpty ? playlist.trackCount : viewModel.tracks.count
        if displayedTrackCount > 0 {
            let duration = viewModel.tracks.isEmpty ? playlist.formattedDuration : viewModel.totalDuration
            metadataParts.append("\(displayedTrackCount) songs, \(duration)")
        }
        
        return MediaHeaderData(
            title: playlist.title,
            subtitle: playlist.summary,
            metadataLine: metadataParts.joined(separator: " · "),
            artworkPath: playlist.compositePath,
            sourceKey: playlist.sourceCompositeKey,
            ratingKey: playlist.id
        )
    }

    private var inlinePlaylistEditor: some View {
        EnsembleAdaptiveUtilityScaffold(title: viewModel.playlist.title) {
            List {
                ForEach(editedItems) { item in
                    editableTrackSummary(item.track)
                }
                .onMove { source, destination in
                    editedItems.move(fromOffsets: source, toOffset: destination)
                }
                .onDelete { offsets in
                    editedItems.remove(atOffsets: offsets)
                }
            }
            .listStyle(.plain)
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            #endif
        } regularContent: {
            EnsembleUtilityCardSection {
                if editedItems.isEmpty {
                    EnsembleUtilityCardRow {
                        Text("No songs in this playlist.")
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                } else {
                    ForEach(Array(editedItems.enumerated()), id: \.element.id) { index, item in
                        EnsembleUtilityCardRow {
                            editableTrackCardRow(item.track, index: index)
                        }

                        if index < editedItems.count - 1 {
                            EnsembleUtilityCardDivider()
                        }
                    }
                }
            }
        }
        .miniPlayerBottomSpacing(TrackListLayoutMetrics.compactMiniPlayerBottomSpacing)
    }

    private func editableTrackSummary(_ track: Track) -> some View {
        HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            ArtworkView(track: track, size: .tiny, cornerRadius: ArtworkCornerRadius.square(for: .tiny))
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                Text(track.title)
                Text(track.unavailableReason ?? track.artistName ?? "")
                    .font(EnsembleDesign.Typography.rowSecondary)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
        }
    }

    private func editableTrackCardRow(_ track: Track, index: Int) -> some View {
        HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            editableTrackSummary(track)

            Spacer()

            HStack(spacing: EnsembleDesign.Spacing.xs) {
                Button {
                    moveEditedTrack(from: index, to: max(0, index - 1))
                } label: {
                    Image(systemName: EnsembleDesign.Icon.chevronUp)
                }
                .disabled(index == 0)
                .accessibilityLabel("Move Song Up")

                Button {
                    moveEditedTrack(from: index, to: min(editedItems.count - 1, index + 1))
                } label: {
                    Image(systemName: EnsembleDesign.Icon.chevronDown)
                }
                .disabled(index >= editedItems.count - 1)
                .accessibilityLabel("Move Song Down")

                Button(role: .destructive) {
                    editedItems.remove(at: index)
                } label: {
                    Image(systemName: EnsembleDesign.Icon.delete)
                }
                .accessibilityLabel("Remove Song")
            }
            .buttonStyle(.borderless)
        }
    }

    private func moveEditedTrack(from sourceIndex: Int, to destinationIndex: Int) {
        guard editedItems.indices.contains(sourceIndex),
              editedItems.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else { return }
        let item = editedItems.remove(at: sourceIndex)
        editedItems.insert(item, at: destinationIndex)
    }
}

// MARK: - Create Playlist View

/// Pushed view for creating a new playlist with optional multi-source selection.
/// When only one source is available, the source picker is hidden and the playlist
/// is created there automatically. With multiple sources, a multi-select list lets
/// the user create the same playlist on several sources at once.
private struct CreatePlaylistView: View {
    let serverOptions: [PlaylistServerOption]
    let isMergeEnabled: Bool
    let onCreate: (String, [String]) -> Void

    @State private var playlistName: String

    init(
        initialName: String,
        serverOptions: [PlaylistServerOption],
        isMergeEnabled: Bool,
        onCreate: @escaping (String, [String]) -> Void
    ) {
        _playlistName = State(initialValue: initialName)
        self.serverOptions = serverOptions
        self.isMergeEnabled = isMergeEnabled
        self.onCreate = onCreate
    }

    @State private var selectedServerIDs: Set<String> = []
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var isCreateDisabled: Bool {
        let trimmed = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if serverOptions.isEmpty { return true }
        if serverOptions.count > 1 && selectedServerIDs.isEmpty { return true }
        return false
    }

    var body: some View {
        formContent
            .nativeSheetNavigationContainer()
            .onAppear { initializeSelection() }
    }

    private var formContent: some View {
        EnsembleAdaptiveUtilityScaffold(title: "New Playlist") {
            Form {
                compactCreateRows
            }
        } regularContent: {
            regularCreateSections
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { submit() }
                    .disabled(isCreateDisabled)
            }
        }
        #if os(iOS)
        .navigationBarBackButtonHidden(true)
        #endif
    }

    private func initializeSelection() {
        guard selectedServerIDs.isEmpty, serverOptions.count > 1 else { return }

        if isMergeEnabled {
            selectedServerIDs = Set(serverOptions.map(\.id))
        } else if let first = serverOptions.first {
            selectedServerIDs = [first.id]
        }
    }

    @ViewBuilder
    private var compactCreateRows: some View {
        Section {
            playlistNameField
        }

        if serverOptions.count > 1 {
            Section {
                compactServerSelectionRows
            } header: {
                Text("Create On")
            } footer: {
                Text(serverSelectionFooter)
            }
        }
    }

    @ViewBuilder
    private var regularCreateSections: some View {
        EnsembleUtilityCardSection {
            EnsembleUtilityCardRow {
                playlistNameField
            }
        }

        if serverOptions.count > 1 {
            EnsembleUtilityCardSection(
                "Create On",
                footer: serverSelectionFooter
            ) {
                serverSelectionRows(cardRows: true)
            }
        }
    }

    private var serverSelectionFooter: String {
        "The playlist is created on each one you select."
    }

    private var playlistNameField: some View {
        TextField("Playlist name", text: $playlistName)
            .focused($isFocused)
            .submitLabel(serverOptions.count <= 1 ? .done : .next)
            .onSubmit {
                if serverOptions.count <= 1 && !isCreateDisabled { submit() }
            }
            #if os(macOS)
            .textFieldStyle(.roundedBorder)
            #endif
    }

    private var compactServerSelectionRows: some View {
        serverSelectionRows(cardRows: false)
    }

    @ViewBuilder
    private func serverSelectionRows(cardRows: Bool) -> some View {
        ForEach(serverOptions) { option in
            if cardRows {
                EnsembleUtilityCardRow {
                    serverSelectionButton(for: option)
                }
                if option.id != serverOptions.last?.id {
                    EnsembleUtilityCardDivider()
                }
            } else {
                serverSelectionButton(for: option)
            }
        }
    }

    private func serverSelectionButton(for option: PlaylistServerOption) -> some View {
        let isSelected = selectedServerIDs.contains(option.id)

        return Button {
            if isSelected {
                selectedServerIDs.remove(option.id)
            } else {
                selectedServerIDs.insert(option.id)
            }
        } label: {
            HStack {
                Text(option.name)
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                Spacer()
                if isSelected {
                    Text("Selected")
                        .font(.caption)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                    Image(systemName: EnsembleDesign.Icon.selectionCheckmark)
                        .foregroundColor(EnsembleDesign.Color.accent)
                }
            }
        }
        .accessibilityLabel(option.name)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityHint("Creates the playlist here too.")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func submit() {
        let trimmed = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Single server: auto-select it; multi-server: use selection
        let keys = serverOptions.count == 1
            ? [serverOptions[0].id]
            : Array(selectedServerIDs)
        guard !keys.isEmpty else { return }
        dismiss()
        onCreate(trimmed, keys)
    }
}

/// A server playlist's delete confirmation, naming its server when it is known.
@MainActor
func playlistDeleteMessage(_ playlist: Playlist?, deps: DependencyContainer) -> String {
    guard let playlist else { return "This will permanently delete this playlist." }
    guard let key = playlist.sourceCompositeKey, let name = deps.accountManager.serverName(for: key) else {
        return "This will permanently delete “\(playlist.title)”."
    }
    let server = DemoModeRedaction.serverName(name, isEnabled: deps.settingsManager.demoModeEnabled)
    return "This will permanently delete “\(playlist.title)” from \(server)."
}
