import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

public struct GenresView: View {
    public enum PresentationMode {
        case compactRoot
        case selectionColumn
    }

    let libraryVM: LibraryViewModel
    let nowPlayingVM: NowPlayingViewModel
    private let presentationMode: PresentationMode
    private let externalSelectedGenre: Binding<DisplayGenre?>?
    private let genreSnapshotCache: BrowseSnapshotCache<GenreBrowseSnapshot>
    @Environment(NavigationCoordinator.self) private var navigationCoordinator

    public init(
        libraryVM: LibraryViewModel,
        nowPlayingVM: NowPlayingViewModel,
        presentationMode: PresentationMode = .compactRoot,
        selectedGenre: Binding<DisplayGenre?>? = nil
    ) {
        self.libraryVM = libraryVM
        self.nowPlayingVM = nowPlayingVM
        self.genreSnapshotCache = libraryVM.genreBrowse
        self.presentationMode = presentationMode
        self.externalSelectedGenre = selectedGenre
    }

    private var filteredGenres: [DisplayGenre] {
        genreSnapshot.displayGenres
    }

    private var genreFilterOptions: Binding<FilterOptions> {
        Binding(
            get: { libraryVM.genresFilterOptions },
            set: { libraryVM.genresFilterOptions = $0 }
        )
    }

    public var body: some View {
        LibraryBrowseScreen(
            title: "Genres",
            loadingTitle: "Loading genres…",
            state: LibraryBrowseState(
                isLoading: genreSnapshot.phase != .idle,
                hasContent: genreSnapshot.hasVisibleContent
            ),
            empty: LibraryBrowseEmptyState(
                title: "No Genres",
                icon: EnsembleDesign.Icon.genreEmpty,
                recovery: libraryVM.emptyStateRecovery(message: "No genres found in enabled libraries")
            ),
            search: LibraryBrowseSearch(
                text: genreFilterOptions.searchText,
                prompt: "Filter genres",
                isVisible: isGenreBrowseSearchVisible,
                usesNavigationBarDrawer: true
            ),
            refresh: { await libraryVM.refreshFromServer() },
            content: { rootContent }
        )
    }

    private var genreSnapshot: GenreBrowseSnapshot {
        genreSnapshotCache.snapshot
    }

    private var isGenreBrowseSearchVisible: Bool {
        // The list column keeps its own search; a genre beside it filters inline.
        if presentationMode == .selectionColumn { return true }
        return selectedGenre == nil &&
        navigationCoordinator.pathSnapshot(for: .genres).isEmpty &&
        !navigationCoordinator.isRouteTransitionActive(for: .genres)
    }

    @ViewBuilder
    private var rootContent: some View {
        switch presentationMode {
        case .compactRoot:
            genreListView
        case .selectionColumn:
            NativeBrowseScrollView {
                ForEach(filteredGenres) { genre in
                    Button { setSelectedGenre(genre) } label: {
                        genreRow(genre)
                            .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)
                            .padding(.vertical, TrackListLayoutMetrics.rowVerticalPadding)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .browseSelectionBackground(isSelected: selectedGenre?.id == genre.id)
                    .padding(.horizontal, EnsembleScaffold.BrowseSelection.outerHorizontalPadding)
                    .id(genre.id)
                }
            }
            .accessibilityIdentifier("browse.genres")
        }
    }

    private var selectedGenre: DisplayGenre? {
        externalSelectedGenre?.wrappedValue
    }

    private func setSelectedGenre(_ genre: DisplayGenre?) {
        externalSelectedGenre?.wrappedValue = genre
    }

    private var genreListView: some View {
        List {
            ForEach(filteredGenres) { genre in
                Button {
                    openGenrePage(genre)
                } label: {
                    genreRow(genre)
                }
                .buttonStyle(.plain)
                .genreListRowPadding()
            }
        }
        .listStyle(.plain)
        .foregroundScrollActivity()
    }

    private func openGenrePage(_ genre: DisplayGenre) {
        let targetTab = navigationCoordinator.selectedTab
        navigationCoordinator.beginRouteTransition(in: targetTab)
        navigationCoordinator.push(.displayGenre(id: genre.id), in: targetTab)
    }

    private func genreRow(_ genre: DisplayGenre) -> some View {
        HStack {
            Text(genre.title)
                .font(EnsembleDesign.Typography.rowPrimary)
                .lineLimit(1)
                .foregroundColor(EnsembleDesign.Color.primaryText)

            Spacer()
        }
        .contentShape(Rectangle())
    }
}

struct GenreDetailContentView: View {
    @Bindable var libraryVM: LibraryViewModel
    @Environment(DependencyContainer.self) private var dependencies
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    let genre: DisplayGenre
    let nowPlayingVM: NowPlayingViewModel
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @State private var showFilterSheet = false
    @State private var shuffleRequested: Bool?

    init(
        libraryVM: LibraryViewModel,
        genre: DisplayGenre,
        nowPlayingVM: NowPlayingViewModel
    ) {
        self.libraryVM = libraryVM
        self.genre = genre
        self.nowPlayingVM = nowPlayingVM
    }

    var body: some View {
        let genreAlbums = albums(for: genre)
        let albums = filteredAndSortedAlbums(from: genreAlbums)
        let displayAlbums = DisplayAlbum.group(albums, preferences: settingsManager.mergingPreferences)
        let sections = albumSections(from: displayAlbums)

        genreAlbumList(
            albums: displayAlbums,
            sections: sections,
            emptyTitle: genreAlbums.isEmpty ? "No Albums" : "No Matching Albums"
        )
        .task(id: shuffleRequested) {
            guard let shuffle = shuffleRequested else { return }
            let tracks = await libraryVM.playbackTracks(for: displayAlbums)
            guard !Task.isCancelled else { return }
            shuffleRequested = nil
            guard !tracks.isEmpty else { return }
            if shuffle {
                nowPlayingVM.shufflePlay(tracks: tracks)
            } else {
                nowPlayingVM.play(tracks: tracks)
            }
        }
        .onDisappear { shuffleRequested = nil }
        .collapsingDetailHeaderTitle(genre.title)
        .genreAlbumSearchable(text: $libraryVM.genreDetailAlbumFilterOptions.searchText)
        .toolbar {
            EnsembleBrowseToolbar(isVisible: !genreAlbums.isEmpty) {
                filterButton
                sortMenu
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            FilterSheet(
                filterOptions: $libraryVM.genreDetailAlbumFilterOptions,
                availableArtists: availableArtists(from: genreAlbums),
                showYearFilter: true,
                showArtistFilter: true,
                showHideSingles: true
            )
        }
    }

    private func genreHeader(albums: [DisplayAlbum]) -> some View {
        MediaDetailSurface<EmptyView>.PlaybackHeader(
            title: genre.title,
            subtitle: "\(albums.count) album\(albums.count == 1 ? "" : "s")",
            isDisabled: shuffleRequested != nil || !libraryVM.hasPlaybackTracks(for: albums),
            artwork: {
                MediaDetailSurface<EmptyView>.SymbolArtwork(
                    systemImage: EnsembleDesign.Icon.genre,
                    foregroundColor: EnsembleDesign.Color.accent
                )
            },
            play: { shuffleRequested = false },
            shuffle: { shuffleRequested = true }
        )
    }

    private func genreAlbumList(
        albums: [DisplayAlbum],
        sections: [LibraryViewModel.AlbumSection],
        emptyTitle: String
    ) -> some View {
        ScrollViewReader { proxy in
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.none) {
                        genreHeader(albums: albums)

                        if albums.isEmpty {
                            LargeScreenPlaceholderView(systemImage: EnsembleDesign.Icon.album, title: emptyTitle)
                        } else {
                            AlbumGrid(
                                albums: albums,
                                sections: isSortIndexed ? sections : nil,
                                nowPlayingVM: nowPlayingVM,
                                navigationCoordinator: navigationCoordinator
                            )
                        }
                    }
                }
                .libraryScrollIndexOverlay(.centered) {
                    if isSortIndexed && !sections.isEmpty && ScrollIndex.isVisible(forContainerWidth: geometry.size.width) {
                        ScrollIndex(
                            letters: sections.map { $0.letter },
                            currentLetter: .constant(nil),
                            onLetterTap: { letter in
                                proxy.scrollTo(letter, anchor: .top)
                            }
                        )
                    }
                }
                .foregroundScrollActivity()
            }
        }
    }

    private var filterButton: some View {
        EnsembleBrowseFilterButton(
            title: "Filter Genre Albums",
            hasActiveFilters: libraryVM.genreDetailAlbumFilterOptions.hasActiveFilters
        ) {
            showFilterSheet = true
        }
    }

    private var sortMenu: some View {
        EnsembleBrowseSortMenu(
            model: libraryVM,
            options: AlbumSortOption.allCases,
            option: \.genreDetailAlbumSortOption,
            filterOptions: \.genreDetailAlbumFilterOptions
        )
        .accessibilityLabel("Sort Genre Albums")
    }

    private func albums(for genre: DisplayGenre) -> [Album] {
        libraryVM.albums
            .filter { genre.matches(album: $0) }
            .sorted { left, right in
                let result = left.title.sortingKey.localizedStandardCompare(right.title.sortingKey)
                if result == .orderedSame {
                    return left.sourceScopedID < right.sourceScopedID
                }
                return result == .orderedAscending
            }
    }

    private func filteredAndSortedAlbums(from albums: [Album]) -> [Album] {
        let filtered = MediaFilterEngine.filterAlbums(
            albums,
            with: libraryVM.genreDetailAlbumFilterOptions,
            configuration: .library
        )
        return sortedAlbums(filtered)
    }

    private func sortedAlbums(_ albums: [Album]) -> [Album] {
        let ascending = libraryVM.genreDetailAlbumFilterOptions.sortDirection == .ascending

        switch libraryVM.genreDetailAlbumSortOption {
        case .title:
            return sortByString(albums, ascending: ascending) { $0.title.sortingKey }
        case .artist:
            return sortByString(albums, ascending: ascending) { ($0.artistName ?? "").sortingKey }
        case .albumArtist:
            return sortByString(albums, ascending: ascending) { ($0.albumArtist ?? "").sortingKey }
        case .year:
            return sortAlbums(albums, ascending: ascending) { ($0.year ?? 0, $1.year ?? 0) }
        case .dateAdded:
            return sortAlbums(albums, ascending: ascending) { ($0.dateAdded ?? .distantPast, $1.dateAdded ?? .distantPast) }
        case .dateModified:
            return sortAlbums(albums, ascending: ascending) { ($0.dateModified ?? .distantPast, $1.dateModified ?? .distantPast) }
        case .rating:
            return sortAlbums(albums, ascending: ascending) { ($0.rating, $1.rating) }
        }
    }

    private func sortByString(_ albums: [Album], ascending: Bool, key: (Album) -> String) -> [Album] {
        albums.sorted { left, right in
            let result = key(left).localizedStandardCompare(key(right))
            if result == .orderedSame {
                return left.sourceScopedID < right.sourceScopedID
            }
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
    }

    private func sortAlbums<Value: Comparable>(
        _ albums: [Album],
        ascending: Bool,
        values: (Album, Album) -> (Value, Value)
    ) -> [Album] {
        albums.sorted { left, right in
            let compared = values(left, right)
            if compared.0 == compared.1 {
                return left.sourceScopedID < right.sourceScopedID
            }
            return ascending ? compared.0 < compared.1 : compared.0 > compared.1
        }
    }

    private func albumSections(from albums: [DisplayAlbum]) -> [LibraryViewModel.AlbumSection] {
        let grouped = Dictionary(grouping: albums) { indexingLetter(for: $0) }
        return grouped.map { LibraryViewModel.AlbumSection(letter: $0.key, albums: $0.value) }
            .sorted {
                if $0.letter == "#" { return false }
                if $1.letter == "#" { return true }
                return libraryVM.genreDetailAlbumFilterOptions.sortDirection == .ascending
                    ? $0.letter < $1.letter
                    : $0.letter > $1.letter
            }
    }

    private var isSortIndexed: Bool {
        switch libraryVM.genreDetailAlbumSortOption {
        case .title, .artist, .albumArtist:
            return true
        case .year, .dateAdded, .dateModified, .rating:
            return false
        }
    }

    private func indexingLetter(for album: DisplayAlbum) -> String {
        switch libraryVM.genreDetailAlbumSortOption {
        case .title:
            return album.title.indexingLetter
        case .artist:
            return (album.artistName ?? album.title).indexingLetter
        case .albumArtist:
            return (album.albumArtist ?? album.title).indexingLetter
        case .year, .dateAdded, .dateModified, .rating:
            return album.title.indexingLetter
        }
    }

    private func availableArtists(from albums: [Album]) -> [String] {
        Array(Set(albums.compactMap { $0.artistName ?? $0.albumArtist })).sorted()
    }
}

private struct GenreAlbumSearchModifier: ViewModifier {
    @Binding var text: String

    func body(content: Content) -> some View {
        #if os(iOS)
        content.searchable(
            text: $text,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: "Filter albums"
        )
        #else
        content.detailSearchable(text: $text, prompt: "Filter albums")
        #endif
    }
}

private extension View {
    func genreAlbumSearchable(text: Binding<String>) -> some View {
        modifier(GenreAlbumSearchModifier(text: text))
    }

    func genreListRowPadding() -> some View {
        modifier(GenreListRowPaddingModifier())
    }
}

private struct GenreListRowPaddingModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)
            .padding(.vertical, TrackListLayoutMetrics.rowVerticalPadding)
            .listRowInsets(EdgeInsets())
        #else
        content
        #endif
    }
}
