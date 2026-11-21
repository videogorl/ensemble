import EnsembleCore
import EnsembleUI
import SwiftUI

/// Search: the system search field and keyboard, then Recent Searches or the result shelves in the order
/// `SearchViewModel` ranks them.
struct TVSearchView: View {
    @Bindable var viewModel: SearchViewModel
    @Environment(TVShell.self) private var shell
    @Environment(DependencyContainer.self) private var container

    private var hasQuery: Bool { !viewModel.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        Group {
            if !hasQuery {
                recents
            } else if viewModel.isSearching && viewModel.orderedSections.isEmpty {
                EnsembleStateScaffold(kind: .loading, title: "Searching…")
            } else if let message = viewModel.searchError {
                EnsembleStateScaffold(kind: .error, title: "Search Failed", message: message)
            } else if viewModel.orderedSections.isEmpty {
                EnsembleStateScaffold(
                    kind: .empty, title: "No Results",
                    message: "Nothing in your library matches “\(viewModel.searchQuery)”.",
                    iconSystemName: "magnifyingglass"
                )
            } else {
                results
            }
        }
        .searchable(text: $viewModel.searchQuery, prompt: "Songs, artists, albums, playlists")
        // The same Library / Apple Music scope as the iPhone, offered only while Apple Music is a source.
        .searchScopes($viewModel.scope) {
            if container.accountManager.isAppleMusicEnabled {
                ForEach(SearchScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        }
        .onChange(of: container.accountManager.isAppleMusicEnabled) { _, enabled in
            if !enabled, viewModel.scope == .appleMusic { viewModel.scope = .library }
        }
        .onSubmit(of: .search) { viewModel.commitCurrentSearch() }
        .task { viewModel.start() }
    }

    @ViewBuilder
    private var recents: some View {
        if viewModel.recentSearches.isEmpty {
            EnsembleStateScaffold(
                kind: .empty, title: "Search Your Library",
                message: "Find songs, artists, albums and playlists.", iconSystemName: "magnifyingglass"
            )
        } else {
            VStack(alignment: .leading, spacing: 16) {
                Text("Recent Searches").font(.title3.weight(.bold))
                ForEach(viewModel.recentSearches.prefix(8), id: \.self) { query in
                    Button { viewModel.searchQuery = query } label: {
                        Label(query, systemImage: "clock.arrow.circlepath")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer()
            }
            .focusSection()
        }
    }

    private var results: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                ForEach(viewModel.orderedSections, id: \.self) { section in
                    switch section {
                    case .artists where !viewModel.displayArtistResults.isEmpty:
                        TVShelf(title: section.displayTitle, items: viewModel.displayArtistResults) {
                            TVArtistCard(artist: $0, width: TVMetrics.artistShelfCard)
                        }
                    case .albums where !viewModel.displayAlbumResults.isEmpty:
                        TVShelf(title: section.displayTitle, items: viewModel.displayAlbumResults) {
                            TVAlbumCard(album: $0, width: TVMetrics.shelfCard)
                        }
                    case .playlists where !viewModel.displayPlaylistResults.isEmpty:
                        TVShelf(title: section.displayTitle, items: viewModel.displayPlaylistResults) {
                            TVPlaylistCard(playlist: $0, width: TVMetrics.shelfCard)
                        }
                    case .songs where !viewModel.trackResults.isEmpty:
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.displayTitle).font(.title3.weight(.bold))
                            ForEach(viewModel.trackResults.prefix(20)) { track in
                                TVTrackRow(track: track) { shell.play([track]) }
                            }
                        }
                        .focusSection()
                    default:
                        EmptyView()
                    }
                }
            }
        }
        .scrollClipDisabled()
    }
}
