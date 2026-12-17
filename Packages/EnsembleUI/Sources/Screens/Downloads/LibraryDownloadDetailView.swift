#if !os(tvOS)
import EnsembleDesignTokens
import EnsembleCore
import EnsemblePersistence
import SwiftUI

/// Detail view showing all downloaded tracks for a library (sourceCompositeKey),
/// regardless of which target type triggered the download.
struct LibraryDownloadDetailView: View {
    @State private var viewModel: LibraryDownloadDetailViewModel
    let nowPlayingVM: NowPlayingViewModel
    @AppStorage(AudioQualityPreference.downloadQualityKey)
    private var downloadQuality = AudioQualityPreference.defaultDownloadQuality

    init(
        sourceCompositeKey: String,
        title: String,
        nowPlayingVM: NowPlayingViewModel,
        dependencies: DependencyContainer
    ) {
        self._viewModel = State(initialValue: LibraryDownloadDetailViewModel(
            sourceCompositeKey: sourceCompositeKey,
            title: title,
            downloadManager: dependencies.downloadManager,
            offlineDownloadService: dependencies.offlineDownloadService
        ))
        self.nowPlayingVM = nowPlayingVM
    }

    var body: some View {
        ScrollView {
            VStack(spacing: EnsembleDesign.Spacing.none) {
                detailHeader
                trackListSection
            }
        }
        .collapsingDetailHeaderTitle(viewModel.title)
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .navigationBarTrailing) {
                retryAllButton
            }
            #else
            EnsembleToolbarLeadingSpacer()
            ToolbarItem(placement: .primaryActionIfAvailable) {
                retryAllButton
            }
            #endif
        }
        .task {
            viewModel.start()
            await viewModel.refresh()
        }
        .refreshable {
            await viewModel.refresh()
        }
        .refreshCommand {
            await viewModel.refresh()
        }
    }

    private var detailHeader: some View {
        MediaDetailSurface<EmptyView>.PlaybackHeader(
            title: viewModel.title,
            subtitle: headerSubtitle,
            isDisabled: viewModel.playableTracks.isEmpty,
            artwork: {
                MediaDetailSurface<EmptyView>.SymbolArtwork(
                    systemImage: EnsembleDesign.Icon.libraryBuilding,
                    foregroundColor: EnsembleDesign.Color.accent
                )
            },
            play: { nowPlayingVM.play(tracks: viewModel.playableTracks) },
            shuffle: { nowPlayingVM.shufflePlay(tracks: viewModel.playableTracks) },
            extraContent: {
                DownloadDetailProgress(
                    completedCount: viewModel.liveCompletedCount,
                    totalCount: viewModel.liveTotalCount,
                    progress: viewModel.liveProgress,
                    status: viewModel.liveStatus
                )
            }
        )
    }

    // MARK: - Track List

    @ViewBuilder
    private var trackListSection: some View {
        if viewModel.isLoading && viewModel.tracks.isEmpty {
            EnsembleStateScaffold(
                kind: .loading,
                title: "Loading tracks…",
                presentation: .compactFooter
            )
        } else if viewModel.tracks.isEmpty {
            EnsembleStateScaffold(
                kind: .empty,
                title: "No downloaded tracks",
                message: "in this library.",
                presentation: .compactFooter
            )
        } else {
            DownloadQueueStatusBanner(
                tracks: viewModel.tracks,
                queueStatusReason: viewModel.queueStatusReason
            )

            MediaDetailSurface<EmptyView>.ListCard {
                DownloadTrackRowsList(
                    rows: viewModel.tracks,
                    playableTracks: viewModel.playableTracks,
                    currentQuality: downloadQuality,
                    retryDownload: { row in await viewModel.retryDownload(row: row) },
                    playTracks: { tracks, index in
                        nowPlayingVM.play(tracks: tracks, startingAt: index)
                    }
                )
            }
        }
    }

    // MARK: - Retry All Button

    @ViewBuilder
    private var retryAllButton: some View {
        if viewModel.failedCount > 0 {
            Button {
                Task { await viewModel.retryAllFailed() }
            } label: {
                Label("Retry All Failed", systemImage: EnsembleDesign.Icon.retry)
            }
        }
    }

    // MARK: - Helpers

    private var headerSubtitle: String {
        let size = MediaFormatters.bytes(viewModel.liveDownloadedBytes)
        let count = viewModel.liveTotalCount
        if count > 0 {
            let noun = count == 1 ? "track" : "tracks"
            return "\(count) \(noun) \u{2022} \(size)"
        }
        return size
    }

}
#endif
