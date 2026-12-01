import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

#if os(macOS)
import AppKit
#endif

/// Right card displaying scrollable queue with pinned header and secondary controls
/// Includes shuffle, repeat, autoplay buttons relocated from Controls card
public struct QueueCard: View {
    private let viewModel: NowPlayingViewModel
    private let playbackProjection: NowPlayingPlaybackProjection
    private let queueProjection: NowPlayingQueueProjection
    @Binding var currentPage: Int
    private let isAlwaysVisible: Bool
    @Environment(DependencyContainer.self) private var deps
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(\.dismissViewportNowPlaying) private var dismissNowPlaying
    @Environment(\.dismiss) private var dismiss

    @State private var playlistActionRequest: PlaylistActionPresentationRequest?
    @State private var libraryItemInfoRequest: LibraryItemInfoRequest?
    @State private var lastPlaylistQuickTarget: Playlist?
    #if os(macOS)
    @State private var macOSDraggingQueueItemID: String?
    #endif
    private let queueDisplayLimit = 50

    public init(
        viewModel: NowPlayingViewModel,
        currentPage: Binding<Int>,
        isAlwaysVisible: Bool = false
    ) {
        self.viewModel = viewModel
        self.playbackProjection = viewModel.playbackProjection
        self.queueProjection = viewModel.queueProjection
        _currentPage = currentPage
        self.isAlwaysVisible = isAlwaysVisible
    }

    /// Render the active or adjacent queue panel so page swipes do not reveal an
    /// empty placeholder before SwiftUI commits the new page selection.
    private var shouldRenderContent: Bool {
        NowPlayingPanelPage.queue.shouldRenderContent(
            currentPage: currentPage,
            isAlwaysVisible: isAlwaysVisible
        )
    }

    private var usesReducedVisualEffects: Bool {
        EnsembleDesign.Performance.prefersReducedVisualEffects
    }

    public var body: some View {
        VStack(spacing: EnsembleDesign.Spacing.none) {
            // Pinned header
            headerView
                .padding(.top, EnsembleScaffold.NowPlaying.headerTopPadding)
                .padding(.bottom, EnsembleScaffold.NowPlaying.headerBottomPadding)

            if shouldRenderContent {
                // QueueTableView manages its own scrolling so cell recycling remains native.
                queueListView
                    .if(!usesReducedVisualEffects) { view in
                        view.mask(
                        VStack(spacing: EnsembleDesign.Spacing.none) {
                            // Top fade
                            LinearGradient(
                                gradient: Gradient(stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .black, location: EnsembleScaffold.NowPlaying.FadeMask.topOpaqueLocation),
                                ]),
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: EnsembleScaffold.NowPlaying.FadeMask.topHeight)

                            // Middle: full opacity
                            Rectangle().fill(Color.black)

                            // Bottom fade
                            LinearGradient(
                                gradient: Gradient(stops: [
                                    .init(color: .black, location: EnsembleScaffold.NowPlaying.FadeMask.bottomOpaqueLocation),
                                    .init(color: .clear, location: 1),
                                ]),
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: EnsembleScaffold.NowPlaying.FadeMask.bottomHeight)
                        }
                        )
                    }
            } else {
                // Lightweight placeholder for far-off pages only.
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Spacer(minLength: EnsembleDesign.Spacing.none) // Push secondary controls to bottom, matching ControlsCard

            // Secondary controls + spacing for fixed page indicator
            VStack(spacing: EnsembleScaffold.NowPlaying.secondaryControlsStackSpacing) {
                secondaryControlsView
                    .frame(
                        minHeight: EnsembleScaffold.NowPlaying.controlsSecondaryRowMinHeight,
                        alignment: .bottom
                    )
                    .padding(.top, EnsembleScaffold.NowPlaying.secondaryControlsTopPadding)
                Spacer().frame(height: EnsembleScaffold.NowPlaying.pageIndicatorReservedHeight)
            }
            .padding(.bottom, EnsembleScaffold.NowPlaying.secondaryControlsBottomPadding)
        }
        .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: viewModel)
        .libraryItemInfoPresentation(request: $libraryItemInfoRequest)
        .recentPlaylistTargetObservation(
            nowPlayingVM: viewModel,
            tracks: playbackProjection.currentTrack.map { [$0] } ?? [],
            target: $lastPlaylistQuickTarget
        )
    }

    // MARK: - Header

    private var headerView: some View {
        HStack {
            Text(queueProjection.showHistory ? "History" : "Queue")
                .font(EnsembleDesign.Typography.sectionTitle)
                .foregroundColor(EnsembleDesign.Color.primaryText)

            Spacer()

            HStack(spacing: TrackListLayoutMetrics.rowHorizontalPadding) {
                // History toggle
                Button(action: {
                    withAnimation(.spring()) {
                        viewModel.toggleHistory()
                    }
                }) {
                    HStack(spacing: EnsembleDesign.Spacing.chipVertical) {
                        Image(systemName: EnsembleDesign.Icon.recentPlaylist)
                            .font(.system(size: EnsembleScaffold.NowPlaying.smallIconSize))
                        Text("History")
                            .font(EnsembleDesign.Typography.stateMessage)
                    }
                    .foregroundColor(queueProjection.showHistory ? EnsembleDesign.Color.accent : EnsembleDesign.Color.secondaryText)
                }

                // Tertiary actions menu
                Menu {
                    Button {
                        let snapshot = viewModel.queueSnapshotForPlaylistSave()
                        presentPlaylistPicker(
                            with: snapshot,
                            title: "Save Queue as Playlist",
                            createsPlaylistAcrossSources: true
                        )
                    } label: {
                        Label("Save Queue as Playlist", systemImage: EnsembleDesign.Icon.saveQueue)
                    }

                    Button(role: .destructive) {
                        viewModel.clearQueue()
                    } label: {
                        Label("Clear Queue", systemImage: EnsembleDesign.Icon.clearQueue)
                    }
                    .disabled(!hasUpcomingItems)
                    .accessibilityIdentifier("nowPlaying.queue.clear")
                } label: {
                    Image(systemName: EnsembleDesign.Icon.trackActionsCircle)
                        .font(.system(size: EnsembleScaffold.NowPlaying.menuIconSize))
                        .foregroundColor(EnsembleDesign.Color.primaryText.opacity(EnsembleScaffold.NowPlaying.inactiveControlOpacity))
                }
            }
            .chromelessMediaControlButton()
            .chromelessMediaControlMenu()
        }
        .padding(.horizontal, TrackListLayoutMetrics.detailHorizontalPadding)
        .frame(minHeight: EnsembleScaffold.NowPlaying.headerMinHeight)
    }

    /// Clear Queue removes only what follows the current track (G20).
    private var hasUpcomingItems: Bool {
        queueProjection.queue.count > queueProjection.currentQueueIndex + 1
    }

    // MARK: - Queue List

    private var queueListView: some View {
        ZStack {
            if !queueProjection.queue.isEmpty || !queueProjection.playbackHistory.isEmpty {
                let upcomingQueue = queueProjection.queue.dropFirst(queueProjection.currentQueueIndex + 1)
                let queueItemsToShow = Array(upcomingQueue.prefix(queueDisplayLimit))
                let hiddenQueueItemCount = max(0, upcomingQueue.count - queueItemsToShow.count)
                let capturedCurrentIndex = queueProjection.currentQueueIndex

                #if canImport(UIKit) && !os(tvOS)
                    QueueTableView(
                        queueItems: queueItemsToShow,
                        hiddenQueueItemCount: hiddenQueueItemCount,
                        history: queueProjection.playbackHistory,
                        showHistory: queueProjection.showHistory,
                        onItemTap: { _, absoluteIndex in
                            viewModel.playFromQueue(at: capturedCurrentIndex + 1 + absoluteIndex)
                        },
                        onHistoryTap: { _, historyIndex in
                            viewModel.playFromHistory(at: historyIndex)
                        },
                        interactionModel: trackInteractionModel,
                        onRemoveFromQueue: { absoluteIndex in
                            viewModel.removeFromQueue(at: capturedCurrentIndex + 1 + absoluteIndex)
                        },
                        onRemoveFromPlaylist: { origin, track in
                            viewModel.removeFromPlaylist(origin, track: track)
                        },
                        onMoveItem: { itemId, sourceIndex, destinationIndex, destinationSource in
                            let offset = capturedCurrentIndex + 1
                            viewModel.moveQueueItem(
                                byId: itemId,
                                from: sourceIndex + offset,
                                to: destinationIndex + offset,
                                destinationSource: destinationSource
                            )
                        }
                    )
                    .padding(.horizontal, TrackListLayoutMetrics.queueOuterContentPadding)

                    if queueProjection.isSmartShuffleRefining {
                        generatingMixIndicator
                    }

                    // Recommendations exhausted indicator
                    if queueProjection.recommendationsExhausted && queueProjection.isAutoplayEnabled {
                        VStack {
                            Spacer()
                            HStack(spacing: EnsembleDesign.Spacing.chipVertical) {
                                Image(systemName: EnsembleDesign.Icon.playlist)
                                    .font(.system(size: EnsembleScaffold.NowPlaying.smallIconSize))
                                Text("End of recommendations")
                                    .font(EnsembleDesign.Typography.stateMessage)
                            }
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                            .padding(.vertical, TrackListLayoutMetrics.rowInterItemSpacing + EnsembleDesign.Spacing.xs)
                        }
                    }
                #else
                    // macOS and tvOS: SwiftUI-based queue list
                    macOSQueueListView(
                        queueItemsToShow: queueItemsToShow,
                        hiddenQueueItemCount: hiddenQueueItemCount,
                        capturedCurrentIndex: capturedCurrentIndex
                    )
                #endif
            } else {
                // Empty state
                VStack(spacing: TrackListLayoutMetrics.rowHorizontalPadding) {
                    Image(systemName: EnsembleDesign.Icon.playlist)
                        .font(.system(size: EnsembleScaffold.NowPlaying.emptyIconSize))
                        .foregroundColor(EnsembleDesign.Color.primaryText.opacity(EnsembleScaffold.NowPlaying.lyricFutureOpacity))

                    Text("Queue is empty")
                        .font(EnsembleDesign.Typography.actionLabel)
                        .foregroundColor(EnsembleDesign.Color.primaryText.opacity(EnsembleScaffold.NowPlaying.lyricIndicatorFilledOpacity))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, EnsembleScaffold.NowPlaying.emptyVerticalPadding)
            }
        }
    }

    // MARK: - macOS and tvOS Queue List (SwiftUI-native, no UIKit dependency)

    #if os(macOS) || os(tvOS)
        @ViewBuilder
        private func macOSQueueListView(
            queueItemsToShow: [QueueItem],
            hiddenQueueItemCount: Int,
            capturedCurrentIndex: Int
        ) -> some View {
            if queueProjection.showHistory {
                // History list
                List {
                    // Newest first, as on iOS; `index` stays the stored position.
                    ForEach(Array(queueProjection.playbackHistory.enumerated().reversed()), id: \.element.id) { index, item in
                        tappableRow(macOSQueueRow(item: item, isAutoplay: false)) { viewModel.playFromHistory(at: index) }
                            .listRowBackground(Color.clear)
                            .contextMenu { historyContextMenu(for: item) }
                    }
                }
                .listStyle(.plain)
                .modifier(ClearScrollContentBackgroundModifier())
            } else {
                // Queue list with drag-to-reorder
                List {
                    ForEach(Array(queueItemsToShow.enumerated()), id: \.element.id) { index, item in
                        tappableRow(
                            macOSQueueRow(
                                item: item,
                                isAutoplay: item.source == .autoplay,
                                contextMenu: AnyView(queueContextMenu(for: item, at: capturedCurrentIndex + 1 + index))
                            )
                        ) { viewModel.playFromQueue(at: capturedCurrentIndex + 1 + index) }
                            .listRowBackground(Color.clear)
                            .contextMenu { queueContextMenu(for: item, at: capturedCurrentIndex + 1 + index) }
                            #if os(macOS)
                            .onDrag {
                                macOSDraggingQueueItemID = item.id
                                return NSItemProvider(object: item.id as NSString)
                            }
                            .onDrop(
                                of: [.text],
                                delegate: MacOSQueueDropDelegate(
                                    targetItemID: item.id,
                                    visibleItems: queueItemsToShow,
                                    queueOffset: capturedCurrentIndex + 1,
                                    draggingItemID: $macOSDraggingQueueItemID,
                                    onMove: { itemID, sourceIndex, destinationIndex in
                                        triggerQueueReorderFeedback()
                                        viewModel.moveQueueItem(
                                            byId: itemID,
                                            from: sourceIndex,
                                            to: destinationIndex
                                        )
                                    }
                                )
                            )
                            #endif
                    }
                    if hiddenQueueItemCount > 0 {
                        Text("\(hiddenQueueItemCount) more songs")
                            .font(EnsembleDesign.Typography.rowSecondary)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .modifier(ClearScrollContentBackgroundModifier())

                if queueProjection.isSmartShuffleRefining {
                    generatingMixIndicator
                }

                // Recommendations exhausted indicator
                if queueProjection.recommendationsExhausted && queueProjection.isAutoplayEnabled {
                    HStack(spacing: EnsembleDesign.Spacing.chipVertical) {
                        Image(systemName: EnsembleDesign.Icon.playlist)
                            .font(.system(size: EnsembleScaffold.NowPlaying.smallIconSize))
                        Text("End of recommendations")
                            .font(EnsembleDesign.Typography.stateMessage)
                    }
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
                    .padding(.vertical, TrackListLayoutMetrics.rowInterItemSpacing)
                }
            }
        }

        /// macOS rows take a click; on tvOS the row is a button, so the remote can focus and click it.
        @ViewBuilder
        private func tappableRow(_ row: some View, action: @escaping () -> Void) -> some View {
            #if os(tvOS)
            Button(action: action) { row }
            #else
            row.contentShape(Rectangle()).onTapGesture(perform: action)
            #endif
        }

        /// Single row for the macOS queue/history list
        private func macOSQueueRow(item: QueueItem, isAutoplay: Bool, contextMenu: AnyView? = nil) -> some View {
            HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
                // Artwork thumbnail
                ArtworkView(track: item.track, size: .tiny, cornerRadius: ArtworkCornerRadius.square(for: .tiny))

                // Track info
                VStack(alignment: .leading, spacing: TrackListLayoutMetrics.primarySecondaryTextSpacing) {
                    HStack(spacing: TrackListLayoutMetrics.rowTightAccessoryGap) {
                        if isAutoplay {
                            Image(systemName: EnsembleDesign.Icon.aurora)
                                .font(EnsembleDesign.Typography.overflowIcon)
                                .foregroundColor(EnsembleDesign.Color.generated)
                        }
                        Text(item.track.title)
                            .font(EnsembleDesign.Typography.stateMessage)
                            .foregroundColor(isAutoplay ? EnsembleDesign.Color.generated : EnsembleDesign.Color.primaryText)
                            .lineLimit(1)
                    }
                    if let artist = item.track.artistName, !artist.isEmpty {
                        Text(artist)
                            .font(EnsembleDesign.Typography.rowSecondary)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer()

                #if os(macOS) // tvOS: reordering is in the long-press menu
                Image(systemName: EnsembleDesign.Icon.dragReorder)
                    .font(EnsembleDesign.Typography.overflowIcon)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
                #endif

                #if !os(tvOS) // tvOS: the long-press menu replaces the overflow button
                if let contextMenu {
                    Menu {
                        contextMenu
                    } label: {
                        Image(systemName: EnsembleDesign.Icon.trackActionsCircle)
                            .font(EnsembleDesign.Typography.overflowIcon)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                #endif
            }
            .padding(.vertical, EnsembleScaffold.UtilityRow.halfRowVerticalPadding)
        }

        #if os(macOS)
        private func triggerQueueReorderFeedback() {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }

        private struct MacOSQueueDropDelegate: DropDelegate {
            let targetItemID: String
            let visibleItems: [QueueItem]
            let queueOffset: Int
            @Binding var draggingItemID: String?
            let onMove: (String, Int, Int) -> Void

            func dropEntered(info _: DropInfo) {
                guard let sourceItemID = draggingItemID,
                      sourceItemID != targetItemID,
                      let sourceVisibleIndex = visibleItems.firstIndex(where: { $0.id == sourceItemID }),
                      let targetVisibleIndex = visibleItems.firstIndex(where: { $0.id == targetItemID })
                else { return }

                let destinationVisibleIndex = targetVisibleIndex > sourceVisibleIndex ? targetVisibleIndex + 1 : targetVisibleIndex

                onMove(
                    sourceItemID,
                    queueOffset + sourceVisibleIndex,
                    queueOffset + destinationVisibleIndex
                )
            }

            func dropUpdated(info _: DropInfo) -> DropProposal? {
                guard draggingItemID != nil else {
                    return DropProposal(operation: .cancel)
                }
                return DropProposal(operation: .move)
            }

            func performDrop(info _: DropInfo) -> Bool {
                draggingItemID = nil
                return true
            }
        }
        #endif

        /// Context menu for queue items
        @ViewBuilder
        private func queueContextMenu(for item: QueueItem, at absoluteIndex: Int) -> some View {
            #if os(tvOS)
            // tvOS has no drag reordering: the long-press menu moves the row instead.
            let firstUpcoming = queueProjection.currentQueueIndex + 1
            Group {
                if absoluteIndex > firstUpcoming {
                    Button { viewModel.moveQueueItem(byId: item.id, from: absoluteIndex, to: firstUpcoming) } label: {
                        Label("Play Next", systemImage: "text.insert")
                    }
                    Button { viewModel.moveQueueItem(byId: item.id, from: absoluteIndex, to: absoluteIndex - 1) } label: {
                        Label("Move Up", systemImage: "arrow.up")
                    }
                }
                if absoluteIndex < queueProjection.queue.count - 1 {
                    Button { viewModel.moveQueueItem(byId: item.id, from: absoluteIndex, to: absoluteIndex + 2) } label: {
                        Label("Move Down", systemImage: "arrow.down")
                    }
                }
            }
            #endif
            sharedQueueContextMenuItems(
                for: item,
                context: .queue(canRemove: true),
                onRemoveFromQueue: {
                    viewModel.removeFromQueue(at: absoluteIndex)
                }
            )
        }

        /// Context menu for history items
        private func historyContextMenu(for item: QueueItem) -> some View {
            sharedQueueContextMenuItems(for: item, context: .history)
        }

        /// Shared queue/history actions keep menu wording aligned with media rows.
        private func sharedQueueContextMenuItems(
            for item: QueueItem,
            context: MediaMenuContext,
            onRemoveFromQueue: (() -> Void)? = nil
        ) -> some View {
            TrackActionsContextMenu(
                track: item.track,
                nowPlayingVM: viewModel,
                context: context,
                onAddToPlaylist: { selectedTrack in
                    presentPlaylistPicker(with: [selectedTrack], title: "Add to Playlist")
                },
                onGoToAlbum: {
                    if let destination = NavigationCoordinator.Destination.album(for: item.track) {
                        navigateFromNowPlaying(
                            to: destination
                        )
                    }
                },
                onGoToArtist: {
                    if let artistId = item.track.artistRatingKey {
                        navigateFromNowPlaying(
                            to: .artist(id: artistId, sourceKey: item.track.sourceCompositeKey)
                        )
                    }
                },
                onGetInfo: {
                    libraryItemInfoRequest = .track(item.track)
                },
                onRemoveFromQueue: onRemoveFromQueue,
                playlistOrigin: item.playlistOrigin
            )
        }
    #endif

    // MARK: - Secondary Controls (Relocated from Controls Card)

    private var secondaryControlsView: some View {
        HStack(spacing: EnsembleScaffold.NowPlaying.secondaryControlsSpacing) {
            #if !os(tvOS) // tvOS: shuffle and repeat are in the transport row
            // Shuffle
            Button(action: viewModel.toggleShuffle) {
                Image(systemName: EnsembleDesign.Icon.shuffle)
                    .font(EnsembleDesign.Typography.detailSubtitle)
                    .foregroundColor(playbackProjection.isShuffleEnabled ? EnsembleDesign.Color.accent : EnsembleDesign.Color.primaryText.opacity(EnsembleScaffold.NowPlaying.inactiveControlOpacity))
            }
            .accessibilityLabel("Shuffle")
            .accessibilityValue(playbackProjection.isShuffleEnabled ? "On" : "Off")

            // Repeat
            Button(action: viewModel.cycleRepeatMode) {
                Image(systemName: playbackProjection.repeatMode.icon)
                    .font(EnsembleDesign.Typography.detailSubtitle)
                    .foregroundColor(playbackProjection.repeatMode.isActive ? EnsembleDesign.Color.accent : EnsembleDesign.Color.primaryText.opacity(EnsembleScaffold.NowPlaying.inactiveControlOpacity))
            }
            .accessibilityLabel("Repeat")
            .accessibilityValue(repeatAccessibilityValue)
            #endif

            // SmartMix
            Button(action: viewModel.toggleSmartMix) {
                Image(systemName: EnsembleDesign.Icon.smartMix)
                    .font(EnsembleDesign.Typography.detailSubtitle)
                    .foregroundColor(smartMixColor)
            }
            .accessibilityLabel("Smart Mix")
            .accessibilityValue(queueProjection.isSmartMixEnabled ? "On" : "Off")

            // Autoplay — dimmed and non-interactive when offline (no network for recommendations)
            Button(action: viewModel.toggleAutoplay) {
                Image(systemName: autoplayIcon)
                    .font(EnsembleDesign.Typography.detailSubtitle)
                    .foregroundColor(autoplayColor)
            }
            .accessibilityLabel("Autoplay")
            .accessibilityValue(queueProjection.isAutoplayEnabled ? "On" : "Off")
            .disabled(!deps.networkMonitor.isConnected)
            .opacity(!deps.networkMonitor.isConnected ? EnsembleScaffold.NowPlaying.offlineControlOpacity : 1.0)
        }
        .chromelessMediaControlButton()
        .if(!EnsembleDesign.Performance.prefersReducedVisualEffects) { view in
            view.ensembleStandardShadow()
        }
    }

    /// Shown under the queue while a Smart Shuffle is still fetching similar songs and may reorder it.
    private var generatingMixIndicator: some View {
        HStack(spacing: EnsembleDesign.Spacing.chipVertical) {
            ProgressView()
                .controlSize(.small)
            Text("Generating mix…")
                .font(EnsembleDesign.Typography.stateMessage)
        }
        .foregroundColor(EnsembleDesign.Color.secondaryText)
        .padding(.vertical, TrackListLayoutMetrics.rowInterItemSpacing)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("queue.generatingMix")
    }

    private var autoplayIcon: String {
        EnsembleDesign.Icon.infinity
    }

    private var repeatAccessibilityValue: String {
        switch playbackProjection.repeatMode {
        case .off: return "Off"
        case .all: return "All"
        case .one: return "One"
        }
    }

    private var autoplayColor: Color {
        queueProjection.isAutoplayEnabled
            ? EnsembleDesign.Color.accent
            : EnsembleDesign.Color.primaryText.opacity(EnsembleScaffold.NowPlaying.inactiveControlOpacity)
    }

    private var smartMixColor: Color {
        queueProjection.isSmartMixEnabled
            ? EnsembleDesign.Color.accent
            : EnsembleDesign.Color.primaryText.opacity(EnsembleScaffold.NowPlaying.inactiveControlOpacity)
    }

    // MARK: - Helper Methods

    private var trackInteractionModel: TrackRowInteractionModel {
        .nowPlayingActions(
            nowPlayingVM: viewModel,
            deps: deps,
            onNavigate: navigateFromNowPlaying(to:),
            recentPlaylistTitle: lastPlaylistQuickTarget?.title
        ) { tracks in
            presentPlaylistPicker(with: tracks, title: "Add to Playlist")
        } onGetInfo: { track in
            libraryItemInfoRequest = .track(track)
        }
    }

    private func presentPlaylistPicker(
        with tracks: [Track],
        title: String,
        createsPlaylistAcrossSources: Bool = false
    ) {
        guard !tracks.isEmpty else {
            deps.toastCenter.show(
                ToastPayload(
                    style: .warning,
                    iconSystemName: EnsembleDesign.Icon.error,
                    title: "No tracks available",
                    message: "Try again in a moment.",
                    dedupeKey: "playlist-picker-empty-\(title)"
                )
            )
            return
        }
        playlistActionRequest = PlaylistActionPresentationHost.request(
            for: tracks,
            title: title,
            createsPlaylistAcrossSources: createsPlaylistAcrossSources
        )
    }

    private func navigateFromNowPlaying(to destination: NavigationCoordinator.Destination) {
        navigationCoordinator.navigateFromNowPlaying(to: destination)
        if let dismissNowPlaying {
            dismissNowPlaying()
        } else {
            dismiss()
        }
    }
}
