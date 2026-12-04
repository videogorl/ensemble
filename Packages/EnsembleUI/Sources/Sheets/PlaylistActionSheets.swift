import EnsembleCloud
import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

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
    @State private var pendingMissingPlaylist: DisplayPlaylist?
    /// The Shared Playlists and generation shown when the sheet opened. An add or create goes out under that
    /// generation, so it is refused if the account changed meanwhile.
    @State private var sharedSnapshot: (generation: Int?, playlists: [Playlist])?
    private var settingsManager: SettingsManager { deps.settingsManager }
    @State private var playlistsContainingSelection = Set<String>()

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
            .alert("Create missing playlist?", isPresented: Binding(
                get: { pendingMissingPlaylist != nil },
                set: { if !$0 { pendingMissingPlaylist = nil } }
            ), presenting: pendingMissingPlaylist) { playlist in
                Button("Create and Add") { submit(playlist) }
                Button("Cancel", role: .cancel) {}
            } message: { playlist in
                Text("Create \"\(playlist.title)\" on \(missingSourceNames(for: playlist)) and add the compatible selected tracks?")
            }
            .overlay {
                if isSubmitting {
                    ZStack {
                        EnsembleDesign.Color.modalProgressScrim
                            .ignoresSafeArea()
                        ProgressView("Updating playlist...")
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
                macOSSearchField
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

    private var macOSSearchField: some View {
        HStack(spacing: EnsembleDesign.Spacing.sm) {
            Image(systemName: EnsembleDesign.Icon.search)
                .foregroundColor(EnsembleDesign.Color.secondaryText)

            TextField("Find or create playlist", text: $searchText)
                .textFieldStyle(.plain)
        }
        .padding(.horizontal, EnsembleDesign.Spacing.md)
        .padding(.vertical, EnsembleDesign.Spacing.sm)
        .background(
            Capsule()
                .fill(EnsembleDesign.Material.Role.sheet.fallbackBackgroundColor)
        )
        .overlay(
            Capsule()
                .stroke(EnsembleDesign.Color.divider.opacity(0.7), lineWidth: 1)
        )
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
                    Picker("Add from", selection: $inferredServerSourceKey) {
                        ForEach(compatibleServerOptions) { source in
                            Text(source.name).tag(Optional(source.id))
                        }
                    }
                }
            }
            Section("Playlists") {
                if isLoading {
                    ProgressView("Loading playlists...")
                } else if compatibleTrackCountForSelectedServer == 0 && sharedPlaylists.isEmpty {
                    Text("No compatible tracks are available for playlist updates.")
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                } else if filteredPlaylists.isEmpty {
                    Text("No playlists found.")
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                } else {
                    ForEach(filteredPlaylists) { playlist in
                        playlistRow(for: playlist)
                    }
                }
            }

            if canCreateShared && !newPlaylistName.isEmpty {
                Section {
                    Button {
                        Task { await createSharedPlaylist(named: newPlaylistName) }
                    } label: {
                        Label("Add new Shared Playlist: \"\(newPlaylistName)\"", systemImage: EnsembleDesign.Icon.sharedPlaylist)
                    }
                    .disabled(isSubmitting)
                    .accessibilityIdentifier("playlistPicker.createShared")
                }
            }

            if shouldShowCreateAction {
                Section {
                    Button {
                        Task { await createPlaylist(named: newPlaylistName) }
                    } label: {
                        Label("Add new playlist: \"\(newPlaylistName)\"", systemImage: EnsembleDesign.Icon.addCircleOutline)
                    }
                    .disabled(
                        isSubmitting ||
                        playlistCreationSourceKeys.isEmpty
                    )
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
        let reason = deps.cloudPlaylistService.editBlockedReason(forPlaylist: id)
        return Button {
            Task { await addToSharedPlaylist(playlist.primaryPlaylist, id: id) }
        } label: {
            HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
                Image(systemName: EnsembleDesign.Icon.sharedPlaylist)
                    .accessibilityLabel("Shared Playlist")
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.cardTextGap) {
                    Text(playlist.title)
                    Text(reason ?? "\(playlist.trackCount) songs")
                        .font(EnsembleDesign.Typography.rowSecondary)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                }
                Spacer()
            }
        }
        .disabled(isSubmitting || reason != nil || sharedGeneration == nil)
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
            HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
                ArtworkView(playlist: playlist.primaryPlaylist, size: .tiny,
                            cornerRadius: ArtworkCornerRadius.square(for: .tiny))
                VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.cardTextGap) {
                    Text(playlist.title)
                    Text(availability?.reason ?? (alreadyAdded ? "Already added" :
                        requiresCreation ? "Create on \(missingSourceNames(for: playlist))…" :
                        "\(playlist.trackCount) songs" + (playlist.isMerged ? " · \(playlist.playlists.count) sources" : "")))
                        .font(EnsembleDesign.Typography.rowSecondary)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                }
                Spacer()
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
        return query.isEmpty ? grouped : grouped.filter { $0.title.localizedCaseInsensitiveContains(query) }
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

    private func addToSharedPlaylist(_ playlist: Playlist, id: CloudPlaylistID) async {
        guard let generation = sharedGeneration, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        let added = await deps.mutationCoordinator.addToCloudPlaylist(
            items: sharedSongs, id: id, title: playlist.title,
            service: deps.cloudPlaylistService, generation: generation
        )
        if added { dismiss() }
    }

    private func createSharedPlaylist(named name: String) async {
        guard let generation = sharedGeneration, canCreateShared, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        let created = await deps.mutationCoordinator.createCloudPlaylist(
            title: name, items: sharedSongs, service: deps.cloudPlaylistService, generation: generation
        )
        if created != nil { dismiss() }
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
            let filters = FilterPersistence.load(for: "Playlists")
            let sortOption = PlaylistSortOption(rawValue: filters.sortBy) ?? .title
            playlists = try await nowPlayingVM.loadPlaylists()
                .filter { !$0.isSmart }
            playlists = PlaylistViewModel.sortPlaylists(
                playlists,
                by: sortOption,
                ascending: filters.sortDirection == .ascending
            )
            if !createsPlaylistAcrossSources {
                await loadCachedPlaylistMembership()
            }
        } catch {
            deps.toastCenter.show(
                ToastPayload(
                    style: .error,
                    iconSystemName: "wifi.exclamationmark",
                    title: "Unable to load playlists",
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
                    title: "Playlist update skipped",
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
                            message: "Selected tracks are already in this playlist.",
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
                        title: "Could not add to playlist",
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
                    title: "Updated on \(changedSourceCount) sources",
                    message: "\(failedSourceCount) sources could not be updated.",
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
                    message: "Queue tracks are already in every matching playlist.",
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
                    title: "Playlist creation skipped",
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
                    title: "Could not create playlist",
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
