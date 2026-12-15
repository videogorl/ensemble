import EnsembleDomain
import EnsembleDesignTokens
import EnsemblePlex
import EnsembleWatchCore
import Foundation
import OSLog
import SwiftUI
import WatchKit
#if canImport(UIKit)
import CoreGraphics
import UIKit
#endif

struct WatchRootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var experience = WatchExperienceModel()
    @StateObject private var remoteSession = WatchSessionModel()
    @State private var navigationPath = NavigationPath()
    @State private var showsNowPlaying = false
    @State private var selectedPin: EnsembleMediaSummary?
    @State private var hasHandledRemotePresentationForActivePhase = false
    @State private var hasAppliedAutomationRoute = false
    @State private var openNowPlayingHandler = WatchOpenNowPlayingAction.Handler()

    var body: some View {
        NavigationStack(path: $navigationPath) {
            rootContent
                .navigationDestination(isPresented: showsPinDetail) {
                    selectedPinDestination
                }
                .navigationDestination(for: String.self) { route in
                    if let category = EnsembleLibraryCategory(rawValue: route) {
                        WatchCategoryView(category: category)
                    } else if route == "queue" {
                        WatchQueueView()
                    }
                }
                .navigationDestination(for: WatchMediaActionDestination.self) { destination in
                    WatchMediaDetailView(item: destination.mediaSummary)
                }
        }
        .easedAccent(accentColor)
        .sheet(isPresented: $showsNowPlaying) {
            NavigationStack {
                WatchNowPlayingView()
            }
        }
        .confirmationDialog(
            "Replace Queue?",
            isPresented: queueReplacementConfirmation,
            titleVisibility: .visible
        ) {
            Button("Replace Queue", role: .destructive) {
                experience.confirmQueueReplacement()
                remoteSession.confirmQueueReplacement()
            }
            Button("Cancel", role: .cancel) {
                experience.cancelQueueReplacement()
                remoteSession.cancelQueueReplacement()
            }
        } message: {
            Text("This replaces your current queue.")
        }
        .environmentObject(experience)
        .environmentObject(experience.playback)
        .environmentObject(remoteSession)
        .environment(\.watchSession, remoteSession)
        .environment(\.watchNavigateToMedia) { destination in
            navigationPath.append(destination)
        }
        .environment(\.watchOpenNowPlaying, WatchOpenNowPlayingAction(handler: openNowPlayingHandler))
        .onAppear {
            openNowPlayingHandler.action = {
                selectNowPlayingSource()
                showsNowPlaying = true
            }
            experience.start()
        }
        .onChange(of: experience.isReady) { _, isReady in
            #if DEBUG
            guard isReady, !hasAppliedAutomationRoute else { return }
            hasAppliedAutomationRoute = true
            guard let route = UserDefaults.standard.string(forKey: "EnsembleAutomationStartSurface") else { return }
            switch route {
            case "queue":
                navigationPath.append(route)
            case "album", "artist":
                // Opens the first cached album or artist; add -EnsembleAutomationDetailPage items for its list page.
                let items = route == "album" ? experience.libraryAlbums : experience.libraryArtists
                if let item = items.first {
                    navigationPath.append(WatchMediaActionDestination(item: item))
                }
            case "nowPlaying", "nowPlaying.more":
                showsNowPlaying = true
            default:
                if EnsembleLibraryCategory(rawValue: route) != nil {
                    navigationPath.append(route)
                }
            }
            #endif
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                hasHandledRemotePresentationForActivePhase = false
                experience.refreshCloudPreferences()
            case .background:
                experience.persistPlaybackQueue()
                hasHandledRemotePresentationForActivePhase = false
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .ensembleWatchRemoteNowPlayingActivity)) { _ in
            presentRemoteNowPlayingFromSystem()
        }
        .onReceive(experience.$playbackTarget) { target in
            if target == .local {
                remoteSession.setSystemNowPlayingProxyEnabled(false)
                experience.playback.setSystemRemoteCommandsEnabled(true)
            } else {
                experience.playback.setSystemRemoteCommandsEnabled(false)
                remoteSession.setSystemNowPlayingProxyEnabled(true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSUbiquitousKeyValueStore.didChangeExternallyNotification)) { _ in
            experience.cloudPreferencesDidChange()
        }
    }

    private func presentRemoteNowPlayingFromSystem() {
        guard scenePhase == .active,
              !hasHandledRemotePresentationForActivePhase else { return }

        hasHandledRemotePresentationForActivePhase = true
        selectNowPlayingSource()
        showsNowPlaying = true
    }

    /// Points Now Playing at the device that is playing; a manual choice stands while neither plays, and
    /// Control iPhone always shows the iPhone.
    private func selectNowPlayingSource() {
        guard !experience.controlsPhone else {
            experience.playbackTarget = .remote
            return
        }
        let watchHasTrack = experience.playback.currentTrack != nil
        let phoneHasTrack = remoteSession.snapshot?.currentTrack != nil
        switch experience.playbackTarget {
        case .local where !experience.playback.isPlaying
            && (remoteSession.isPlayingOnPhone || (!watchHasTrack && phoneHasTrack)):
            experience.playbackTarget = .remote
        case .remote where experience.playback.isPlaying || (!phoneHasTrack && watchHasTrack):
            experience.playbackTarget = .local
        default:
            break
        }
    }

    private var rootContent: some View {
        Group {
            switch experience.bootstrapState {
            case .idle, .loading:
                loadingView
            case .needsLink:
                linkView
            case .ready:
                homeView
            case .failed:
                errorView
            }
        }
        .navigationTitle("Home")
        .watchNowPlayingToolbar()
    }

    private var accentColor: EasedAccentColor {
        EasedAccentColor(AppAccentColor(rawValue: experience.accentColorName) ?? .blue)
    }

    private var queueReplacementConfirmation: Binding<Bool> {
        Binding(
            get: {
                experience.pendingQueueReplacement != nil
                    || remoteSession.pendingQueueReplacement != nil
            },
            set: { isPresented in
                guard !isPresented else { return }
                experience.cancelQueueReplacement()
                remoteSession.cancelQueueReplacement()
            }
        )
    }

    private var loadingView: some View {
        VStack(spacing: 8) {
            ProgressView()
            Text(experience.statusMessage)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
        }
        .padding()
    }

    private var linkView: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: EnsembleDesign.Icon.linkCircleFilled)
                    .font(.title2)
                    .foregroundColor(EnsembleDesign.Color.accent)

                if let link = experience.linkState {
                    Text(link.code)
                        .font(.title2.monospacedDigit().weight(.semibold))
                        .minimumScaleFactor(0.8)
                        .accessibilityLabel("Plex Link code \(link.code)")

                    Text("plex.tv/link")
                        .font(.caption)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                } else {
                    Text("Sign in with Plex Link.")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                }

                Button {
                    experience.startLinkFlow()
                } label: {
                    Label("Get Code", systemImage: EnsembleDesign.Icon.plexLinkCode)
                }
                .buttonStyle(.borderedProminent)

                Text(experience.statusMessage)
                    .font(.caption2)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 12)
        }
    }

    private var errorView: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: EnsembleDesign.Icon.errorOutline)
                    .font(.title2)
                    .foregroundColor(EnsembleDesign.Color.warning)

                Text(experience.statusMessage)
                    .font(.footnote)
                    .multilineTextAlignment(.center)

                Button {
                    experience.refresh()
                } label: {
                    Label("Retry", systemImage: EnsembleDesign.Icon.retry)
                }
                .buttonStyle(.bordered)
            }
            .padding()
        }
    }

    private var homeView: some View {
        List {
            if let snapshot = experience.catalogSnapshot, !snapshot.pins.isEmpty {
                Section("Pins") {
                    LazyVGrid(columns: WatchPinsGrid.columns, spacing: WatchPinsGrid.spacing) {
                        ForEach(snapshot.pins, id: \.watchListID) { item in
                            WatchHomePinCell(item: item) {
                                selectedPin = item
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            Section("Menu") {
                ForEach([
                    EnsembleLibraryCategory.songs,
                    .artists,
                    .albums,
                    .genres,
                    .playlists,
                    .favorites,
                    .hidden
                ]) { category in
                    NavigationLink(value: category.rawValue) {
                        Label(category.title, systemImage: category.systemImage)
                    }
                }
            }

            let recentlyAdded = Array(experience.recentlyAddedAlbums.prefix(6))
            if !recentlyAdded.isEmpty {
                Section("Recently Added") {
                    LazyVGrid(columns: WatchRecentGrid.columns, spacing: WatchRecentGrid.spacing) {
                        ForEach(Array(recentlyAdded), id: \.watchListID) { item in
                            NavigationLink(destination: WatchMediaDetailView(item: item)) {
                                WatchRecentAlbumCell(item: item)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                Button {
                    experience.refresh()
                } label: {
                    Label("Refresh", systemImage: EnsembleDesign.Icon.retry)
                }

                NavigationLink(destination: WatchSourceSettingsView()) {
                    Label("Settings", systemImage: EnsembleDesign.Icon.settings)
                }
            } footer: {
                Text(experience.statusMessage)
                    .font(.caption2)
                    .multilineTextAlignment(.center)
            }
        }
        .refreshable {
            experience.refresh()
        }
    }

    private var showsPinDetail: Binding<Bool> {
        Binding(
            get: { selectedPin != nil },
            set: { if !$0 { selectedPin = nil } }
        )
    }

    @ViewBuilder
    private var selectedPinDestination: some View {
        if let selectedPin {
            if let group = experience.playlistGroup(containing: selectedPin) {
                WatchTrackCollectionDetailView(title: group.title, source: .playlistGroup(group))
            } else {
                WatchMediaDetailView(item: selectedPin)
            }
        }
    }
}

private struct WatchHomePinCell: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    let item: EnsembleMediaSummary
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            WatchPinArtworkTile(item: item)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .contextMenu {
            Button(role: .destructive) {
                experience.togglePin(item)
            } label: {
                Label("Unpin", systemImage: EnsembleDesign.Icon.unpin)
            }
        }
    }
}

private struct WatchSourceSettingsView: View {
    @EnvironmentObject private var experience: WatchExperienceModel

    var body: some View {
        List {
            Section("Music Sources") {
                if experience.sourceAccounts.isEmpty {
                    Text("No sources found.")
                        .font(.caption)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                } else {
                    ForEach(experience.sourceAccounts) { account in
                        NavigationLink {
                            WatchSourceAccountView(account: account)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Plex")
                                    Text(account.title)
                                        .font(.caption2)
                                        .foregroundStyle(EnsembleDesign.Color.secondaryText)
                                }
                            } icon: {
                                Image(systemName: EnsembleDesign.Icon.server)
                            }
                        }
                    }
                }

                NavigationLink(destination: WatchAddSourceView()) {
                    Label("Add Source", systemImage: EnsembleDesign.Icon.addCircleOutline)
                }
            }

            Section {
                NavigationLink(destination: WatchCloudSettingsView()) {
                    Label("iCloud Sync", systemImage: EnsembleDesign.Icon.cloud)
                }
                NavigationLink(destination: WatchPersonalizationView()) {
                    Label("Personalization", systemImage: EnsembleDesign.Icon.paintPalette)
                }
            }

            Section {
                Text(experience.statusMessage)
                    .font(.caption2)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
        }
        .navigationTitle("Settings")
        .watchNowPlayingToolbar()
    }
}

private struct WatchSourceAccountView: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    let account: WatchSourceAccountSection

    var body: some View {
        List {
            ForEach(account.servers) { server in
                Section(server.title) {
                    ForEach(server.libraries) { library in
                        Toggle(isOn: Binding(
                            get: { library.isEnabled },
                            set: { _ in experience.toggleLibrarySelection(library) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(library.title)
                                Text(library.isEnabled ? "Shown on Watch" : "Not shown")
                                    .font(.caption2)
                                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    experience.refreshSelectedLibraries()
                } label: {
                    Label("Refresh Library", systemImage: EnsembleDesign.Icon.retry)
                }
                .disabled(experience.libraries.isEmpty || experience.isCatalogRefreshing)
            } footer: {
                Text(experience.isCatalogRefreshing ? experience.statusMessage : account.title)
            }
        }
        .navigationTitle("Plex")
        .watchNowPlayingToolbar()
    }
}

private struct WatchAddSourceView: View {
    @EnvironmentObject private var experience: WatchExperienceModel

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: EnsembleDesign.Icon.linkCircle)
                    .font(.title2)
                if let link = experience.linkState {
                    Text(link.code)
                        .font(.title2.monospacedDigit().weight(.semibold))
                    Text("plex.tv/link")
                        .font(.caption)
                        .foregroundStyle(EnsembleDesign.Color.secondaryText)
                } else {
                    Button("Get Code") { experience.startLinkFlow() }
                }
                Text(experience.statusMessage)
                    .font(.caption2)
                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .padding()
        }
        .navigationTitle("Add Source")
        .task { experience.startLinkFlow() }
    }
}

private struct WatchCloudSettingsView: View {
    @EnvironmentObject private var experience: WatchExperienceModel

    var body: some View {
        List {
            Section {
                Label("Pins", systemImage: EnsembleDesign.Icon.pin)
                Label("Library Selections", systemImage: EnsembleDesign.Icon.librarySelections)
            } footer: {
                Text("Changes sync with Ensemble on your other devices through iCloud.")
            }
            Button {
                experience.cloudPreferencesDidChange()
            } label: {
                Label("Sync Now", systemImage: EnsembleDesign.Icon.retry)
            }
        }
        .navigationTitle("iCloud Sync")
        .watchNowPlayingToolbar()
    }
}

private struct WatchPersonalizationView: View {
    @EnvironmentObject private var experience: WatchExperienceModel

    var body: some View {
        List {
            Picker("Accent Color", selection: Binding(
                get: { experience.accentColorName },
                set: { experience.setAccentColorName($0) }
            )) {
                ForEach(AppAccentColor.allCases) { color in
                    Text(color.rawValue.capitalized).tag(color.rawValue)
                }
            }
        }
        .navigationTitle("Personalization")
        .watchNowPlayingToolbar()
    }
}

#if DEBUG
/// Simulator measurements (`log stream --predicate 'category == "probe"'`).
enum WatchProbe {
    static let logger = Logger(subsystem: "com.videogorl.ensemble.watchkitapp", category: "probe")
}
#endif

private struct WatchCategoryView: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    /// Read on tap only: observing it would redraw every song on each iPhone update (about once a second).
    @Environment(\.watchSession) private var remoteSession
    @Environment(\.watchOpenNowPlaying) private var openNowPlaying
    let category: EnsembleLibraryCategory
    @State private var searchText = ""
    @State private var sortDirection = SortDirection.ascending

    var body: some View {
        Group {
            if category == .playlists {
                playlistList
            } else if category == .genres {
                genreList
            } else if category == .songs || category == .favorites {
                songList
            } else if category == .recentlyAdded {
                List(items, id: \.watchListID) { item in
                    row(for: item)
                }
            } else {
                mediaList
            }
        }
        .navigationTitle(category.title)
        .searchable(text: $searchText, prompt: "Filter \(category.title)")
        .watchNowPlayingToolbar()
        .watchViewOptions {
            orderPicker
        }
    }

    @ViewBuilder
    private var mediaList: some View {
        if #available(watchOS 26.0, *) {
            List {
                if sections.isEmpty { emptyCategoryRow }
                ForEach(sections, id: \.letter) { section in
                    Section(section.letter) {
                        rows(for: section.items)
                    }
                    .sectionIndexLabel(section.letter)
                }
            }
            .listSectionIndexVisibility(.visible)
        } else {
            List {
                if sections.isEmpty { emptyCategoryRow }
                ForEach(sections, id: \.letter) { section in
                    Section(section.letter) { rows(for: section.items) }
                }
            }
        }
    }

    private var genreList: some View {
        List {
            if sortedGenres.isEmpty { emptyCategoryRow }
            ForEach(sortedGenres) { genre in
                NavigationLink(destination: WatchTrackCollectionDetailView(
                    title: genre.title,
                    source: .genre(genre)
                )) {
                    Text(genre.title)
                        .font(.headline)
                }
            }
        }
    }

    private var songList: some View {
        #if DEBUG
        let probeStart = Date()
        #endif
        let sections = songSections
        #if DEBUG
        WatchProbe.logger.debug("songs rebuild count=\(sections.reduce(0) { $0 + $1.tracks.count }, privacy: .public) ms=\(Int(Date().timeIntervalSince(probeStart) * 1000), privacy: .public)")
        #endif
        let collection = songCollection
        return List {
            if sections.isEmpty {
                emptyCategoryRow
            } else {
                ForEach(sections, id: \.letter) { section in
                    Section(section.letter) {
                        ForEach(section.tracks, id: \.watchListID) { track in
                            Button {
                                // The order the rows show, so a tapped song is followed by the ones below it.
                                let tracks = sections.flatMap(\.tracks)
                                if let remoteSession, experience.routeNewPlayback(phone: remoteSession) == .remote {
                                    remoteSession.requestPlay(track, in: tracks, collection: collection)
                                } else {
                                    experience.play(track, in: tracks)
                                }
                                openNowPlaying()
                            } label: {
                                WatchTrackRow(track: track)
                            }
                            .buttonStyle(.plain)
                            .watchMediaSwipeActions(.track(track))
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var playlistList: some View {
        if #available(watchOS 26.0, *) {
            List {
                if playlistSections.isEmpty { emptyCategoryRow }
                ForEach(playlistSections, id: \.letter) { section in
                    Section(section.letter) {
                        playlistRows(for: section.groups)
                    }
                    .sectionIndexLabel(section.letter)
                }
            }
            .listSectionIndexVisibility(.visible)
        } else {
            List {
                if playlistSections.isEmpty { emptyCategoryRow }
                ForEach(playlistSections, id: \.letter) { section in
                    Section(section.letter) {
                        playlistRows(for: section.groups)
                    }
                }
            }
        }
    }

    private func row(for item: EnsembleMediaSummary) -> some View {
        NavigationLink(destination: WatchMediaDetailView(item: item)) {
            WatchMediaRow(item: item)
        }
        .watchMediaSwipeActions(.media(item))
    }

    private func playlistRow(for group: WatchPlaylistGroup) -> some View {
        NavigationLink(destination: WatchTrackCollectionDetailView(title: group.title, source: .playlistGroup(group))) {
            WatchMediaRow(item: group.primaryPlaylist, subtitle: group.subtitle)
        }
        .watchMediaSwipeActions(.playlistGroup(group))
    }

    @ViewBuilder
    private func rows(for items: [EnsembleMediaSummary]) -> some View {
        ForEach(items, id: \.watchListID) { item in
            row(for: item)
        }
    }

    @ViewBuilder
    private func playlistRows(for groups: [WatchPlaylistGroup]) -> some View {
        ForEach(groups) { group in
            playlistRow(for: group)
        }
    }

    private var sections: [(letter: String, items: [EnsembleMediaSummary])] {
        Dictionary(grouping: sortedItems) { $0.title.ensembleIndexingLetter }
            .map { (letter: $0.key, items: $0.value) }
            .sorted { sortDirection == .ascending ? $0.letter < $1.letter : $0.letter > $1.letter }
    }

    private var playlistSections: [(letter: String, groups: [WatchPlaylistGroup])] {
        Dictionary(grouping: sortedPlaylistGroups) { $0.title.ensembleIndexingLetter }
            .map { (letter: $0.key, groups: $0.value) }
            .sorted { sortDirection == .ascending ? $0.letter < $1.letter : $0.letter > $1.letter }
    }

    private var sortedGenres: [EnsembleGenreSummary] {
        experience.libraryGenres
            .filter { searchText.isEmpty || $0.title.localizedCaseInsensitiveContains(searchText) }
            .sorted {
            let comparison = $0.title.localizedStandardCompare($1.title)
            return comparison == .orderedSame
                ? (sortDirection == .ascending ? $0.id < $1.id : $0.id > $1.id)
                : comparison == (sortDirection == .ascending ? .orderedAscending : .orderedDescending)
        }
    }

    @ViewBuilder
    private var emptyCategoryRow: some View {
        if experience.isCatalogRefreshing { ProgressView() }
        Text(experience.isCatalogRefreshing ? "Loading Library" : "No \(category.title)")
            .foregroundStyle(EnsembleDesign.Color.secondaryText)
    }

    /// Songs or Favorites as the list shows them, sorted once per catalog and order by the model; a search filters
    /// that.
    private var songSections: [WatchSongSection] {
        guard category == .songs || category == .favorites else { return [] }
        let sections = experience.librarySongSections(favoritesOnly: category == .favorites, order: songOrder)
        guard !searchText.isEmpty else { return sections }
        return sections.compactMap { section in
            var section = section
            section.tracks = section.tracks.filter(matchesSearch)
            return section.tracks.isEmpty ? nil : section
        }
    }

    private var songOrder: EnsembleCompanionCollection.Order {
        sortDirection == .ascending ? .indexedTitleAscending : .indexedTitleDescending
    }

    /// Songs or Favorites as the iPhone reads them from its own library; nil while filtered, a list only the Watch
    /// shows.
    private var songCollection: EnsembleCompanionCollection? {
        guard searchText.isEmpty else { return nil }
        let sourceKeys = Set(experience.libraries.map(\.sourceKey)).sorted()
        return EnsembleCompanionCollection(
            kind: category == .favorites ? .favorites : .songs,
            members: sourceKeys.map { .init(id: "", sourceKey: $0) },
            order: songOrder
        )
    }

    private var sortedItems: [EnsembleMediaSummary] {
        items.filter { searchText.isEmpty || $0.title.localizedCaseInsensitiveContains(searchText) }.sorted { lhs, rhs in
            let comparison = lhs.title.ensembleSortingKey.localizedStandardCompare(rhs.title.ensembleSortingKey)
            if comparison == .orderedSame {
                return sortDirection == .ascending ? lhs.watchListID < rhs.watchListID : lhs.watchListID > rhs.watchListID
            }
            return comparison == (sortDirection == .ascending ? .orderedAscending : .orderedDescending)
        }
    }

    private var sortedPlaylistGroups: [WatchPlaylistGroup] {
        experience.playlistGroups
            .filter { searchText.isEmpty || $0.title.localizedCaseInsensitiveContains(searchText) }
            .sorted { lhs, rhs in
            let comparison = lhs.title.ensembleSortingKey.localizedStandardCompare(rhs.title.ensembleSortingKey)
            return comparison == .orderedSame
                ? (sortDirection == .ascending ? lhs.id < rhs.id : lhs.id > rhs.id)
                : comparison == (sortDirection == .ascending ? .orderedAscending : .orderedDescending)
        }
    }

    private var orderPicker: some View {
        Picker("Order", selection: $sortDirection) {
            ForEach(SortDirection.allCases, id: \.self) { direction in
                Text(direction.label).tag(direction)
            }
        }
    }

    private func matchesSearch(_ track: EnsembleTrack) -> Bool {
        searchText.isEmpty
            || track.title.localizedCaseInsensitiveContains(searchText)
            || track.artistName?.localizedCaseInsensitiveContains(searchText) == true
    }

    private var items: [EnsembleMediaSummary] {
        guard let snapshot = experience.catalogSnapshot else { return [] }
        switch category {
        case .songs, .favorites:
            return snapshot.tracks.map(\.summary)
        case .genres:
            return []
        case .albums:
            return experience.libraryAlbums
        case .artists:
            return experience.libraryArtists
        case .playlists:
            return snapshot.playlists
        case .hidden:
            return experience.hiddenItems
        case .recentlyAdded:
            return experience.recentlyAddedAlbums
        }
    }
}

private extension EnsembleMediaSummary {
    var watchListID: String {
        "\(sourceKey):\(kind.rawValue):\(id)"
    }
}

private struct WatchMediaDetailView: View {
    let item: EnsembleMediaSummary

    @ViewBuilder
    var body: some View {
        if item.kind == .artist {
            WatchArtistAlbumsView(item: item)
        } else {
            WatchTrackCollectionDetailView(
                title: item.title,
                source: .media(item)
            )
        }
    }
}

private struct WatchArtistAlbumsView: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    let item: EnsembleMediaSummary
    @State private var searchText = ""
    @State private var sortDirection = SortDirection.ascending
    @State private var page = WatchDetailPage.initial

    var body: some View {
        TabView(selection: $page) {
            VStack(spacing: 4) {
                WatchCollectionHero(
                    title: item.title,
                    artworkItem: item,
                    fallbackArtworkTrack: experience.detailTracks.first
                )
                WatchCollectionPlaybackControls(
                    title: item.title,
                    target: .media(item),
                    tracks: experience.detailTracks,
                    collection: WatchMediaActionTarget.media(item).companionCollection(in: experience)
                )
            }
            .tag(WatchDetailPage.hero)

            List {
                if artistAlbums.isEmpty {
                    Text(experience.detailStatusMessage)
                        .font(.caption)
                        .foregroundStyle(EnsembleDesign.Color.secondaryText)
                } else {
                    ForEach(artistAlbums) { album in
                        NavigationLink(destination: WatchTrackCollectionDetailView(
                            title: album.title,
                            source: .artistAlbum(album)
                        )) {
                            if let summary = album.mediaSummary {
                                WatchMediaRow(item: summary)
                            } else {
                                Text(album.title)
                            }
                        }
                        .watchMediaSwipeActions(.artistAlbum(album))
                    }
                }
            }
            .tag(WatchDetailPage.items)
        }
        .tabViewStyle(.verticalPage)
        .navigationTitle(item.title)
        .searchable(text: $searchText, prompt: "Filter Albums")
        .watchNowPlayingToolbar()
        .watchViewOptions(isAvailable: page == .items) {
            Picker("Order", selection: $sortDirection) {
                ForEach(SortDirection.allCases, id: \.self) { direction in
                    Text(direction.label).tag(direction)
                }
            }
        }
        .onAppear {
            experience.tracks(for: item)
        }
    }

    private var artistAlbums: [WatchArtistAlbumSummary] {
        WatchArtistAlbumSummary.albums(
            from: experience.detailTracks,
            catalogAlbums: experience.catalogSnapshot?.albums ?? [],
            preferences: experience.mergingPreferences
        )
            .filter { searchText.isEmpty || $0.title.localizedCaseInsensitiveContains(searchText) }
            .sorted {
                $0.title.localizedStandardCompare($1.title)
                    == (sortDirection == .ascending ? .orderedAscending : .orderedDescending)
            }
    }
}

private struct WatchTrackCollectionDetailView: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    @EnvironmentObject private var remoteSession: WatchSessionModel
    @Environment(\.watchOpenNowPlaying) private var openNowPlaying
    let title: String
    let source: WatchTrackCollectionSource
    @State private var sortOrder = WatchTrackSortOrder.collection
    @State private var favoritesOnly = false
    @State private var page = WatchDetailPage.initial

    var body: some View {
        TabView(selection: $page) {
            VStack(spacing: 4) {
                collectionHero
                if let headerActionTarget {
                    WatchCollectionPlaybackControls(
                        title: title,
                        target: headerActionTarget,
                        tracks: tracks,
                        collection: companionCollection
                    )
                }
            }
            .tag(WatchDetailPage.hero)
            List {
                trackSections
            }
            .tag(WatchDetailPage.items)
        }
        .tabViewStyle(.verticalPage)
        .watchNowPlayingToolbar()
        .watchViewOptions(isAvailable: page == .items) {
            Picker("Sort", selection: $sortOrder) {
                ForEach(WatchTrackSortOrder.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
            Toggle("Favorites Only", isOn: $favoritesOnly)
        }
        .onAppear {
            switch source {
            case .media(let item):
                experience.tracks(for: item)
            case .playlistGroup(let group):
                experience.tracks(for: group)
            case .genre(let genre):
                experience.tracks(for: genre)
            case .artistAlbum:
                break
            }
        }
    }

    private var collectionHero: some View {
        WatchCollectionHero(
            title: title,
            artworkItem: artworkItem,
            fallbackArtworkTrack: tracks.first
        )
    }

    @ViewBuilder
    private var trackSections: some View {
        if tracks.isEmpty {
            Section {
                Text(emptyMessage)
                    .font(.caption)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
        } else if isAlbum {
            ForEach(albumDiscs, id: \.number) { disc in
                Section {
                    ForEach(disc.tracks, id: \.watchListID) { track in
                        trackButton(track) {
                            WatchAlbumTrackRow(track: track)
                        }
                    }
                } header: {
                    if albumDiscs.count > 1 {
                        Text("Disc \(disc.number)")
                    }
                }
            }
        } else {
            Section {
                ForEach(tracks, id: \.watchListID) { track in
                    trackButton(track) {
                        WatchTrackRow(track: track)
                    }
                }
            }
        }
    }

    private func trackButton<Row: View>(
        _ track: EnsembleTrack,
        @ViewBuilder row: () -> Row
    ) -> some View {
        Button {
            if experience.routeNewPlayback(phone: remoteSession) == .remote {
                remoteSession.requestPlay(track, in: tracks, collection: companionCollection)
            } else {
                experience.play(track, in: tracks)
            }
            openNowPlaying()
        } label: {
            row()
        }
        .buttonStyle(.plain)
        .watchMediaSwipeActions(.track(track))
    }

    private var albumDiscs: [(number: Int, tracks: [EnsembleTrack])] {
        Dictionary(grouping: tracks) { max(1, $0.discNumber ?? 1) }
            .map { (number: $0.key, tracks: $0.value) }
            .sorted { $0.number < $1.number }
    }

    private var isAlbum: Bool {
        switch source {
        case .media(let item):
            return item.kind == .album
        case .playlistGroup:
            return false
        case .genre:
            return false
        case .artistAlbum:
            return true
        }
    }

    private var sourceTracks: [EnsembleTrack] {
        switch source {
        case .media, .playlistGroup, .genre:
            return experience.detailTracks
        case .artistAlbum(let album):
            return album.tracks
        }
    }

    private var tracks: [EnsembleTrack] {
        EnsembleCompanionCollection.arranged(
            sourceTracks,
            order: sortOrder.companionOrder,
            favoritesOnly: favoritesOnly,
            id: \.id, title: \.title,
            artist: \.artistName,
            isFavorite: { $0.isFavorite == true }
        )
    }

    /// This list as the iPhone reads it from its own library.
    private var companionCollection: EnsembleCompanionCollection? {
        headerActionTarget?.companionCollection(
            in: experience,
            order: sortOrder.companionOrder,
            favoritesOnly: favoritesOnly
        )
    }

    private var emptyMessage: String {
        switch source {
        case .media, .playlistGroup, .genre:
            return experience.detailStatusMessage
        case .artistAlbum:
            return "No tracks found."
        }
    }

    private var headerActionTarget: WatchMediaActionTarget? {
        switch source {
        case .media(let item):
            return .media(item)
        case .playlistGroup(let group):
            return .playlistGroup(group)
        case .genre(let genre):
            return .genre(genre)
        case .artistAlbum(let album):
            return .artistAlbum(album)
        }
    }

    private var artworkItem: EnsembleMediaSummary? {
        switch source {
        case .media(let item):
            return item
        case .playlistGroup(let group):
            return group.primaryPlaylist
        case .genre:
            return nil
        case .artistAlbum(let album):
            return album.mediaSummary
        }
    }
}

private enum WatchDetailPage: Hashable {
    case hero
    case items

    static var initial: WatchDetailPage {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "EnsembleAutomationDetailPage") == "items" { return .items }
        #endif
        return .hero
    }
}

/// Sort and filter controls live behind a toolbar button so lists open on their content.
/// watchOS has no `Menu`, so the button opens a small sheet.
private struct WatchViewOptionsModifier<Options: View>: ViewModifier {
    let isAvailable: Bool
    @ViewBuilder let options: () -> Options
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItemGroup(placement: .bottomBar) {
                    if isAvailable {
                        Spacer()
                        Button {
                            isPresented = true
                        } label: {
                            Image(systemName: EnsembleDesign.Icon.sort)
                        }
                        .accessibilityLabel("Sort and Filter")
                    }
                }
            }
            .sheet(isPresented: $isPresented) {
                NavigationStack {
                    List { options() }
                        .navigationTitle("View")
                }
            }
    }
}

private extension View {
    func watchViewOptions<Options: View>(
        isAvailable: Bool = true,
        @ViewBuilder _ options: @escaping () -> Options
    ) -> some View {
        modifier(WatchViewOptionsModifier(isAvailable: isAvailable, options: options))
    }
}

private enum WatchTrackSortOrder: String, CaseIterable, Identifiable {
    case collection
    case title
    case artist

    var id: String { rawValue }

    var companionOrder: EnsembleCompanionCollection.Order {
        switch self {
        case .collection: return .collection
        case .title: return .title
        case .artist: return .artist
        }
    }

    var title: String {
        switch self {
        case .collection: return "Collection Order"
        case .title: return "Title"
        case .artist: return "Artist"
        }
    }
}

private enum WatchTrackCollectionSource {
    case media(EnsembleMediaSummary)
    case playlistGroup(WatchPlaylistGroup)
    case genre(EnsembleGenreSummary)
    case artistAlbum(WatchArtistAlbumSummary)
}

private enum WatchMediaActionTarget: Identifiable {
    case media(EnsembleMediaSummary)
    case playlistGroup(WatchPlaylistGroup)
    case genre(EnsembleGenreSummary)
    case artistAlbum(WatchArtistAlbumSummary)
    case track(EnsembleTrack)

    var id: String {
        switch self {
        case .media(let item):
            return "media:\(item.id)"
        case .playlistGroup(let group):
            return "playlistGroup:\(group.id)"
        case .genre(let genre):
            return "genre:\(genre.sourceKey):\(genre.id)"
        case .artistAlbum(let album):
            return "artistAlbum:\(album.id)"
        case .track(let track):
            return "track:\(track.id)"
        }
    }

    var title: String {
        switch self {
        case .media(let item):
            return item.title
        case .playlistGroup(let group):
            return group.title
        case .genre(let genre):
            return genre.title
        case .artistAlbum(let album):
            return album.title
        case .track(let track):
            return track.title
        }
    }

    var sourceKeys: [String] {
        switch self {
        case .media(let item):
            return [item.sourceKey]
        case .playlistGroup(let group):
            return group.playlists.map(\.sourceKey)
        case .genre(let genre):
            return [genre.sourceKey]
        case .artistAlbum(let album):
            return album.tracks.map(\.sourceKey)
        case .track(let track):
            return [track.sourceKey]
        }
    }

    var albumDestination: WatchMediaActionDestination? {
        guard case .track(let track) = self,
              let albumID = track.albumID, !albumID.isEmpty,
              let albumTitle = track.albumTitle, !albumTitle.isEmpty else {
            return nil
        }

        return WatchMediaActionDestination(
            item: EnsembleMediaSummary(
                id: albumID,
                kind: .album,
                title: albumTitle,
                subtitle: track.artistName,
                artistID: track.artistID,
                artworkPath: track.artworkPath,
                sourceKey: track.sourceKey
            )
        )
    }

    var artistDestination: WatchMediaActionDestination? {
        switch self {
        case .media(let item):
            guard let artistID = item.artistID,
                  let artistTitle = item.subtitle,
                  !artistID.isEmpty,
                  !artistTitle.isEmpty else {
                return nil
            }
            return WatchMediaActionDestination(
                item: EnsembleMediaSummary(
                    id: artistID,
                    kind: .artist,
                    title: artistTitle,
                    artworkPath: item.artworkPath,
                    sourceKey: item.sourceKey
                )
            )
        case .track(let track):
            guard let artistID = track.artistID,
                  let artistTitle = track.artistName,
                  !artistID.isEmpty,
                  !artistTitle.isEmpty else {
                return nil
            }
            return WatchMediaActionDestination(
                item: EnsembleMediaSummary(
                    id: artistID,
                    kind: .artist,
                    title: artistTitle,
                    artworkPath: track.artworkPath,
                    sourceKey: track.sourceKey
                )
            )
        case .artistAlbum(let album):
            guard let track = album.representativeTrack,
                  let artistID = track.artistID,
                  let artistTitle = track.artistName,
                  !artistID.isEmpty,
                  !artistTitle.isEmpty else {
                return nil
            }
            return WatchMediaActionDestination(
                item: EnsembleMediaSummary(
                    id: artistID,
                    kind: .artist,
                    title: artistTitle,
                    artworkPath: track.artworkPath,
                    sourceKey: track.sourceKey
                )
            )
        case .playlistGroup, .genre:
            return nil
        }
    }

    var deletionItem: EnsembleMediaSummary? {
        switch self {
        case .media(let item):
            return item.kind == .playlist && item.isSmart == true ? nil : item
        case .playlistGroup(let group):
            guard !group.isMerged, !group.isSmart else { return nil }
            return group.primaryPlaylist
        case .artistAlbum(let album):
            return album.mediaSummary
        case .track(let track):
            return track.summary
        case .genre:
            return nil
        }
    }

    @MainActor
    func canPin(in experience: WatchExperienceModel) -> Bool {
        switch self {
        case .media(let item):
            return experience.canPin(item)
        case .playlistGroup(let group):
            return experience.canPin(group)
        case .genre:
            return false
        case .artistAlbum(let album):
            return album.mediaSummary.map(experience.canPin) ?? false
        case .track:
            return false
        }
    }

    @MainActor
    func isPinned(in experience: WatchExperienceModel) -> Bool {
        switch self {
        case .media(let item):
            return experience.isPinned(item)
        case .playlistGroup(let group):
            return experience.isPinned(group)
        case .genre:
            return false
        case .artistAlbum(let album):
            return album.mediaSummary.map(experience.isPinned) ?? false
        case .track:
            return false
        }
    }

    @MainActor
    func togglePin(in experience: WatchExperienceModel) {
        switch self {
        case .media(let item):
            experience.togglePin(item)
        case .playlistGroup(let group):
            experience.togglePin(group)
        case .genre:
            break
        case .artistAlbum(let album):
            if let item = album.mediaSummary { experience.togglePin(item) }
        case .track:
            break
        }
    }

    var supportsShuffle: Bool {
        switch self {
        case .media(let item):
            return item.kind != .track
        case .playlistGroup:
            return true
        case .genre:
            return true
        case .artistAlbum:
            return true
        case .track:
            return false
        }
    }

    var supportsRadio: Bool {
        switch self {
        case .media(let item):
            return item.kind == .album || item.kind == .artist
        case .artistAlbum:
            return true
        case .genre:
            return true
        case .playlistGroup, .track:
            return false
        }
    }

    var trackForFavorite: EnsembleTrack? {
        if case .track(let track) = self { return track }
        return nil
    }

    var shareURL: URL? {
        switch self {
        case .media(let item):
            return Self.makeShareURL(
                kind: item.kind,
                title: item.title,
                artistName: item.subtitle,
                isSmartPlaylist: item.isSmart
            )
        case .playlistGroup(let group):
            let item = group.primaryPlaylist
            return Self.makeShareURL(
                kind: .playlist,
                title: item.title,
                isSmartPlaylist: item.isSmart
            )
        case .artistAlbum(let album):
            return album.mediaSummary.flatMap {
                Self.makeShareURL(
                    kind: .album,
                    title: $0.title,
                    artistName: $0.subtitle
                )
            }
        case .track(let track):
            return Self.makeShareURL(
                kind: .track,
                title: track.title,
                artistName: track.artistName,
                albumTitle: track.albumTitle,
                duration: track.duration,
                trackNumber: track.trackNumber,
                discNumber: track.discNumber
            )
        case .genre:
            return nil
        }
    }

    private static func makeShareURL(
        kind: EnsembleMediaKind,
        title: String,
        artistName: String? = nil,
        albumTitle: String? = nil,
        duration: TimeInterval? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        isSmartPlaylist: Bool? = nil
    ) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "ensemble.videogorl.me"
        components.path = "/media/v1/\(kind == .track ? "song" : kind.rawValue)/\(title)"
        components.queryItems = [
            artistName.map { URLQueryItem(name: "artist", value: $0) },
            albumTitle.map { URLQueryItem(name: "album", value: $0) },
            duration.map { URLQueryItem(name: "duration", value: String(Int($0.rounded()))) },
            trackNumber.map { URLQueryItem(name: "track", value: String($0)) },
            discNumber.map { URLQueryItem(name: "disc", value: String($0)) },
            isSmartPlaylist.map { URLQueryItem(name: "smart", value: String($0)) }
        ].compactMap { $0 }
        return components.url
    }

    /// The list the iPhone reads from its own library in place of this target's tracks. Nil for a genre and for
    /// lists only the Watch builds (an artist's album, a single track).
    @MainActor
    func companionCollection(
        in experience: WatchExperienceModel,
        order: EnsembleCompanionCollection.Order = .collection,
        favoritesOnly: Bool = false
    ) -> EnsembleCompanionCollection? {
        let kind: EnsembleCompanionCollection.Kind
        let members: [EnsembleMediaSummary]
        switch self {
        case .media(let item):
            switch item.kind {
            case .album: kind = .album
            case .artist: kind = .artist
            case .playlist: kind = .playlist
            case .track: return nil
            }
            members = experience.mediaGroup(containing: item)?.items ?? [item]
        case .playlistGroup(let group):
            kind = .playlist
            members = group.playlists
        case .genre, .artistAlbum, .track:
            return nil
        }
        return EnsembleCompanionCollection(
            kind: kind,
            members: members.map { .init(id: $0.id, sourceKey: $0.sourceKey) },
            order: order,
            favoritesOnly: favoritesOnly
        )
    }

    @MainActor
    func loadTracks(in experience: WatchExperienceModel) async -> [EnsembleTrack] {
        switch self {
        case .media(let item):
            return await experience.loadTracks(for: item)
        case .playlistGroup(let group):
            return await experience.loadTracks(for: group)
        case .genre(let genre):
            return await experience.loadTracks(for: genre)
        case .artistAlbum(let album):
            return album.tracks
        case .track(let track):
            return [track]
        }
    }

    @MainActor
    func play(_ tracks: [EnsembleTrack], in experience: WatchExperienceModel, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        if case .track(let track) = self, !shuffled {
            experience.play(track, in: tracks)
        } else {
            experience.play(tracks, shuffled: shuffled)
        }
    }

    @MainActor
    func playRadio(in experience: WatchExperienceModel) async {
        let tracks = await loadTracks(in: experience)
        experience.playRadio(tracks)
    }
}

private struct WatchMediaSwipeActionsModifier: ViewModifier {
    let target: WatchMediaActionTarget
    @State private var showsActions = false

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button {
                    showsActions = true
                } label: {
                    Label("More", systemImage: EnsembleDesign.Icon.more)
                }
                .tint(EnsembleDesign.Color.neutralStatus)
            }
            .watchMediaActions(target, isPresented: $showsActions)
    }
}

private extension View {
    func watchMediaSwipeActions(_ target: WatchMediaActionTarget) -> some View {
        modifier(WatchMediaSwipeActionsModifier(target: target))
    }

    func watchMediaActions(
        _ target: WatchMediaActionTarget,
        isPresented: Binding<Bool>
    ) -> some View {
        modifier(WatchMediaActionsModifier(target: target, isPresented: isPresented))
    }

}

private struct WatchMediaActionsModifier: ViewModifier {
    @EnvironmentObject private var experience: WatchExperienceModel
    let target: WatchMediaActionTarget
    @Binding var isPresented: Bool
    @State private var showsDeleteConfirmation = false
    @State private var playlistTracks: [EnsembleTrack] = []
    @State private var showsPlaylistPicker = false

    func body(content: Content) -> some View {
        content
            .confirmationDialog(target.title, isPresented: $isPresented, titleVisibility: .visible) {
                WatchMediaActionButtons(target: target) { tracks in
                    playlistTracks = tracks
                    showsPlaylistPicker = true
                } requestDelete: {
                    showsDeleteConfirmation = true
                }
            }
            .sheet(isPresented: $showsPlaylistPicker) {
                NavigationStack {
                    if experience.playbackTarget == .remote {
                        WatchRemotePlaylistPicker(tracks: playlistTracks)
                    } else {
                        WatchPlaylistPicker(tracks: playlistTracks)
                    }
                }
            }
            .alert("Delete \(target.title)?", isPresented: $showsDeleteConfirmation) {
                if let item = target.deletionItem {
                    Button("Delete", role: .destructive) {
                        Task { _ = await experience.delete(item) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes it from your Plex library.")
            }
    }
}

private struct WatchMediaActionButtons: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    @EnvironmentObject private var remoteSession: WatchSessionModel
    @Environment(\.watchNavigateToMedia) private var navigateToMedia
    @Environment(\.watchOpenNowPlaying) private var openNowPlaying
    let target: WatchMediaActionTarget
    let actions: [EnsembleMediaAction]
    let openPlaylistPicker: ([EnsembleTrack]) -> Void
    let requestDelete: () -> Void
    /// Called after an action that finishes on tap, so a list-based menu can close itself.
    let didPerform: () -> Void

    init(
        target: WatchMediaActionTarget,
        actions: [EnsembleMediaAction] = EnsembleMediaActionCatalog.ordered.map(\.action),
        openPlaylistPicker: @escaping ([EnsembleTrack]) -> Void,
        requestDelete: @escaping () -> Void,
        didPerform: @escaping () -> Void = {}
    ) {
        self.target = target
        self.actions = actions
        self.openPlaylistPicker = openPlaylistPicker
        self.requestDelete = requestDelete
        self.didPerform = didPerform
    }

    var body: some View {
        ForEach(EnsembleMediaActionCatalog.ordered.filter { actions.contains($0.action) }, id: \.action.rawValue) { descriptor in
            actionView(descriptor)
                .disabled(!actionAvailability(for: descriptor.action).isAvailable)
                .accessibilityHint(actionAvailability(for: descriptor.action).reason ?? "")
        }
        .task {
            if experience.playbackTarget == .remote {
                remoteSession.send(.requestPlaylistTargets)
            } else {
                await experience.loadPlaylistTargets()
            }
        }
        if let unavailableReason {
            Button(unavailableReason) {}
                .disabled(true)
        }
    }

    @ViewBuilder
    private func actionView(_ descriptor: EnsembleMediaActionDescriptor) -> some View {
        switch descriptor.action {
        case .play:
            playbackButton(descriptor, kind: .play)
        case .shuffle:
            if target.supportsShuffle { playbackButton(descriptor, kind: .shuffle) }
        case .radio:
            if target.supportsRadio { playbackButton(descriptor, kind: .radio) }
        case .playNext:
            playbackButton(descriptor, kind: .playNext)
        case .playLast:
            playbackButton(descriptor, kind: .playLast)
        case .addToPlaylist:
            Button {
                Task {
                    let tracks = await target.loadTracks(in: experience)
                    if experience.playbackTarget == .remote {
                        remoteSession.send(.requestPlaylistTargets)
                    } else {
                        await experience.loadPlaylistTargets()
                    }
                    openPlaylistPicker(tracks)
                }
            } label: {
                Label(descriptor.title, systemImage: descriptor.systemImage)
            }
        case .addToRecentPlaylist:
            if experience.playbackTarget == .remote,
               let recent = remoteSession.playlistTargets
                .filter({ playlist in
                    target.sourceKeys.contains {
                        EnsembleSourceScope.isCompatible($0, playlist.sourceKey)
                    }
                })
                .max(by: { ($0.updatedAt ?? 0, $0.id) < ($1.updatedAt ?? 0, $1.id) }) {
                Button {
                    // The iPhone reads the whole list when all of it is on the playlist's server.
                    let collection = target.companionCollection(in: experience).flatMap { collection in
                        collection.members.allSatisfy { EnsembleSourceScope.isCompatible($0.sourceKey, recent.sourceKey) }
                            ? collection : nil
                    }
                    let target = target, experience = experience
                    remoteSession.requestAction(
                        .addItemsToPlaylist,
                        collection: collection,
                        targetID: recent.id,
                        targetSourceKey: recent.sourceKey
                    ) {
                        await target.loadTracks(in: experience)
                            .filter { EnsembleSourceScope.isCompatible($0.sourceKey, recent.sourceKey) }
                            .map(\.companionPayload)
                    }
                    didPerform()
                } label: {
                    Label("Add to \(recent.title)", systemImage: descriptor.systemImage)
                }
            } else if let recent = experience.recentPlaylistTarget,
                      !recent.isSmart,
                      targetCanAddToPlaylist(target, with: recent) {
                Button {
                    Task {
                        let tracks = await target.loadTracks(in: experience)
                        let compatibleTracks = tracks.filter { isCompatible($0, with: recent) }
                        _ = await experience.addToPlaylist(compatibleTracks, target: recent)
                    }
                    didPerform()
                } label: {
                    Label("Add to \(recent.title)", systemImage: descriptor.systemImage)
                }
            }
        case .favorite:
            if let track = target.trackForFavorite {
                Button {
                    if experience.playbackTarget == .remote {
                        remoteSession.send(
                            .setItemFavorite,
                            tracks: [track.companionPayload],
                            booleanValue: track.isFavorite != true
                        )
                    } else {
                        experience.toggleFavorite(track)
                    }
                    didPerform()
                } label: {
                    Label(
                        track.isFavorite == true ? "Unfavorite" : descriptor.title,
                        systemImage: track.isFavorite == true
                            ? EnsembleDesign.Icon.favoriteRemove
                            : descriptor.systemImage
                    )
                }
            }
        case .pin:
            if target.canPin(in: experience) {
                Button {
                    target.togglePin(in: experience)
                    didPerform()
                } label: {
                    Label(
                        target.isPinned(in: experience) ? "Unpin" : descriptor.title,
                        systemImage: target.isPinned(in: experience)
                            ? EnsembleDesign.Icon.unpin
                            : descriptor.systemImage
                    )
                }
            }
        case .goToAlbum:
            if let destination = target.albumDestination {
                Button { navigateToMedia(destination) } label: {
                    Label(descriptor.title, systemImage: descriptor.systemImage)
                }
            }
        case .goToArtist:
            if let destination = target.artistDestination {
                Button { navigateToMedia(destination) } label: {
                    Label(descriptor.title, systemImage: descriptor.systemImage)
                }
            }
        case .share:
            if let shareURL = target.shareURL {
                ShareLink(item: shareURL) {
                    Label(descriptor.title, systemImage: descriptor.systemImage)
                }
            }
        case .delete:
            if target.deletionItem != nil {
                Button(role: .destructive, action: requestDelete) {
                    Label(descriptor.title, systemImage: descriptor.systemImage)
                }
            }
        }
    }

    private func playbackButton(
        _ descriptor: EnsembleMediaActionDescriptor,
        kind: WatchCompanionCommandKind
    ) -> some View {
        Button {
            if experience.routeNewPlayback(phone: remoteSession) == .remote {
                // The iPhone reads the whole list itself when it can.
                let collection = target.companionCollection(in: experience)
                let target = target, experience = experience
                let loadTracks: @MainActor () async -> [WatchCompanionTrackPayload] = {
                    await target.loadTracks(in: experience).map(\.companionPayload)
                }
                if kind == .playNext || kind == .playLast {
                    remoteSession.requestAction(kind, collection: collection, loadTracks: loadTracks)
                } else {
                    remoteSession.requestQueueReplacement(WatchRemoteQueueReplacementRequest(
                        kind: kind, collection: collection, loadTracks: loadTracks
                    ))
                    openNowPlaying()
                }
                return
            }
            Task {
                let tracks = await target.loadTracks(in: experience)
                switch kind {
                case .shuffle:
                    target.play(tracks, in: experience, shuffled: true)
                case .radio:
                    experience.playRadio(tracks)
                case .playNext:
                    experience.playNext(tracks)
                case .playLast:
                    experience.playLast(tracks)
                default:
                    target.play(tracks, in: experience)
                }
                if kind == .play || kind == .shuffle || kind == .radio {
                    openNowPlaying()
                }
            }
        } label: {
            Label(descriptor.title, systemImage: descriptor.systemImage)
        }
    }

    private func actionAvailability(for action: EnsembleMediaAction) -> MusicItemActionAvailability {
        let isPlaybackAction = [.play, .shuffle, .radio, .playNext, .playLast].contains(action)
        let device = isPlaybackAction ? experience.newPlaybackTarget(phone: remoteSession) : experience.playbackTarget
        guard device == .remote,
              isPlaybackAction || [.addToPlaylist, .addToRecentPlaylist, .favorite].contains(action) else {
            return .available
        }
        guard remoteSession.isReachable else {
            return .unavailable(reason: "Reconnect to iPhone")
        }
        return remoteSession.canControl(sourceKeys: target.sourceKeys)
            ? .available
            : .unavailable(reason: "Source isn’t synced to iPhone")
    }

    private var unavailableReason: String? {
        EnsembleMediaActionCatalog.ordered
            .filter { actions.contains($0.action) }
            .compactMap { actionAvailability(for: $0.action).reason }
            .first
    }

    private func targetCanAddToPlaylist(
        _ target: WatchMediaActionTarget,
        with playlist: EnsemblePlexPlaylistTarget
    ) -> Bool {
        target.sourceKeys.contains {
            $0 == playlist.sourceKey || $0.hasPrefix(playlist.sourceKey + ":")
        }
    }

    private func isCompatible(_ track: EnsembleTrack, with playlist: EnsemblePlexPlaylistTarget) -> Bool {
        track.sourceKey == playlist.sourceKey || track.sourceKey.hasPrefix(playlist.sourceKey + ":")
    }
}

private struct WatchPlaylistPicker: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    @Environment(\.dismiss) private var dismiss
    let tracks: [EnsembleTrack]
    @State private var searchText = ""
    @State private var showsCreate = false

    private var compatibleTargets: [EnsemblePlexPlaylistTarget] {
        experience.playlistTargets.filter { target in
            !target.isSmart && tracks.contains { isCompatible($0, with: target) }
        }
        .filter { searchText.isEmpty || $0.title.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        List {
            if let recent = experience.recentPlaylistTarget,
               !recent.isSmart,
               tracks.contains(where: { isCompatible($0, with: recent) }) {
                Section("Recent") {
                    Button {
                        add(to: recent)
                    } label: {
                        Label("Add to \(recent.title)", systemImage: EnsembleDesign.Icon.recentPlaylist)
                    }
                }
            }

            Section("Playlists") {
                if compatibleTargets.isEmpty {
                    Text("No compatible playlists")
                        .foregroundStyle(EnsembleDesign.Color.secondaryText)
                } else {
                    ForEach(compatibleTargets) { target in
                        Button {
                            add(to: target)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(target.title)
                                Text(sourceTitle(for: target))
                                    .font(.caption2)
                                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    showsCreate = true
                } label: {
                    Label("New Playlist…", systemImage: EnsembleDesign.Icon.add)
                }
                .disabled(tracks.isEmpty)
            }
        }
        .navigationTitle("Add to Playlist")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Cancel") { dismiss() }
            }
        }
        .searchable(text: $searchText, prompt: "Search playlists")
        .sheet(isPresented: $showsCreate) {
            WatchNewPlaylistView(sourceKeys: newPlaylistSourceKeys) { title, sourceKey in
                let sourceTracks = tracks.filter {
                    EnsembleSourceScope.isCompatible($0.sourceKey, sourceKey)
                }
                return await experience.createPlaylist(
                    title: title,
                    tracks: sourceTracks,
                    sourceKey: sourceKey
                )
            }
        }
    }

    private func add(to target: EnsemblePlexPlaylistTarget) {
        let sourceTracks = tracks.filter { isCompatible($0, with: target) }
        Task {
            guard !sourceTracks.isEmpty else { return }
            if await experience.addToPlaylist(sourceTracks, target: target) != nil {
                dismiss()
            }
        }
    }

    private func isCompatible(_ track: EnsembleTrack, with target: EnsemblePlexPlaylistTarget) -> Bool {
        track.sourceKey == target.sourceKey || track.sourceKey.hasPrefix(target.sourceKey + ":")
    }

    private func sourceTitle(for target: EnsemblePlexPlaylistTarget) -> String {
        target.sourceKey.split(separator: ":").last.map(String.init) ?? target.sourceKey
    }

    private var newPlaylistSourceKeys: [String] {
        Array(Set(tracks.compactMap { EnsembleSourceScope(sourceKey: $0.sourceKey)?.serverSourceKey })).sorted()
    }
}

private struct WatchRemotePlaylistPicker: View {
    @EnvironmentObject private var remoteSession: WatchSessionModel
    @Environment(\.dismiss) private var dismiss
    let tracks: [EnsembleTrack]
    @State private var searchText = ""
    @State private var showsCreate = false

    private var targets: [WatchCompanionPlaylistTargetSnapshot] {
        remoteSession.playlistTargets
            .filter { target in
                tracks.contains { EnsembleSourceScope.isCompatible($0.sourceKey, target.sourceKey) }
            }
            .filter { searchText.isEmpty || $0.title.localizedCaseInsensitiveContains(searchText) }
    }

    private var recent: WatchCompanionPlaylistTargetSnapshot? {
        targets.max { ($0.updatedAt ?? 0, $0.id) < ($1.updatedAt ?? 0, $1.id) }
    }

    var body: some View {
        List {
            if let recent {
                Section("Recent") { targetButton(recent) }
            }
            Section("Playlists") {
                if targets.isEmpty {
                    Text("No compatible playlists")
                        .foregroundStyle(EnsembleDesign.Color.secondaryText)
                } else {
                    ForEach(targets) { target in
                        targetButton(target)
                    }
                }
            }
            Section {
                Button {
                    showsCreate = true
                } label: {
                    Label("New Playlist…", systemImage: EnsembleDesign.Icon.add)
                }
                .disabled(newPlaylistSourceKeys.isEmpty || remoteSession.isCommandInFlight)
            }
        }
        .navigationTitle("Add to Playlist")
        .searchable(text: $searchText, prompt: "Search playlists")
        .task { remoteSession.send(.requestPlaylistTargets) }
        .sheet(isPresented: $showsCreate) {
            WatchNewPlaylistView(sourceKeys: newPlaylistSourceKeys) { title, sourceKey in
                let compatibleTracks = tracks.filter {
                    EnsembleSourceScope.isCompatible($0.sourceKey, sourceKey)
                }
                return await withCheckedContinuation { continuation in
                    remoteSession.send(
                        .createPlaylist,
                        tracks: compatibleTracks.map(\.companionPayload),
                        targetSourceKey: sourceKey,
                        targetTitle: title
                    ) { accepted, _ in
                        continuation.resume(returning: accepted)
                    }
                }
            }
        }
    }

    private func targetButton(_ target: WatchCompanionPlaylistTargetSnapshot) -> some View {
        let compatibleTracks = tracks.filter {
            EnsembleSourceScope.isCompatible($0.sourceKey, target.sourceKey)
        }
        return Button(target.title) {
            remoteSession.send(
                .addItemsToPlaylist,
                tracks: compatibleTracks.map(\.companionPayload),
                targetID: target.id,
                targetSourceKey: target.sourceKey
            ) { accepted, _ in
                if accepted { dismiss() }
            }
        }
        .disabled(compatibleTracks.isEmpty || remoteSession.isCommandInFlight)
    }

    private var newPlaylistSourceKeys: [String] {
        Array(Set(tracks.compactMap { EnsembleSourceScope(sourceKey: $0.sourceKey)?.serverSourceKey })).sorted()
    }
}

private struct WatchNewPlaylistView: View {
    @Environment(\.dismiss) private var dismiss
    let sourceKeys: [String]
    let create: (String, String) async -> Bool
    @State private var title = ""
    @State private var selectedSourceKey = ""
    @State private var isSubmitting = false

    var body: some View {
        VStack(spacing: 10) {
            Text("New Playlist")
                .font(.headline)
            TextField("Name", text: $title)
            if sourceKeys.count > 1 {
                Picker("Source", selection: $selectedSourceKey) {
                    ForEach(sourceKeys, id: \.self) { sourceKey in
                        Text(sourceTitle(sourceKey)).tag(sourceKey)
                    }
                }
            }
            Button("Create") {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, let sourceKey else { return }
                isSubmitting = true
                Task {
                    if await create(trimmed, sourceKey) { dismiss() }
                    isSubmitting = false
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSubmitting || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sourceKey == nil)
            Button("Cancel") { dismiss() }
        }
        .padding()
        .onAppear {
            if selectedSourceKey.isEmpty {
                selectedSourceKey = sourceKeys.first ?? ""
            }
        }
    }

    private var sourceKey: String? {
        sourceKeys.contains(selectedSourceKey) ? selectedSourceKey : sourceKeys.first
    }

    private func sourceTitle(_ sourceKey: String) -> String {
        sourceKey.split(separator: ":").last.map(String.init) ?? sourceKey
    }
}

private extension EnsembleTrack {
    var companionPayload: WatchCompanionTrackPayload {
        WatchCompanionTrackPayload(
            id: id,
            playlistItemID: playlistItemID,
            title: title,
            artistName: artistName,
            albumID: albumID,
            artistID: artistID,
            albumTitle: albumTitle,
            trackNumber: trackNumber,
            discNumber: discNumber,
            duration: duration,
            artworkPath: artworkPath,
            streamKey: streamKey,
            sourceKey: sourceKey
        )
    }
}

private struct WatchMediaMoreButton: View {
    let target: WatchMediaActionTarget
    @State private var showsActions = false

    var body: some View {
        Button {
            showsActions = true
        } label: {
            Image(systemName: EnsembleDesign.Icon.more)
                .frame(width: 34, height: 34)
                .background(Circle().fill(EnsembleDesign.Color.secondaryControlFill))
        }
        .buttonStyle(.plain)
        .tint(EnsembleDesign.Color.primaryText)
        .accessibilityLabel("More Actions")
        .watchMediaActions(target, isPresented: $showsActions)
    }
}

private struct WatchCollectionPlaybackControls: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    @EnvironmentObject private var remoteSession: WatchSessionModel
    @Environment(\.watchOpenNowPlaying) private var openNowPlaying
    let title: String
    let target: WatchMediaActionTarget
    let tracks: [EnsembleTrack]
    /// The list the iPhone reads itself, so iPhone playback need not wait for the tracks here.
    let collection: EnsembleCompanionCollection?
    @State private var loadingKind: WatchCompanionCommandKind?

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 10) {
                actionButton("Play", systemImage: EnsembleDesign.Icon.play, kind: .play)
                if target.supportsShuffle {
                    actionButton("Shuffle", systemImage: EnsembleDesign.Icon.shuffle, kind: .shuffle)
                }
                if target.supportsRadio {
                    actionButton("Radio", systemImage: EnsembleDesign.Icon.radio, kind: .radio)
                }
                WatchMediaMoreButton(target: target)
            }
            if remotePlaybackDisabled {
                Text("Source isn’t synced to iPhone")
                    .font(.caption2)
                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
            }
        }
    }

    private func actionButton(
        _ label: String,
        systemImage: String,
        kind: WatchCompanionCommandKind
    ) -> some View {
        Button {
            if tracks.isEmpty && !sendsCollection {
                // Tracks are still loading: show progress on this button and play once they arrive.
                loadingKind = kind
                Task {
                    let loaded = await target.loadTracks(in: experience)
                    guard loadingKind == kind else { return }
                    loadingKind = nil
                    play(kind, tracks: loaded)
                }
            } else {
                play(kind, tracks: tracks)
            }
        } label: {
            ZStack {
                if loadingKind == kind {
                    ProgressView()
                } else {
                    Image(systemName: systemImage)
                }
            }
            .frame(width: 34, height: 34)
            .background(Circle().fill(EnsembleDesign.Color.secondaryControlFill))
        }
        .buttonStyle(.plain)
        .tint(EnsembleDesign.Color.primaryText)
        .accessibilityLabel("\(label) \(title)")
        .accessibilityValue(loadingKind == kind ? "Loading" : "")
        .disabled(loadingKind != nil || remotePlaybackDisabled)
    }

    /// New playback goes to an iPhone that reads this list itself.
    private var sendsCollection: Bool {
        collection != nil
            && remoteSession.supportsCollections
            && experience.newPlaybackTarget(phone: remoteSession) == .remote
    }

    private func play(_ kind: WatchCompanionCommandKind, tracks: [EnsembleTrack]) {
        if experience.routeNewPlayback(phone: remoteSession) == .remote {
            let target = target, experience = experience
            remoteSession.requestQueueReplacement(WatchRemoteQueueReplacementRequest(
                kind: kind,
                collection: collection,
                loadTracks: {
                    (tracks.isEmpty ? await target.loadTracks(in: experience) : tracks).map(\.companionPayload)
                }
            ))
        } else {
            guard !tracks.isEmpty else { return }
            switch kind {
            case .shuffle:
                target.play(tracks, in: experience, shuffled: true)
            case .radio:
                experience.playRadio(tracks)
            default:
                target.play(tracks, in: experience)
            }
        }
        openNowPlaying()
    }

    private var remotePlaybackDisabled: Bool {
        experience.newPlaybackTarget(phone: remoteSession) == .remote
            && !remoteSession.canControl(sourceKeys: target.sourceKeys)
    }
}

private struct WatchCollectionHero: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    let title: String
    let artworkItem: EnsembleMediaSummary?
    let fallbackArtworkTrack: EnsembleTrack?
    @State private var artworkURL: URL?

    var body: some View {
        VStack(spacing: 4) {
            WatchArtworkImage(url: artworkURL)
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: EnsembleDesign.Radius.control, style: .continuous))

            HStack {
                Text(title)
                    .font(.headline)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 8)
        .task(id: artworkTaskID) {
            if let artworkItem, artworkItem.artworkPath != nil {
                artworkURL = await experience.artworkURL(for: artworkItem, size: 320)
            } else if let fallbackArtworkTrack {
                artworkURL = await experience.artworkURL(for: fallbackArtworkTrack, size: 320)
            } else {
                artworkURL = nil
            }
        }
    }

    private var artworkTaskID: String {
        "\(artworkItem?.id ?? "none")-\(fallbackArtworkTrack?.id ?? "none")-\(experience.artworkContextID)"
    }
}

private struct WatchMediaActionDestination: Hashable {
    let id: String
    let kindRawValue: String
    let title: String
    let subtitle: String?
    let albumID: String?
    let artistID: String?
    let artworkPath: String?
    let sourceKey: String
    let isSmart: Bool?

    init(item: EnsembleMediaSummary) {
        id = item.id
        kindRawValue = item.kind.rawValue
        title = item.title
        subtitle = item.subtitle
        albumID = item.albumID
        artistID = item.artistID
        artworkPath = item.artworkPath
        sourceKey = item.sourceKey
        isSmart = item.isSmart
    }

    var mediaSummary: EnsembleMediaSummary {
        EnsembleMediaSummary(
            id: id,
            kind: EnsembleMediaKind(rawValue: kindRawValue) ?? .track,
            title: title,
            subtitle: subtitle,
            albumID: albumID,
            artistID: artistID,
            artworkPath: artworkPath,
            sourceKey: sourceKey,
            isSmart: isSmart
        )
    }
}

private struct WatchNavigateToMediaKey: EnvironmentKey {
    static let defaultValue: (WatchMediaActionDestination) -> Void = { _ in }
}

private struct WatchSessionKey: EnvironmentKey {
    static let defaultValue: WatchSessionModel? = nil
}

private struct WatchOpenNowPlayingKey: EnvironmentKey {
    static let defaultValue = WatchOpenNowPlayingAction()
}

/// Opens Now Playing. It keeps one identity for the app's life, so a view reading it is not redrawn each time the
/// root redraws (a fresh closure would count as a change on every iPhone update).
struct WatchOpenNowPlayingAction: Sendable {
    /// Set once by the root view and only used on the main actor.
    final class Handler: @unchecked Sendable {
        @MainActor var action: () -> Void = {}
    }

    let handler: Handler

    init(handler: Handler = Handler()) {
        self.handler = handler
    }

    @MainActor
    func callAsFunction() {
        handler.action()
    }
}

private extension WatchExperienceModel {
    /// With Control iPhone chosen, the iPhone. Otherwise playback started on the Watch plays here, unless the
    /// iPhone is already playing.
    func newPlaybackTarget(phone: WatchSessionModel) -> EnsemblePlaybackTarget {
        controlsPhone || (!playback.isPlaying && phone.isPlayingOnPhone) ? .remote : .local
    }

    /// Points controls at the device new playback goes to and returns it.
    func routeNewPlayback(phone: WatchSessionModel) -> EnsemblePlaybackTarget {
        let target = newPlaybackTarget(phone: phone)
        playbackTarget = target
        return target
    }
}

private extension WatchSessionModel {
    /// Plays the list on the iPhone from the tapped track. The iPhone reads `collection` itself when it can;
    /// otherwise the Watch sends the list.
    func requestPlay(_ track: EnsembleTrack, in tracks: [EnsembleTrack], collection: EnsembleCompanionCollection?) {
        requestQueueReplacement(WatchRemoteQueueReplacementRequest(
            kind: .play,
            collection: collection,
            start: track.companionPayload,
            loadTracks: { tracks.map(\.companionPayload) }
        ))
    }
}

private extension EnvironmentValues {
    var watchNavigateToMedia: (WatchMediaActionDestination) -> Void {
        get { self[WatchNavigateToMediaKey.self] }
        set { self[WatchNavigateToMediaKey.self] = newValue }
    }

    /// The iPhone session for views that only act on it. Unlike `@EnvironmentObject`, reading it does not redraw
    /// the view on every iPhone update.
    var watchSession: WatchSessionModel? {
        get { self[WatchSessionKey.self] }
        set { self[WatchSessionKey.self] = newValue }
    }

    var watchOpenNowPlaying: WatchOpenNowPlayingAction {
        get { self[WatchOpenNowPlayingKey.self] }
        set { self[WatchOpenNowPlayingKey.self] = newValue }
    }
}

private struct WatchArtistAlbumSummary: Identifiable {
    let id: String
    let title: String
    let artistName: String?
    let sourceKey: String
    let tracks: [EnsembleTrack]

    var representativeTrack: EnsembleTrack? {
        tracks.first
    }

    var mediaSummary: EnsembleMediaSummary? {
        guard let albumID = representativeTrack?.albumID else { return nil }
        return EnsembleMediaSummary(
            id: albumID,
            kind: .album,
            title: title,
            subtitle: artistName,
            artworkPath: representativeTrack?.artworkPath,
            sourceKey: sourceKey
        )
    }

    var subtitle: String {
        let count = tracks.count
        return count == 1 ? "1 track" : "\(count) tracks"
    }

    static func albums(
        from tracks: [EnsembleTrack],
        catalogAlbums: [EnsembleMediaSummary],
        preferences: EnsembleMergingPreferences
    ) -> [WatchArtistAlbumSummary] {
        var albums: [WatchArtistAlbumSummary] = []
        var albumIndexesByKey: [String: Int] = [:]

        for track in tracks {
            let title = normalizedAlbumTitle(for: track)
            let albumID = track.albumID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = if let albumID, !albumID.isEmpty {
                "\(track.sourceKey)|\(albumID)"
            } else {
                "\(track.sourceKey)|\(title.lowercased())"
            }

            if let index = albumIndexesByKey[key] {
                let album = albums[index]
                albums[index] = WatchArtistAlbumSummary(
                    id: album.id,
                    title: album.title,
                    artistName: album.artistName,
                    sourceKey: album.sourceKey,
                    tracks: album.tracks + [track]
                )
            } else {
                albumIndexesByKey[key] = albums.count
                albums.append(WatchArtistAlbumSummary(
                    id: key,
                    title: title,
                    artistName: track.artistName,
                    sourceKey: track.sourceKey,
                    tracks: [track]
                ))
            }
        }

        let summaries = albums.compactMap { album -> EnsembleMediaSummary? in
            guard let albumID = album.representativeTrack?.albumID else { return nil }
            return catalogAlbums.first { $0.id == albumID && $0.sourceKey == album.sourceKey }
                ?? album.mediaSummary
        }
        guard summaries.count == albums.count else { return albums }

        return WatchMediaGroup.grouped(summaries, preferences: preferences).compactMap { group in
            let members = albums.filter { album in
                guard let albumID = album.representativeTrack?.albumID else { return false }
                return group.items.contains { $0.id == albumID && $0.sourceKey == album.sourceKey }
            }
            guard let primary = members.first(where: {
                $0.representativeTrack?.albumID == group.primaryItem.id && $0.sourceKey == group.primaryItem.sourceKey
            }) else { return nil }
            return WatchArtistAlbumSummary(
                id: group.id,
                title: primary.title,
                artistName: primary.artistName,
                sourceKey: primary.sourceKey,
                tracks: members.flatMap(\.tracks)
            )
        }
    }

    private static func normalizedAlbumTitle(for track: EnsembleTrack) -> String {
        guard let albumTitle = track.albumTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !albumTitle.isEmpty else {
            return "Unknown Album"
        }
        return albumTitle
    }
}

private enum WatchQueueSection: String, CaseIterable, Identifiable {
    case upNext
    case continuePlaying
    case autoplay

    var id: String { rawValue }
    var title: String {
        switch self {
        case .upNext: return "Up Next"
        case .continuePlaying: return "Continue Playing"
        case .autoplay: return "AutoPlay"
        }
    }

    var source: EnsembleQueueItemSource { EnsembleQueueItemSource(rawValue: rawValue)! }
}

private struct WatchQueueView: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    @EnvironmentObject private var remoteSession: WatchSessionModel

    var body: some View {
        List {
            if experience.playbackTarget == .remote {
                remoteQueue
            } else {
                localQueue
            }
        }
        .navigationTitle("Queue")
        .task(id: "\(experience.playbackTarget)-\(remoteSession.isReachable)") {
            if experience.playbackTarget == .remote, remoteSession.isReachable {
                remoteSession.requestQueue()
            }
        }
    }

    @ViewBuilder
    private var localQueue: some View {
        Section {
            queueControls(
                shuffle: experience.isShuffleEnabled,
                repeatTitle: localRepeatTitle,
                repeatEnabled: experience.repeatMode != .off,
                repeatOne: experience.repeatMode == .one,
                autoplay: experience.isAutoplayEnabled,
                toggleShuffle: experience.toggleShuffle,
                cycleRepeat: experience.cycleRepeatMode,
                toggleAutoplay: experience.toggleAutoplay
            )
        }

        let allItems = experience.upcomingQueueItems
        let items = Array(allItems.prefix(experience.queueDisplayLimit))
        if items.isEmpty {
            Text("Queue is empty")
                .foregroundStyle(EnsembleDesign.Color.secondaryText)
        } else {
            ForEach(WatchQueueSection.allCases) { section in
                let sectionItems = items.filter { $0.source == section.source }
                if !sectionItems.isEmpty {
                    Section(section.title) {
                        ForEach(sectionItems) { item in
                            Button {
                                experience.playQueueItem(id: item.id)
                            } label: {
                                WatchQueueRow(item: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            moreRow(totalCount: allItems.count)
        }
    }

    @ViewBuilder
    private var remoteQueue: some View {
        if !remoteSession.isReachable {
            Text("Reconnect to iPhone")
                .foregroundStyle(EnsembleDesign.Color.secondaryText)
        } else if let queue = remoteSession.queueSnapshot {
            Section {
                queueControls(
                    shuffle: remoteSession.snapshot?.isShuffleEnabled == true,
                    repeatTitle: remoteRepeatTitle,
                    repeatEnabled: (remoteSession.snapshot?.repeatMode ?? .off) != .off,
                    repeatOne: remoteSession.snapshot?.repeatMode == .one,
                    autoplay: remoteSession.snapshot?.isAutoplayEnabled == true,
                    toggleShuffle: { remoteSession.send(.toggleShuffle) },
                    cycleRepeat: { remoteSession.send(.cycleRepeatMode) },
                    toggleAutoplay: { remoteSession.send(.toggleAutoplay) },
                    disabled: remoteSession.isCommandInFlight
                )
            }

            let start = max(0, queue.currentQueueIndex + 1)
            let allItems = Array(queue.items.dropFirst(start))
            let items = Array(allItems.prefix(experience.queueDisplayLimit))
            if items.isEmpty {
                Text("Queue is empty")
                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
            } else {
                ForEach(WatchQueueSection.allCases) { section in
                    let sectionItems = items.filter { $0.source == section.source.rawValue }
                    if !sectionItems.isEmpty {
                        Section(section.title) {
                            ForEach(sectionItems, id: \.id) { item in
                                Button {
                                    remoteSession.send(
                                        .playQueueItem,
                                        itemID: item.id,
                                        itemSourceKey: item.sourceKey,
                                        itemPlaylistItemID: item.playlistItemID,
                                        queueRevision: queue.revision
                                    )
                                } label: {
                                    WatchRemoteQueueRow(item: item)
                                }
                                .buttonStyle(.plain)
                                .disabled(remoteSession.isCommandInFlight)
                            }
                        }
                    }
                }
                moreRow(totalCount: queue.totalUpcomingCount ?? allItems.count)
            }
        } else if let error = remoteSession.queueErrorMessage {
            Text(error).font(.caption)
            Button("Retry") { remoteSession.requestQueue() }
        } else {
            ProgressView("Loading queue")
        }
    }

    @ViewBuilder
    private func queueControls(
        shuffle: Bool,
        repeatTitle: String,
        repeatEnabled: Bool,
        repeatOne: Bool,
        autoplay: Bool,
        toggleShuffle: @escaping () -> Void,
        cycleRepeat: @escaping () -> Void,
        toggleAutoplay: @escaping () -> Void,
        disabled: Bool = false
    ) -> some View {
        HStack(spacing: 0) {
            Button(action: toggleShuffle) {
                Label(shuffle ? "Shuffle On" : "Shuffle Off", systemImage: EnsembleDesign.Icon.shuffle)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(shuffle ? EnsembleDesign.Color.accent : EnsembleDesign.Color.secondaryText)
            }
            Button(action: cycleRepeat) {
                Label(repeatTitle, systemImage: repeatOne ? "repeat.1" : EnsembleDesign.Icon.repeatMode)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(repeatEnabled ? EnsembleDesign.Color.accent : EnsembleDesign.Color.secondaryText)
            }
            Button(action: toggleAutoplay) {
                Label(autoplay ? "AutoPlay On" : "AutoPlay Off", systemImage: EnsembleDesign.Icon.autoplay)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(autoplay ? EnsembleDesign.Color.accent : EnsembleDesign.Color.secondaryText)
            }
        }
        .font(.title3)
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    @ViewBuilder
    private func moreRow(totalCount: Int) -> some View {
        if totalCount > experience.queueDisplayLimit {
            Text("\(totalCount - experience.queueDisplayLimit) more songs")
                .font(.caption2)
                .foregroundStyle(EnsembleDesign.Color.secondaryText)
        }
    }

    private var localRepeatTitle: String {
        switch experience.repeatMode {
        case .all: return "Repeat All"
        case .one: return "Repeat One"
        case .off: return "Repeat Off"
        }
    }

    private var remoteRepeatTitle: String {
        switch remoteSession.snapshot?.repeatMode {
        case .all: return "Repeat All"
        case .one: return "Repeat One"
        case .off, nil: return "Repeat Off"
        }
    }
}

private struct WatchQueueRow: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    let item: WatchQueueItem
    @State private var artworkURL: URL?

    var body: some View {
        HStack(spacing: 8) {
            WatchArtworkImage(url: artworkURL)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.track.title)
                    .font(.headline)
                    .lineLimit(2)
                Text(item.track.artistName ?? "Unknown Artist")
                    .font(.caption2)
                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
                    .lineLimit(1)
            }
        }
        .task(id: item.id) {
            artworkURL = await experience.artworkURL(for: item.track, size: 96)
        }
    }
}

private struct WatchRemoteQueueRow: View {
    let item: WatchCompanionQueueItemSnapshot

    var body: some View {
        HStack(spacing: 8) {
            if let artworkData = item.artworkData,
               let image = UIImage(data: artworkData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else {
                Image(systemName: EnsembleDesign.Icon.musicNote)
                    .frame(width: 36, height: 36)
                    .background(EnsembleDesign.Color.subtleFill)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.headline)
                    .lineLimit(2)
                Text(item.artistName ?? "Unknown Artist")
                    .font(.caption2)
                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
                    .lineLimit(1)
            }
        }
    }
}

private struct WatchNowPlayingView: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    @EnvironmentObject private var playback: WatchPlaybackController
    @EnvironmentObject private var remoteSession: WatchSessionModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.watchNavigateToMedia) private var navigateToMedia
    @State private var artwork: UIImage?
    @State private var blurredArtwork: UIImage?
    @State private var showsMoreActions = false
    @State private var currentPlaylistTracks: [EnsembleTrack] = []
    @State private var showsCurrentPlaylistPicker = false
    @State private var showsCurrentDeleteConfirmation = false

    var body: some View {
        ZStack {
            nowPlayingBackground

            if let presentation = currentPresentation {
                GeometryReader { geometry in
                    let artworkSide = min(136, min(geometry.size.width * 0.6, geometry.size.height * 0.48))

                    VStack(spacing: 4) {
                        Spacer(minLength: 0)

                        artworkView
                            .frame(width: artworkSide, height: artworkSide)
                            .clipShape(RoundedRectangle(cornerRadius: EnsembleDesign.Radius.card, style: .continuous))

                        VStack(spacing: 0) {
                            Text(presentation.title)
                                .font(.headline)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)

                            HStack(spacing: 4) {
                                Image(
                                    systemName: experience.playbackTarget == .remote
                                        ? EnsembleDesign.Icon.devicePhone
                                        : EnsembleDesign.Icon.deviceWatch
                                )
                                .font(.caption2)
                                .foregroundStyle(EnsembleDesign.Color.accent)
                                .accessibilityLabel(experience.playbackTarget == .remote ? "Playing on iPhone" : "Playing on Watch")

                                Text(presentation.artist)
                                    .font(.subheadline)
                                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 12)

                        Spacer(minLength: 0)
                    }
                    .safeAreaPadding(.bottom, 28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: EnsembleDesign.Icon.musicNote)
                        .font(.title)
                        .foregroundStyle(EnsembleDesign.Color.secondaryText)
                    Text("Nothing Playing")
                        .font(.headline)
                    Text(currentEmptyMessage)
                        .font(.caption2)
                        .foregroundStyle(EnsembleDesign.Color.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .padding()
            }
        }
        .navigationTitle("")
        .navigationBarBackButtonHidden(true)
        .digitalCrownAccessory {
            WatchSystemVolumeControl(origin: volumeControlOrigin)
                .id(volumeControlOrigin)
                .accessibilityLabel("Volume")
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: EnsembleDesign.Icon.close)
                }
                .accessibilityLabel("Close Now Playing")
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showsMoreActions = true
                } label: {
                    Image(systemName: EnsembleDesign.Icon.more)
                }
                .accessibilityLabel("More Actions")
            }

            ToolbarItemGroup(placement: .bottomBar) {
                previousButton
                playPauseButton
                nextButton
            }
        }
        .sheet(isPresented: $showsMoreActions) {
            moreActions
        }
        .onAppear {
            #if DEBUG
            if UserDefaults.standard.string(forKey: "EnsembleAutomationStartSurface") == "nowPlaying.more" {
                showsMoreActions = true
            }
            #endif
        }
        .task(id: artworkIdentity) {
            await loadArtwork()
        }
        .task(id: experience.playbackTarget) {
            if experience.playbackTarget == .remote, remoteSession.isReachable {
                remoteSession.send(.requestPlaylistTargets)
            }
        }
    }

    @ViewBuilder
    private var nowPlayingBackground: some View {
        if let blurredArtwork {
            Image(uiImage: blurredArtwork)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .saturation(0.8)
                .overlay(Color.black.opacity(0.42))
                .ignoresSafeArea()
        } else {
            Color.black.ignoresSafeArea()
        }
    }

    @ViewBuilder
    private var artworkView: some View {
        if let artwork {
            Image(uiImage: artwork)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                EnsembleDesign.Color.subtleFill
                Image(systemName: EnsembleDesign.Icon.musicNote)
                    .font(.title2)
                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
            }
        }
    }

    /// One flat list of full-width rows, laid out like Apple Music's Now Playing More menu.
    private var moreActions: some View {
        NavigationStack {
            List {
                NavigationLink {
                    WatchQueueView()
                } label: {
                    Label("Queue", systemImage: EnsembleDesign.Icon.queue)
                }

                Button {
                    experience.controlsPhone = experience.playbackTarget == .local
                    experience.playbackTarget = experience.controlsPhone ? .remote : .local
                    showsMoreActions = false
                } label: {
                    if experience.playbackTarget == .local {
                        Label("Control iPhone", systemImage: EnsembleDesign.Icon.devicePhone)
                    } else {
                        Label("Control Watch", systemImage: EnsembleDesign.Icon.deviceWatch)
                    }
                }

                if let currentTrack = currentActionTrack {
                    WatchMediaActionButtons(
                        target: .track(currentTrack),
                        actions: [.addToPlaylist, .addToRecentPlaylist, .favorite,
                                  .goToAlbum, .goToArtist, .share, .delete],
                        openPlaylistPicker: { tracks in
                            currentPlaylistTracks = tracks
                            showsCurrentPlaylistPicker = true
                        },
                        requestDelete: { showsCurrentDeleteConfirmation = true },
                        didPerform: { showsMoreActions = false }
                    )
                }
            }
            .navigationTitle("More")
        }
        .environment(\.watchNavigateToMedia) { destination in
            showsMoreActions = false
            dismiss()
            navigateToMedia(destination)
        }
        .sheet(isPresented: $showsCurrentPlaylistPicker) {
            NavigationStack {
                if experience.playbackTarget == .remote {
                    WatchRemotePlaylistPicker(tracks: currentPlaylistTracks)
                } else {
                    WatchPlaylistPicker(tracks: currentPlaylistTracks)
                }
            }
        }
        .alert(
            "Delete \(currentActionTrack?.title ?? "Track")?",
            isPresented: $showsCurrentDeleteConfirmation
        ) {
            if let track = currentActionTrack {
                Button("Delete", role: .destructive) {
                    if experience.playbackTarget == .remote {
                        remoteSession.send(
                            .deleteCurrentItem,
                            itemID: track.id,
                            itemSourceKey: track.sourceKey
                        )
                    } else {
                        Task { _ = await experience.delete(track.summary) }
                    }
                    showsMoreActions = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes it from your Plex library.")
        }
    }

    private var previousButton: some View {
        Button {
            if experience.playbackTarget == .local {
                experience.playPrevious()
            } else {
                remoteSession.send(.previous)
            }
        } label: {
            Image(systemName: EnsembleDesign.Icon.previous)
        }
        .accessibilityLabel("Previous")
        .disabled(previousDisabled)
    }

    private var playPauseButton: some View {
        Button {
            if experience.playbackTarget == .local {
                playback.togglePlayPause()
            } else {
                remoteSession.send(.togglePlayPause)
            }
        } label: {
            ZStack {
                Circle()
                    .fill(EnsembleDesign.Color.secondaryControlFill)
                    .frame(width: 32, height: 32)

                Circle()
                    .inset(by: 1)
                    .trim(from: 0, to: playbackProgress)
                    .stroke(EnsembleDesign.Color.primaryText, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 40, height: 40)

                Image(systemName: isPlaying ? EnsembleDesign.Icon.pause : EnsembleDesign.Icon.play)
                    .font(.headline)
            }
            .frame(width: 40, height: 40)
        }
        .buttonStyle(.plain)
        .tint(EnsembleDesign.Color.primaryText)
        .scaleEffect(1.15)
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
        .accessibilityValue("\(Int(playbackProgress * 100)) percent")
        .disabled(playPauseDisabled)
    }

    private var nextButton: some View {
        Button {
            if experience.playbackTarget == .local {
                experience.playNext()
            } else {
                remoteSession.send(.next)
            }
        } label: {
            Image(systemName: EnsembleDesign.Icon.next)
        }
        .accessibilityLabel("Next")
        .disabled(nextDisabled)
    }

    private var currentPresentation: WatchNowPlayingPresentation? {
        if experience.playbackTarget == .remote {
            guard let track = remoteSession.snapshot?.currentTrack else { return nil }
            return WatchNowPlayingPresentation(
                title: track.title,
                artist: track.artistName ?? "Unknown Artist"
            )
        }

        guard let track = playback.currentTrack else { return nil }
        return WatchNowPlayingPresentation(
            title: track.title,
            artist: track.artistName ?? "Unknown Artist"
        )
    }

    private var isPlaying: Bool {
        experience.playbackTarget == .local ? playback.isPlaying : remoteSession.isPlaying
    }

    private var playbackProgress: Double {
        experience.playbackTarget == .local ? playback.progress : remoteSession.progress
    }

    private var playPauseDisabled: Bool {
        if experience.playbackTarget == .local {
            return playback.currentTrack == nil
        }
        return remoteSession.snapshot?.currentTrack == nil
            || !remoteSession.isReachable
            || remoteSession.isCommandInFlight
    }

    private var previousDisabled: Bool {
        if experience.playbackTarget == .local {
            return !experience.canPlayPrevious
        }
        return remoteSession.snapshot?.currentTrack == nil
            || !remoteSession.isReachable
            || remoteSession.isCommandInFlight
    }

    private var nextDisabled: Bool {
        if experience.playbackTarget == .local {
            return !experience.canPlayNext
        }
        guard remoteSession.isReachable, let snapshot = remoteSession.snapshot else { return true }
        return snapshot.currentTrack == nil
            || snapshot.currentQueueIndex >= snapshot.queueCount - 1
            || remoteSession.isCommandInFlight
    }

    private var currentEmptyMessage: String {
        experience.playbackTarget == .local ? experience.playbackStatusMessage : remoteSession.statusMessage
    }

    private var currentActionTrack: EnsembleTrack? {
        if experience.playbackTarget == .local {
            return experience.currentQueueItem?.track
        }
        guard let track = remoteSession.snapshot?.currentTrack,
              let sourceKey = track.sourceKey else { return nil }
        return EnsembleTrack(
            id: track.id,
            title: track.title,
            artistName: track.artistName,
            albumID: track.albumID,
            artistID: track.artistID,
            albumTitle: track.albumTitle,
            trackNumber: track.trackNumber,
            discNumber: track.discNumber,
            duration: track.duration ?? remoteSession.snapshot?.duration ?? 0,
            sourceKey: sourceKey,
            isFavorite: track.isFavorite
        )
    }

    private var volumeControlOrigin: WKInterfaceVolumeControl.Origin {
        experience.playbackTarget == .local ? .local : .companion
    }

    private var artworkIdentity: String {
        if experience.playbackTarget == .remote {
            guard let track = remoteSession.snapshot?.currentTrack else { return "remote" }
            return "remote:\(track.id):\(track.artworkData?.hashValue ?? 0)"
        }
        guard let track = playback.currentTrack else { return "local" }
        return "local:\(track.sourceKey):\(track.id)"
    }

    private func loadArtwork() async {
        let identity = artworkIdentity
        artwork = nil
        blurredArtwork = nil

        if experience.playbackTarget == .remote {
            guard let data = remoteSession.snapshot?.currentTrack?.artworkData,
                  let image = UIImage(data: data) else { return }
            artwork = image
            blurredArtwork = WatchArtworkLoader.blurred(image, key: artworkIdentity)
            return
        }

        guard let track = playback.currentTrack,
              let url = await experience.artworkURL(for: track, size: 240),
              let image = await WatchArtworkLoader.image(from: url),
              !Task.isCancelled, identity == artworkIdentity else { return }
        playback.setNowPlayingArtwork(image, for: track)
        artwork = image
        blurredArtwork = WatchArtworkLoader.blurred(image, key: artworkIdentity)
    }
}

private struct WatchNowPlayingPresentation {
    let title: String
    let artist: String
}

private struct WatchSystemVolumeControl: WKInterfaceObjectRepresentable {
    let origin: WKInterfaceVolumeControl.Origin

    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        let control = WKInterfaceVolumeControl(origin: origin)
        focus(control)
        return control
    }

    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {
        focus(control)
    }

    static func dismantleWKInterfaceObject(
        _ control: WKInterfaceVolumeControl,
        coordinator: Void
    ) {
        control.resignFocus()
    }

    private func focus(_ control: WKInterfaceVolumeControl) {
        DispatchQueue.main.async {
            control.focus()
        }
    }
}

private extension View {
    func watchNowPlayingToolbar() -> some View {
        toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarLink()
            }
        }
    }
}

private struct WatchNowPlayingToolbarLink: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    @EnvironmentObject private var playback: WatchPlaybackController
    @EnvironmentObject private var remoteSession: WatchSessionModel
    @Environment(\.watchOpenNowPlaying) private var openNowPlaying

    var body: some View {
        Button {
            openNowPlaying()
        } label: {
            ZStack {
                Circle()
                    .fill(EnsembleDesign.Color.secondaryControlFill)
                Image(systemName: EnsembleDesign.Icon.waveform)
                    .font(.system(size: 15, weight: .semibold))
                    .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(EnsembleDesign.Color.primaryText, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 34, height: 34)
            .overlay(alignment: .bottomTrailing) {
                if hasTrack {
                    Image(systemName: isOnPhone ? EnsembleDesign.Icon.devicePhone : EnsembleDesign.Icon.deviceWatch)
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 15, height: 15)
                        .background(Circle().fill(EnsembleDesign.Color.accent))
                        .foregroundStyle(.white)
                        .offset(x: 3, y: 3)
                }
            }
        }
        .buttonStyle(.plain)
        .tint(EnsembleDesign.Color.primaryText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Now Playing")
        .accessibilityValue(hasTrack ? (isOnPhone ? "On iPhone" : "On Watch") : "Nothing playing")
    }

    private var isOnPhone: Bool {
        experience.playbackTarget == .remote
    }

    private var hasTrack: Bool {
        isOnPhone ? remoteSession.snapshot?.currentTrack != nil : playback.currentTrack != nil
    }

    private var isPlaying: Bool {
        isOnPhone ? remoteSession.isPlaying : playback.isPlaying
    }

    private var progress: Double {
        isOnPhone ? remoteSession.progress : playback.progress
    }
}

private enum WatchPinsGrid {
    static let spacing = EnsembleDesign.Spacing.sm
    static let cornerRadius = EnsembleDesign.Radius.compactControl
    static let columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: 3)
}

private enum WatchRecentGrid {
    static let spacing = EnsembleDesign.Spacing.sm
    static let columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: 2)
}

private struct WatchRecentAlbumCell: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    let item: EnsembleMediaSummary
    @State private var artworkURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WatchArtworkImage(url: artworkURL)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: EnsembleDesign.Radius.compactControl, style: .continuous))
            Text(item.title)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
        }
        .task(id: "\(item.watchListID)-\(experience.artworkContextID)") {
            artworkURL = await experience.artworkURL(for: item, size: 160)
        }
    }
}

private struct WatchPinArtworkTile: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    let item: EnsembleMediaSummary

    @State private var artworkURL: URL?

    var body: some View {
        WatchPinArtworkFrame(item: item, artworkURL: artworkURL)
            .aspectRatio(1, contentMode: .fit)
            .task(id: "\(item.id)-\(experience.artworkContextID)") {
                artworkURL = await experience.artworkURL(for: item, size: 112)
            }
    }
}

private struct WatchPinArtworkFrame: View {
    let item: EnsembleMediaSummary
    let artworkURL: URL?

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)

            if item.kind == .artist {
                artworkContent
                    .frame(width: side, height: side)
                    .clipShape(Circle())
                    .background(Circle().fill(EnsembleDesign.Color.subtleFill))
            } else {
                artworkContent
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: WatchPinsGrid.cornerRadius, style: .continuous))
                    .background(
                        RoundedRectangle(cornerRadius: WatchPinsGrid.cornerRadius, style: .continuous)
                            .fill(EnsembleDesign.Color.subtleFill)
                    )
            }
        }
    }

    @ViewBuilder
    private var artworkContent: some View {
        WatchArtworkImage(url: artworkURL)
    }
}

private struct WatchMediaRow: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    let item: EnsembleMediaSummary
    let subtitle: String?

    @State private var artworkURL: URL?

    init(item: EnsembleMediaSummary, subtitle: String? = nil) {
        self.item = item
        self.subtitle = subtitle ?? item.subtitle
    }

    var body: some View {
        HStack(spacing: 8) {
            WatchMediaArtworkThumbnail(
                artworkURL: artworkURL,
                isArtist: item.kind == .artist
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.headline)
                    .lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1)
                }
            }
        }
        .task(id: "\(item.id)-\(experience.artworkContextID)") {
            artworkURL = await experience.artworkURL(for: item, size: 80)
        }
    }
}

private struct WatchTrackRow: View {
    @EnvironmentObject private var experience: WatchExperienceModel
    let track: EnsembleTrack

    @State private var artworkURL: URL?

    var body: some View {
        HStack(spacing: 8) {
            WatchMediaArtworkThumbnail(artworkURL: artworkURL, isArtist: false)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.headline)
                    .lineLimit(2)
                Text(track.artistName ?? track.albumTitle ?? "Track")
                    .font(.caption2)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
                    .lineLimit(1)
            }
        }
        .task(id: "\(track.id)-\(experience.artworkContextID)") {
            artworkURL = await experience.artworkURL(for: track, size: 80)
        }
    }
}

private struct WatchAlbumTrackRow: View {
    let track: EnsembleTrack

    var body: some View {
        HStack(spacing: 8) {
            Text(track.trackNumber.map(String.init) ?? "")
                .font(.headline.monospacedDigit())
                .foregroundColor(EnsembleDesign.Color.secondaryText)
                .frame(width: 24, alignment: .trailing)

            Text(track.title)
                .font(.headline)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private extension EnsembleTrack {
    var watchListID: String {
        "\(sourceKey):\(playlistItemID ?? id)"
    }
}

private extension WatchExperienceModel {
    var artworkContextID: String {
        libraries
            .map { "\($0.sourceKey)@\($0.server.url)" }
            .sorted()
            .joined(separator: "|")
    }
}

private struct WatchMediaArtworkThumbnail: View {
    let artworkURL: URL?
    let isArtist: Bool

    var body: some View {
        if isArtist {
            thumbnail
                .clipShape(Circle())
        } else {
            thumbnail
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

    private var thumbnail: some View {
        WatchArtworkImage(url: artworkURL)
        .frame(width: 34, height: 34)
    }
}

private struct WatchArtworkImage: View {
    let url: URL?

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if url != nil {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(EnsembleDesign.Color.subtleFill)
            } else {
                EnsembleDesign.Color.subtleFill
            }
        }
        .task(id: url) {
            await loadImage()
        }
    }

    private func loadImage() async {
        image = nil
        guard let url else { return }
        let loaded = await WatchArtworkLoader.image(from: url)
        guard !Task.isCancelled else { return }
        image = loaded
    }
}

private enum WatchArtworkLoader {
    private static let blurredCache = NSCache<NSString, UIImage>()

    static func image(from url: URL) async -> UIImage? {
        if url.isFileURL { return UIImage(contentsOfFile: url.path) }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return UIImage(data: data)
    }

    static func blurred(_ image: UIImage, key: String) -> UIImage? {
        let cacheKey = key as NSString
        if let cached = blurredCache.object(forKey: cacheKey) { return cached }
        guard let source = image.cgImage else { return nil }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let output = pixels.withUnsafeMutableBytes { bytes -> CGImage? in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.interpolationQuality = .high
            context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
            return context.makeImage()
        }
        guard let output else { return nil }
        let result = UIImage(cgImage: output)
        blurredCache.setObject(result, forKey: cacheKey)
        return result
    }
}

private extension EnsembleMediaKind {
    var title: String {
        switch self {
        case .album: return "Album"
        case .artist: return "Artist"
        case .playlist: return "Playlist"
        case .track: return "Track"
        }
    }
}
