import EnsembleCloud
import EnsembleCore
import EnsembleDomain
import SwiftUI

/// A read-only line in a context menu's Stats or Sources section.
struct MediaMenuInfoRow: Hashable {
    let title: String
    var subtitle: String?
}

/// A titled group of read-only rows, rendered after an item's actions.
struct MediaMenuInfoSection: Hashable {
    let title: String
    let rows: [MediaMenuInfoRow]
}

enum MediaMenuInfo {
    /// The Stats section (when figures are known) followed by the Sources section in the order playback pulls
    /// from them.
    @MainActor
    static func sections(
        stats: MediaItemStats?,
        sourceKeys: [String?],
        deps: DependencyContainer
    ) -> [MediaMenuInfoSection] {
        let statsRows = stats.map(rows(for:)) ?? []
        let sources = sourceRows(sourceKeys, deps: deps)
        return [
            statsRows.isEmpty ? nil : MediaMenuInfoSection(title: "Stats", rows: statsRows),
            sources.isEmpty ? nil : MediaMenuInfoSection(title: sources.count == 1 ? "Source" : "Sources", rows: sources)
        ].compactMap { $0 }
    }

    static func rows(for stats: MediaItemStats) -> [MediaMenuInfoRow] {
        var rows: [MediaMenuInfoRow] = []
        if let trackCount = stats.trackCount {
            let songs = count(trackCount, "song")
            rows.append(MediaMenuInfoRow(
                title: stats.albumCount.map { "\(count($0, "album")), \(songs)" } ?? songs,
                subtitle: stats.duration > 0 ? MediaFormatters.collectionDuration(stats.duration) : nil
            ))
        } else {
            rows.append(MediaMenuInfoRow(title: MediaFormatters.trackClock(stats.duration)))
        }
        if let playCount = stats.playCount {
            rows.append(MediaMenuInfoRow(title: StatsFormat.plays(playCount)))
        }
        if stats.downloadedCount > 0 {
            let total = stats.trackCount ?? 1
            rows.append(MediaMenuInfoRow(
                title: stats.downloadedCount >= total ? "Downloaded" : "\(stats.downloadedCount) of \(total) downloaded"
            ))
        }
        return rows
    }

    /// One row per source, ordered by merging priority.
    @MainActor
    static func sourceRows(_ sourceKeys: [String?], deps: DependencyContainer) -> [MediaMenuInfoRow] {
        var seen = Set<String>()
        let keys = deps.settingsManager.mergingPreferences.ordered(
            sourceKeys.compactMap { $0 }.filter { seen.insert($0).inserted },
            sourceKey: { $0 }
        )
        return keys.compactMap { key -> MediaMenuInfoRow? in
            guard let sourceType = MediaSourceIdentity.sourceType(from: key),
                  let presentation = deps.accountManager.sourcePresentation(for: key) else { return nil }
            return MediaMenuInfoRow(title: mediaDetailSourceLabel(
                sourceType: sourceType,
                presentation: presentation,
                demoModeEnabled: deps.settingsManager.demoModeEnabled
            ))
        }
    }

    private static func count(_ value: Int, _ noun: String) -> String {
        "\(value.formatted()) \(noun)\(value == 1 ? "" : "s")"
    }
}

struct MediaMenuInfoSections: View {
    let sourceKeys: [String?]
    var stats: MediaItemStats?
    /// Identifies the item in the stats store when its figures are loaded.
    var statsKey: String?
    var loadStats: (@MainActor () async throws -> MediaItemStats)?
    var playlistServerKeys: Set<String> = []

    @Environment(DependencyContainer.self) private var deps

    var body: some View {
        let shownStats = stats ?? statsKey.flatMap(deps.mediaItemStatsStore.stats(for:))
        Group {
            ForEach(MediaMenuInfo.sections(stats: shownStats, sourceKeys: sourceKeys, deps: deps), id: \.self) { section in
                Section(section.title) {
                    ForEach(section.rows, id: \.self) { row in
                        // A menu row reads its first text as the title, its second as the subtitle.
                        Button {} label: {
                            Text(row.title)
                            if let subtitle = row.subtitle {
                                Text(subtitle)
                            }
                        }
                        .disabled(true)
                    }
                }
            }
        }
        .task {
            guard stats == nil, let statsKey, let loadStats else { return }
            let downloadChanges = deps.libraryChanges.events([.downloadsChanged])
            await refresh(statsKey, load: loadStats)
            for await _ in downloadChanges {
                await refresh(statsKey, load: loadStats)
            }
        }
        .task {
            guard !playlistServerKeys.isEmpty, let statsKey, let loadStats else { return }
            for await event in deps.syncCoordinator.events() {
                guard case .playlistsRefreshed(let serverKey) = event, playlistServerKeys.contains(serverKey) else {
                    continue
                }
                await refresh(statsKey, load: loadStats)
            }
        }
    }

    private func refresh(_ statsKey: String, load: @MainActor () async throws -> MediaItemStats) async {
        do {
            try await deps.mediaItemStatsStore.refresh(statsKey, load: load)
        } catch {
            EnsembleLogger.debug("MediaMenuInfoSections: stats unavailable: \(error.localizedDescription)")
        }
    }
}

extension MediaMenuInfoSections {
    @MainActor
    static func albums(_ albums: [Album], deps: DependencyContainer) -> MediaMenuInfoSections {
        MediaMenuInfoSections(
            sourceKeys: albums.map(\.sourceCompositeKey),
            statsKey: "album:" + albums.map(\.sourceScopedID).joined(separator: ",")
        ) {
            try await .album(
                albums,
                repository: deps.libraryRepository,
                preferences: deps.settingsManager.mergingPreferences
            )
        }
    }

    @MainActor
    static func artists(_ artists: [Artist], deps: DependencyContainer) -> MediaMenuInfoSections {
        MediaMenuInfoSections(
            sourceKeys: artists.map(\.sourceCompositeKey),
            statsKey: "artist:" + artists.map(\.sourceScopedID).joined(separator: ",")
        ) {
            try await .artist(
                artists,
                repository: deps.libraryRepository,
                preferences: deps.settingsManager.mergingPreferences,
                hidden: deps.hiddenMediaStore.snapshot
            )
        }
    }

    @MainActor
    static func playlists(_ playlists: [Playlist], deps: DependencyContainer) -> MediaMenuInfoSections {
        MediaMenuInfoSections(
            sourceKeys: playlists.map(\.sourceCompositeKey),
            statsKey: "playlist:" + playlists.map(\.sourceScopedID).joined(separator: ","),
            loadStats: { try await .playlist(playlists, repository: deps.playlistRepository) },
            playlistServerKeys: Set(
                playlists.compactMap {
                    MediaSourceIdentity.serverSourceKey(from: $0.sourceCompositeKey)
                })
        )
    }

    /// A pinned item. A pinned playlist that is one copy of a merged playlist in `playlists` covers every copy,
    /// as its menu does.
    @MainActor
    static func pinned(_ pin: ResolvedPin, among playlists: [Playlist], deps: DependencyContainer) -> MediaMenuInfoSections {
        switch pin {
        case .artist(let artist, _): .artists([artist], deps: deps)
        case .mergedArtist(let displayArtist, _): .artists(displayArtist.artists, deps: deps)
        case .album(let album, _): .albums([album], deps: deps)
        case .mergedAlbum(let displayAlbum, _): .albums(displayAlbum.albums, deps: deps)
        case .playlist(let playlist, _) where playlist.cloudPlaylistID != nil:
            MediaMenuInfoSections(sourceKeys: [], stats: .songCount(playlist.trackCount))
        case .playlist(let playlist, _):
            .playlists(
                DisplayPlaylist.displayedGroup(
                    for: playlist,
                    among: playlists,
                    preferences: deps.settingsManager.mergingPreferences
                ).flatMap { $0.isMerged ? $0.playlists : nil } ?? [playlist],
                deps: deps
            )
        case .mergedPlaylist(let displayPlaylist, _): .playlists(displayPlaylist.playlists, deps: deps)
        }
    }

    /// A Shared Playlist row: its song count. Its songs and their sources are read when its page opens.
    static func sharedPlaylist(_ summary: CloudPlaylistSummary) -> MediaMenuInfoSections {
        MediaMenuInfoSections(sourceKeys: [], stats: .songCount(summary.itemCount))
    }
}

extension MediaMenuInfoSections {
    /// Loads the figures into the store unless they are already there.
    @MainActor
    func prefetch(into store: MediaItemStatsStore) async {
        guard stats == nil, let statsKey, let loadStats, store.stats(for: statsKey) == nil else { return }
        try? await store.refresh(statsKey, load: loadStats)
    }
}

extension View {
    /// Loads a list row's menu figures before its menu opens. SwiftUI doesn't refresh an open menu attached
    /// to a list row, so figures loaded after it opens would only show the next time.
    func prefetchingMenuStats(_ info: @escaping @MainActor (DependencyContainer) -> MediaMenuInfoSections?) -> some View {
        modifier(MenuStatsPrefetch(info: info))
    }
}

private struct MenuStatsPrefetch: ViewModifier {
    let info: @MainActor (DependencyContainer) -> MediaMenuInfoSections?
    @Environment(DependencyContainer.self) private var deps

    func body(content: Content) -> some View {
        let sections = info(deps)
        // Keyed by item so a row that changes items (a pin that becomes merged once another source loads) loads again.
        content.task(id: sections?.statsKey) {
            // Rows that only fly past while scrolling are cancelled before they load anything.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await sections?.prefetch(into: deps.mediaItemStatsStore)
        }
    }
}
