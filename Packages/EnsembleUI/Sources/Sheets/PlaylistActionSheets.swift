import EnsembleCloud
import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

#if canImport(AppKit)
import AppKit
#endif

public struct PlaylistPickerSheet: View {
    let nowPlayingVM: NowPlayingViewModel
    let tracks: [Track]
    let title: String
    let createsPlaylistAcrossSources: Bool
    let sharedItems: [CloudPlaylistItem]?
    let excludedPlaylistIDs: Set<String>

    @Environment(\.dismiss) private var dismiss
    @Environment(DependencyContainer.self) private var deps
    @State private var playlists: [Playlist] = []
    @State private var isLoading = true
    @State private var inferredServerSourceKey: String?
    @State private var isSubmitting = false
    @State private var searchText = ""
    @State private var listOptions = FilterOptions()
    @State private var pendingMissingPlaylist: DisplayPlaylist?
    /// The Shared Playlists and generation shown when the sheet opened. An add or create goes out under that
    /// generation, so it is refused if the account changed meanwhile.
    @State private var sharedSnapshot: (generation: Int?, playlists: [Playlist])?
    private var settingsManager: SettingsManager { deps.settingsManager }
    @State private var playlistsContainingSelection = Set<String>()
    /// Shared Playlists whose saved copy already holds every song being added.
    @State private var sharedContainingSelection = Set<CloudPlaylistID>()
    @State private var isNamingNewPlaylist = false
    @State private var newPlaylistPromptName = ""

    public init(
        nowPlayingVM: NowPlayingViewModel,
        tracks: [Track],
        title: String = "Add to Playlist",
        createsPlaylistAcrossSources: Bool = false,
        sharedItems: [CloudPlaylistItem]? = nil,
        excludedPlaylistIDs: Set<String> = []
    ) {
        self.nowPlayingVM = nowPlayingVM
        self.tracks = tracks
        self.title = title
        self.createsPlaylistAcrossSources = createsPlaylistAcrossSources
        self.sharedItems = sharedItems
        self.excludedPlaylistIDs = excludedPlaylistIDs
    }

    public var body: some View {
        platformBody
            .task {
                if sharedSnapshot == nil {
                    let service = deps.cloudPlaylistService
                    sharedSnapshot = (service.generation, service.playlistRows)
                }
                if inferredServerSourceKey == nil {
                    inferredServerSourceKey = await nowPlayingVM.resolveDefaultPlaylistServerSourceKey(for: tracks)
                }
                await loadPlaylists()
            }
            .task(id: sharedGeneration) { await loadSharedMembership() }
            .alert("New Playlist", isPresented: $isNamingNewPlaylist) {
                TextField("Playlist name", text: $newPlaylistPromptName)
                Button("Cancel", role: .cancel) {}
                let name = newPlaylistPromptName.trimmingCharacters(in: .whitespacesAndNewlines)
                if canCreateSharedNow, canCreateSourceNow {
                    Button("Create Shared Playlist") { createSharedPlaylist(named: name) }
                        .disabled(name.isEmpty)
                    Button("Create Playlist") { Task { await createPlaylist(named: name) } }
                        .disabled(name.isEmpty)
                } else if canCreateSharedNow || canCreateSourceNow {
                    Button("Create") {
                        if canCreateSharedNow { createSharedPlaylist(named: name) } else { Task { await createPlaylist(named: name) } }
                    }
                    .disabled(name.isEmpty)
                }
            }
            .alert(
                pendingMissingPlaylist.map { "Create “\($0.title)” on \(missingSourceNames(for: $0))?" } ?? "",
                isPresented: Binding(
                    get: { pendingMissingPlaylist != nil },
                    set: { if !$0 { pendingMissingPlaylist = nil } }
                ),
                presenting: pendingMissingPlaylist
            ) { playlist in
                Button("Create and Add") { submit(playlist) }
                Button("Cancel", role: .cancel) {}
            } message: { playlist in
                Text("It isn’t there yet. The songs \(missingSourceNames(for: playlist)) has will be added.")
            }
            .overlay {
                if isSubmitting {
                    ZStack {
                        EnsembleDesign.Color.modalProgressScrim
                            .ignoresSafeArea()
                        ProgressView("Updating playlist…")
                            .padding(TrackListLayoutMetrics.rowInterItemSpacing)
                            .ensembleMaterial(.sheet, cornerRadius: EnsembleDesign.Radius.control)
                    }
                }
            }
    }

    @ViewBuilder
    private var platformBody: some View {
        #if os(macOS)
        macOSBody
        #else
        listContent
            .nativeSheetNavigationContainer()
        #endif
    }

    #if os(macOS)
    private var macOSBody: some View {
        DesktopSheetScaffold(
            title: title,
            minWidth: 520,
            minHeight: 520
        ) {
            VStack(spacing: EnsembleDesign.Spacing.none) {
                MacSearchField(text: $searchText, prompt: "Find or create playlist")
                    .padding(.horizontal, EnsembleDesign.Spacing.xl)
                    .padding(.vertical, EnsembleDesign.Spacing.md)

                Divider()

                playlistList
                    .listStyle(.inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } footer: {
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    #endif

    private var listContent: some View {
        playlistList
            .searchable(text: $searchText, prompt: "Find or create playlist")
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
    }

    private var playlistList: some View {
        List {
            if !createsPlaylistAcrossSources, compatibleServerOptions.count > 1 {
                Section {
                    Picker("Playlists on", selection: $inferredServerSourceKey) {
                        ForEach(compatibleServerOptions) { source in
                            Text(source.name).tag(Optional(source.id))
                        }
                    }
                }
            }
            createSection
            let noCompatibleSongs = !isLoading && compatibleTrackCountForSelectedServer == 0
            let sections = DisplayPlaylist.sections(
                noCompatibleSongs ? filteredPlaylists.filter { $0.cloudPlaylistID != nil } : filteredPlaylists,
                by: listOptions.groupBy,
                now: Date(),
                calendar: .current
            )
            ForEach(sections) { section in
                Section {
                    ForEach(section.rows) { playlist in
                        playlistRow(for: playlist)
                    }
                } header: {
                    if let title = section.title { Text(title) }
                }
            }
            if isLoading || noCompatibleSongs || sections.isEmpty {
                Section {
                    if isLoading {
                        ProgressView("Loading playlists…")
                    } else if noCompatibleSongs {
                        Text("None of these songs can be added to a playlist here.")
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    } else {
                        Text("No playlists found.")
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                }
            }
        }
    }

    /// Above the list, so creating needs no scrolling: "New Playlist…" with an empty search, otherwise a row for
    /// each kind that has no playlist of that exact name yet.
    @ViewBuilder
    private var createSection: some View {
        let name = newPlaylistName
        if name.isEmpty {
            if canCreateShared || !playlistCreationSourceKeys.isEmpty {
                Section {
                    Button {
                        newPlaylistPromptName = ""
                        isNamingNewPlaylist = true
                    } label: {
                        CreateRowLabel(title: "New Playlist…", systemImage: EnsembleDesign.Icon.addCircleOutline, isOffline: isOffline)
                    }
                    .disabled(isSubmitting || !(canCreateSharedNow || canCreateSourceNow))
                    .accessibilityIdentifier("playlistPicker.newPlaylist")
                }
            }
        } else if shouldShowCreateAction || (canCreateShared && !hasExactSharedNameMatch) {
            Section {
                if shouldShowCreateAction {
                    Button {
                        Task { await createPlaylist(named: name) }
                    } label: {
                        CreateRowLabel(title: "Create Playlist \"\(name)\"", systemImage: EnsembleDesign.Icon.addCircleOutline, isOffline: isOffline)
                    }
                    .disabled(isSubmitting || playlistCreationSourceKeys.isEmpty)
                    .accessibilityIdentifier("playlistPicker.create")
                }
                if canCreateShared && !hasExactSharedNameMatch {
                    Button {
                        createSharedPlaylist(named: name)
                    } label: {
                        CreateRowLabel(title: "Create Shared Playlist \"\(name)\"", systemImage: EnsembleDesign.Icon.sharedPlaylist, isOffline: isOffline)
                    }
                    .disabled(isOffline)
                    .accessibilityIdentifier("playlistPicker.createShared")
                }
            }
        }
    }

    @ViewBuilder
    private func playlistRow(for playlist: DisplayPlaylist) -> some View {
        if let cloudID = playlist.cloudPlaylistID {
            sharedPlaylistRow(playlist, id: cloudID)
        } else {
            sourcePlaylistRow(for: playlist)
        }
    }

    /// A Shared Playlist takes any song from any source, so none of the source checks apply.
    private func sharedPlaylistRow(_ playlist: DisplayPlaylist, id: CloudPlaylistID) -> some View {
        let reason = deps.cloudPlaylistService.editBlockedReason(forPlaylist: id) ?? (isOffline ? "Offline" : nil)
        let alreadyAdded = sharedContainingSelection.contains(id)
        return Button {
            addToSharedPlaylist(playlist.primaryPlaylist, id: id)
        } label: {
            PlaylistPickerRowLabel(
                title: playlist.title,
                detail: reason
                    ?? (alreadyAdded ? "Already added" : PlaylistActionService.songCount(playlist.trackCount))
            ) {
                SharedPlaylistArtwork(id: id, size: .tiny)
                    .accessibilityLabel("Shared Playlist")
            }
        }
        .disabled(reason != nil || alreadyAdded || sharedGeneration == nil)
        .accessibilityHint(reason ?? "")
        .accessibilityIdentifier("playlistPicker.shared.\(playlist.title)")
    }

    private func sourcePlaylistRow(for playlist: DisplayPlaylist) -> some View {
        let target = targetPlaylist(for: playlist)
        let availability = target?.actionAvailability(for: .addItems)
        let alreadyAdded = target.map(playlistContainsSelection) == true && !createsPlaylistAcrossSources
        let requiresCreation = !missingSourceKeys(for: playlist).isEmpty

        return Button {
            if requiresCreation {
                pendingMissingPlaylist = playlist
            } else {
                submit(playlist)
            }
        } label: {
            PlaylistPickerRowLabel(
                title: playlist.title,
                detail: availability?.reason
                    ?? (alreadyAdded
                        ? "Already added"
                        : requiresCreation
                            ? "Create on \(missingSourceNames(for: playlist))…"
                            : PlaylistActionService.songCount(playlist.trackCount))
            ) {
                ArtworkView(playlist: playlist.primaryPlaylist, size: .tiny,
                            cornerRadius: ArtworkCornerRadius.square(for: .tiny))
            }
        }
        .disabled(isSubmitting || alreadyAdded || playlistCreationSourceKeys.isEmpty ||
                  (!createsPlaylistAcrossSources && availability?.isAvailable == false) ||
                  (requiresCreation && deps.syncCoordinator.isOffline))
        .accessibilityHint(availability?.reason ?? "")
    }

    private var filteredPlaylists: [DisplayPlaylist] {
        let preferences = settingsManager.mergingPreferences
        let grouped = DisplayPlaylist.group(playlists + sharedPlaylists,
            merge: preferences.isEnabled && preferences.mergePlaylists, preferences: preferences)
            .filter { !$0.playlists.contains { excludedPlaylistIDs.contains($0.sourceScopedID) } }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = query.isEmpty ? grouped : grouped.filter { $0.title.localizedCaseInsensitiveContains(query) }
        return PlaylistViewModel.sortDisplayPlaylists(
            matching,
            by: PlaylistSortOption(rawValue: listOptions.sortBy) ?? .title,
            ascending: listOptions.sortDirection == .ascending
        )
    }

    private var sharedGeneration: Int? {
        guard let generation = sharedSnapshot?.generation,
              generation == deps.cloudPlaylistService.generation else { return nil }
        return generation
    }

    private var sharedPlaylists: [Playlist] {
        guard sharedGeneration != nil else { return [] }
        let editableIDs = Set(deps.cloudPlaylistService.playlists.lazy.filter { $0.access != .view }.map(\.id))
        return (sharedSnapshot?.playlists ?? []).filter { playlist in
            playlist.cloudPlaylistID.map { editableIDs.contains($0) } ?? false
        }
    }

    private var canCreateShared: Bool {
        sharedGeneration != nil && deps.cloudPlaylistService.editBlockedReason() == nil
    }

    /// Shared edits need a connection; the Playlists screen's create rows use the same signal.
    private var isOffline: Bool { deps.syncCoordinator.isOffline }
    private var canCreateSharedNow: Bool { canCreateShared && !isOffline }
    private var canCreateSourceNow: Bool { !isOffline && !playlistCreationSourceKeys.isEmpty }

    private var hasExactSharedNameMatch: Bool {
        let name = newPlaylistName.lowercased()
        return deps.cloudPlaylistService.playlists.contains { $0.title?.lowercased() == name }
    }

    /// Closes at once; the edit outlives the sheet and reports by its toasts. It goes out under the generation the
    /// sheet showed, so it is refused if the account changed meanwhile.
    private func addToSharedPlaylist(_ playlist: Playlist, id: CloudPlaylistID) {
        guard let generation = sharedGeneration, !isOffline else { return }
        let (mutations, service, songs) = (deps.mutationCoordinator, deps.cloudPlaylistService, sharedSongs)
        dismiss()
        Task {
            await mutations.addToCloudPlaylist(items: songs, id: id, title: playlist.title, service: service, generation: generation)
        }
    }

    private func createSharedPlaylist(named name: String) {
        guard let generation = sharedGeneration, canCreateSharedNow, !name.isEmpty else { return }
        let (mutations, service, songs) = (deps.mutationCoordinator, deps.cloudPlaylistService, sharedSongs)
        dismiss()
        Task { _ = await mutations.createCloudPlaylist(title: name, items: songs, service: service, generation: generation) }
    }

    /// Reads each Shared Playlist's cached copy after the list shows, so a row can say "Already added".
    private func loadSharedMembership() async {
        guard let generation = sharedGeneration else { return }
        let songs = sharedSongs
        guard !songs.isEmpty else { return }
        var containing = Set<CloudPlaylistID>()
        for id in sharedPlaylists.compactMap(\.cloudPlaylistID) {
            guard !Task.isCancelled else { return }
            guard let read = await deps.cloudPlaylistService.playlist(id: id), read.generation == generation else { continue }
            if CloudPlaylistItem.allAlreadyAdded(songs, to: read.snapshot.items.map(\.value)) { containing.insert(id) }
        }
        sharedContainingSelection = containing
    }

    /// Another Shared Playlist's saved songs as they are, so songs this device can't play are copied too.
    private var sharedSongs: [CloudPlaylistItem] {
        sharedItems.map { CloudPlaylistItem.copies(of: $0) } ?? tracks.map { CloudPlaylistItem(track: $0) }
    }

    private var compatibleServerOptions: [PlaylistServerOption] {
        nowPlayingVM.playlistServerOptions().filter {
            nowPlayingVM.compatibleTrackCount(tracks, forServerSourceKey: $0.id) > 0
        }
    }

    private func targetPlaylist(for playlist: DisplayPlaylist) -> Playlist? {
        guard let sourceKey = inferredServerSourceKey else { return nil }
        return PlaylistActionService().playlist(named: playlist.title, forServerSourceKey: sourceKey,
            in: playlist.playlists) ?? PlaylistActionService().playlist(named: playlist.title,
                forServerSourceKey: sourceKey, in: playlists)
    }

    private func missingSourceKeys(for playlist: DisplayPlaylist) -> [String] {
        playlistCreationSourceKeys.filter { key in
            PlaylistActionService().playlist(named: playlist.title, forServerSourceKey: key, in: playlists) == nil
        }
    }

    private func missingSourceNames(for playlist: DisplayPlaylist) -> String {
        let keys = Set(missingSourceKeys(for: playlist))
        return compatibleServerOptions.filter { keys.contains($0.id) }.map(\.name).joined(separator: ", ")
    }

    private func submit(_ playlist: DisplayPlaylist) {
        if createsPlaylistAcrossSources {
            Task { await addAcrossSources(toNamedPlaylist: playlist.primaryPlaylist) }
        } else if let target = targetPlaylist(for: playlist) {
            addToPlaylist(target)
        } else {
            Task { await createPlaylist(named: playlist.title) }
        }
    }

    private var newPlaylistName: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasExactNameMatch: Bool {
        let name = newPlaylistName.lowercased()
        guard !name.isEmpty else { return false }
        return playlists.contains { $0.title.lowercased() == name }
    }

    private var shouldShowCreateAction: Bool {
        // Don't show the create option when offline — playlist creation requires a server round-trip
        guard !deps.syncCoordinator.isOffline else { return false }
        return !newPlaylistName.isEmpty && !hasExactNameMatch
    }

    private var compatibleTrackCountForSelectedServer: Int {
        guard !tracks.isEmpty else { return 0 }
        // If server source is still unknown, avoid false "no compatible tracks" state.
        guard inferredServerSourceKey != nil else { return tracks.count }
        return nowPlayingVM.compatibleTrackCount(tracks, forServerSourceKey: inferredServerSourceKey)
    }

    private var playlistCreationSourceKeys: [String] {
        if createsPlaylistAcrossSources {
            return nowPlayingVM.playlistServerOptions()
                .filter { nowPlayingVM.compatibleTrackCount(tracks, forServerSourceKey: $0.id) > 0 }
                .map(\.id)
        }
        return inferredServerSourceKey.map { [$0] } ?? []
    }

    private func loadPlaylists() async {
        isLoading = true
        playlistsContainingSelection = []
        defer { isLoading = false }
        do {
            listOptions = FilterPersistence.load(for: "Playlists")
            playlists = try await nowPlayingVM.loadPlaylists()
                .filter { !$0.isSmart }
            if !createsPlaylistAcrossSources {
                await loadCachedPlaylistMembership()
            }
        } catch {
            deps.toastCenter.show(
                ToastPayload(
                    style: .error,
                    iconSystemName: "wifi.exclamationmark",
                    title: "Couldn’t load playlists",
                    message: error.localizedDescription,
                    action: ToastAction(title: "Retry") {
                        Task { await loadPlaylists() }
                    },
                    isPersistent: true,
                    dedupeKey: "playlist-load-error"
                )
            )
        }
    }

    /// Disables a target only when every compatible selected track is already cached in it.
    /// If cached membership is unavailable, Plex remains the authority at submission time.
    private func loadCachedPlaylistMembership() async {
        let actionService = PlaylistActionService()
        var containingSelection = Set<String>()

        for playlist in playlists {
            do {
                guard let cachedPlaylist = try await deps.playlistRepository.fetchPlaylist(
                    ratingKey: playlist.id,
                    sourceCompositeKey: playlist.sourceCompositeKey
                ) else {
                    continue
                }

                let compatibleTracks = nowPlayingVM.tracks(
                    tracks,
                    compatibleWithServerSourceKey: playlist.sourceCompositeKey
                )
                let existingTracks = cachedPlaylist.playlistItemsArray.map { PlaylistItem(from: $0).track }
                if !compatibleTracks.isEmpty,
                   actionService.tracks(compatibleTracks, excluding: existingTracks).isEmpty {
                    containingSelection.insert(playlist.sourceScopedID)
                }
            } catch {
                continue
            }
        }

        playlistsContainingSelection = containingSelection
    }

    private func playlistContainsSelection(_ playlist: Playlist) -> Bool {
        playlistsContainingSelection.contains(playlist.sourceScopedID)
    }

    private func addToPlaylist(_ playlist: Playlist) {
        if createsPlaylistAcrossSources {
            Task { await addAcrossSources(toNamedPlaylist: playlist) }
            return
        }

        let compatibleTracks = nowPlayingVM.tracks(tracks, compatibleWithServerSourceKey: playlist.sourceCompositeKey)
        guard !compatibleTracks.isEmpty else {
            deps.toastCenter.show(
                ToastPayload(
                    style: .warning,
                    iconSystemName: "exclamationmark.triangle.fill",
                    title: "Couldn’t add songs",
                    message: PlaylistMutationError.emptySelection.localizedDescription,
                    dedupeKey: "playlist-empty-selection"
                )
            )
            return
        }
        Task {
            do {
                let existingTracks = try await deps.playlistRepository.fetchPlaylist(
                    ratingKey: playlist.id,
                    sourceCompositeKey: playlist.sourceCompositeKey
                )?.playlistItemsArray.map { PlaylistItem(from: $0).track } ?? []
                let tracksToAdd = PlaylistActionService().tracks(compatibleTracks, excluding: existingTracks)
                guard !tracksToAdd.isEmpty else {
                    dismiss()
                    deps.toastCenter.show(
                        ToastPayload(
                            style: .warning,
                            iconSystemName: "exclamationmark.triangle.fill",
                            title: "Already in \(playlist.title)",
                            message: "These songs are already in this playlist.",
                            dedupeKey: "playlist-add-duplicate-\(playlist.id)"
                        )
                    )
                    return
                }

                dismiss()
                _ = try await nowPlayingVM.addTracksOptimistically(tracksToAdd, to: playlist)
            } catch {
                deps.toastCenter.show(
                    ToastPayload(
                        style: .error,
                        iconSystemName: "xmark.octagon.fill",
                        title: "Couldn’t add to playlist",
                        message: error.localizedDescription,
                        action: ToastAction(title: "Retry") {
                            addToPlaylist(playlist)
                        },
                        isPersistent: true,
                        dedupeKey: "playlist-add-error-\(playlist.id)"
                    )
                )
            }
        }
    }

    private func addAcrossSources(toNamedPlaylist selectedPlaylist: Playlist) async {
        guard !isSubmitting, !nowPlayingVM.isPlaylistMutationInProgress else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        let actionService = PlaylistActionService()
        var changedSourceCount = 0
        var failedSourceCount = 0

        for sourceKey in playlistCreationSourceKeys {
            let compatibleTracks = nowPlayingVM.tracks(tracks, compatibleWithServerSourceKey: sourceKey)
            guard !compatibleTracks.isEmpty else { continue }

            do {
                let targetPlaylist: Playlist?
                if actionService.playlist(
                    named: selectedPlaylist.title,
                    forServerSourceKey: sourceKey,
                    in: [selectedPlaylist]
                ) != nil {
                    targetPlaylist = selectedPlaylist
                } else {
                    let sourcePlaylists = try await nowPlayingVM.loadPlaylists(forServerSourceKey: sourceKey)
                    targetPlaylist = actionService.playlist(
                        named: selectedPlaylist.title,
                        forServerSourceKey: sourceKey,
                        in: sourcePlaylists
                    )
                }

                if let targetPlaylist {
                    let existingTracks = try await deps.playlistRepository.fetchPlaylist(
                        ratingKey: targetPlaylist.id,
                        sourceCompositeKey: targetPlaylist.sourceCompositeKey
                    )?.playlistItemsArray.map { PlaylistItem(from: $0).track } ?? []
                    let tracksToAdd = actionService.tracks(compatibleTracks, excluding: existingTracks)
                    guard !tracksToAdd.isEmpty else { continue }
                    _ = try await nowPlayingVM.addTracksOptimistically(tracksToAdd, to: targetPlaylist)
                } else {
                    _ = try await nowPlayingVM.createPlaylist(
                        title: selectedPlaylist.title,
                        tracks: compatibleTracks,
                        serverSourceKey: sourceKey
                    )
                }
                changedSourceCount += 1
            } catch {
                failedSourceCount += 1
                EnsembleLogger.debug("Playlist update failed for \(sourceKey): \(error.localizedDescription)")
            }
        }

        if failedSourceCount > 0 {
            deps.toastCenter.show(
                ToastPayload(
                    style: changedSourceCount > 0 ? .warning : .error,
                    iconSystemName: "xmark.octagon.fill",
                    title: changedSourceCount > 0
                        ? "Added to \(changedSourceCount) of \(changedSourceCount + failedSourceCount) playlists"
                        : "Couldn’t add to playlist",
                    message: changedSourceCount > 0 ? "Try again for the rest." : "Try again.",
                    isPersistent: true,
                    dedupeKey: "playlist-add-all-\(selectedPlaylist.title.lowercased())"
                )
            )
        } else if changedSourceCount == 0 {
            deps.toastCenter.show(
                ToastPayload(
                    style: .warning,
                    iconSystemName: "exclamationmark.triangle.fill",
                    title: "Already in \(selectedPlaylist.title)",
                    message: "These songs are already in this playlist.",
                    dedupeKey: "playlist-add-all-duplicate-\(selectedPlaylist.title.lowercased())"
                )
            )
        }
        dismiss()
    }

    private func createPlaylist(named name: String) async {
        let sourceKeys = playlistCreationSourceKeys
        guard !sourceKeys.isEmpty else {
            deps.toastCenter.show(
                ToastPayload(
                    style: .warning,
                    iconSystemName: "exclamationmark.triangle.fill",
                    title: "Couldn’t create playlist",
                    message: PlaylistMutationError.emptySelection.localizedDescription,
                    dedupeKey: "playlist-create-empty-selection"
                )
            )
            return
        }
        guard !isSubmitting, !nowPlayingVM.isPlaylistMutationInProgress else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        do {
            if createsPlaylistAcrossSources {
                _ = try await nowPlayingVM.createPlaylists(
                    title: name,
                    tracks: tracks,
                    serverSourceKeys: sourceKeys
                )
            } else if let sourceKey = sourceKeys.first {
                let compatibleTracks = nowPlayingVM.tracks(
                    tracks,
                    compatibleWithServerSourceKey: sourceKey
                )
                _ = try await nowPlayingVM.createPlaylist(
                    title: name,
                    tracks: compatibleTracks,
                    serverSourceKey: sourceKey
                )
            }
            dismiss()
        } catch {
            deps.toastCenter.show(
                ToastPayload(
                    style: .error,
                    iconSystemName: "xmark.octagon.fill",
                    title: "Couldn’t create playlist",
                    message: error.localizedDescription,
                    action: ToastAction(title: "Retry") {
                        Task { await createPlaylist(named: name) }
                    },
                    isPersistent: true,
                    dedupeKey: "playlist-create-error-\(name.lowercased())"
                )
            )
        }
    }
}

/// A create row's label, with "Offline" under it while it is disabled for that.
struct CreateRowLabel: View {
    let title: String
    let systemImage: String
    let isOffline: Bool

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.cardTextGap) {
                Text(title)
                if isOffline {
                    Text("Offline")
                        .font(EnsembleDesign.Typography.rowSecondary)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                }
            }
        } icon: {
            Image(systemName: systemImage)
        }
    }
}

private struct PlaylistPickerRowLabel<Artwork: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let artwork: Artwork
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            artwork
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.cardTextGap) {
                Text(title)
                    .foregroundStyle(isEnabled ? EnsembleDesign.Color.primaryText : EnsembleDesign.Color.secondaryText)
                Text(detail)
                    .font(EnsembleDesign.Typography.rowSecondary)
                    .foregroundStyle(EnsembleDesign.Color.secondaryText)
            }
            Spacer()
        }
    }
}

#if os(macOS)
private struct MacSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.sendsWholeSearchString = false
        field.sendsSearchStringImmediately = true
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSSearchField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? field.fittingSize.width, height: field.fittingSize.height)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}
#endif
