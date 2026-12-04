import EnsembleCloud
import EnsembleCore
import SwiftUI

/// The access and account generation captured with a playlist's actions.
struct SharedPlaylistActionTarget: Equatable {
    let summary: CloudPlaylistSummary
    let generation: Int
    let editBlockedReason: String?
    let leaveBlockedReason: String?

    var id: CloudPlaylistID { summary.id }
    var title: String { summary.title ?? "Shared Playlist" }
    var canDelete: Bool { id.isOwned && editBlockedReason == nil }

    @MainActor
    init?(id: CloudPlaylistID, service: CloudPlaylistService) {
        guard let summary = service.playlists.first(where: { $0.id == id }), let generation = service.generation else {
            return nil
        }
        self.summary = summary
        self.generation = generation
        editBlockedReason = service.editBlockedReason(forPlaylist: id)
        leaveBlockedReason = service.editBlockedReason()
    }
}

extension CloudPlaylistSummary {
    var joinedStatusText: String? {
        guard !id.isOwned else { return nil }
        let count = "\(itemCount) \(itemCount == 1 ? "song" : "songs")"
        return ownerName.map { "From \($0) · \(count)" } ?? count
    }
}

/// Confirmation alerts use the target captured when the menu opened.
private struct SharedPlaylistEditing: ViewModifier {
    @Binding var renaming: SharedPlaylistActionTarget?
    @Binding var deleting: SharedPlaylistActionTarget?
    @Binding var leaving: SharedPlaylistActionTarget?
    @Environment(DependencyContainer.self) private var deps
    @State private var newTitle = ""

    func body(content: Content) -> some View {
        content
            .alert("Rename Playlist", isPresented: isPresented($renaming), presenting: renaming) { target in
                TextField("Playlist name", text: $newTitle)
                Button("Cancel", role: .cancel) {}
                Button("Save") { rename(target) }
                    .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: { _ in
                Text("Choose a new playlist name.")
            }
            .onChange(of: renaming) { _, target in newTitle = target?.title ?? "" }
            .alert("Delete Playlist?", isPresented: isPresented($deleting), presenting: deleting) { target in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { delete(target) }
            } message: { target in
                if target.summary.sharedWith > 0 {
                    Text("This will permanently delete “\(target.title)” from iCloud for you and everyone it’s shared with.")
                } else {
                    Text("This will permanently delete “\(target.title)” from iCloud on all your devices.")
                }
            }
            .alert(
                leaving.map { "Leave “\($0.title)”?" } ?? "Leave Playlist?",
                isPresented: isPresented($leaving), presenting: leaving
            ) { target in
                Button("Cancel", role: .cancel) {}
                Button("Leave", role: .destructive) {
                    Task {
                        let left = await deps.mutationCoordinator.leaveCloudPlaylist(
                            id: target.id, title: target.title, service: deps.cloudPlaylistService, generation: target.generation
                        )
                        if left { unpin(target) }
                    }
                }
                .accessibilityIdentifier("cloudPlaylist.leave.confirm")
            } message: { _ in
                Text("It will be removed from your devices.")
            }
    }

    private func isPresented(_ binding: Binding<SharedPlaylistActionTarget?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }

    private func rename(_ target: SharedPlaylistActionTarget) {
        let title = newTitle
        Task {
            _ = await deps.mutationCoordinator.renameCloudPlaylist(
                id: target.id, to: title, service: deps.cloudPlaylistService, generation: target.generation
            )
        }
    }

    private func delete(_ target: SharedPlaylistActionTarget) {
        Task {
            let deleted = await deps.mutationCoordinator.deleteCloudPlaylist(
                id: target.id, title: target.title, service: deps.cloudPlaylistService, generation: target.generation
            )
            if deleted { unpin(target) }
        }
    }

    /// Only this user's own Delete or Leave unpins. A refresh that no longer lists the playlist leaves the pin saved.
    private func unpin(_ target: SharedPlaylistActionTarget) {
        deps.pinManager.unpin(id: target.id.playlistRowID, sourceKey: "")
    }
}

extension View {
    func sharedPlaylistEditing(
        renaming: Binding<SharedPlaylistActionTarget?>,
        deleting: Binding<SharedPlaylistActionTarget?>,
        leaving: Binding<SharedPlaylistActionTarget?>
    ) -> some View {
        modifier(SharedPlaylistEditing(renaming: renaming, deleting: deleting, leaving: leaving))
    }
}

/// The same ownership and access rules apply to the library, sidebar, card, and detail menus. When edits are off,
/// the reason heads their section, and stays the disabled items' accessibility hint.
struct SharedPlaylistEditButtons: View {
    let target: SharedPlaylistActionTarget
    var identifierPrefix = "cloudPlaylist.menu"
    @Binding var renaming: SharedPlaylistActionTarget?
    @Binding var deleting: SharedPlaylistActionTarget?
    @Binding var leaving: SharedPlaylistActionTarget?
    @Environment(DependencyContainer.self) private var deps

    var body: some View {
        if target.id.isOwned {
            section(target.editBlockedReason) {
                renameButton
                #if os(iOS) || os(macOS)
                Button {
                    SharedPlaylistShareButton.share(target, deps: deps)
                } label: {
                    Label(
                        target.summary.isSharingActive ? "Manage Sharing…" : "Share Playlist…",
                        systemImage: "square.and.arrow.up"
                    )
                }
                .disabled(target.editBlockedReason != nil)
                .accessibilityIdentifier("\(identifierPrefix).share")
                .accessibilityHint(target.editBlockedReason ?? "")
                #endif

                Button(role: .destructive) {
                    deleting = target
                } label: {
                    MediaActionLabel(kind: .deletePlaylist)
                }
                .disabled(!target.canDelete)
                .accessibilityIdentifier("\(identifierPrefix).delete")
                .accessibilityHint(target.editBlockedReason ?? "")
            }
        } else {
            let canRename = target.summary.access != .view
            let leaveReason = target.leaveBlockedReason
            if canRename, target.editBlockedReason != leaveReason {
                section(target.editBlockedReason) { renameButton }
            }
            section(leaveReason) {
                if canRename, target.editBlockedReason == leaveReason { renameButton }
                #if os(iOS) || os(macOS)
                Button(role: .destructive) {
                    leaving = target
                } label: {
                    Label("Leave…", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .disabled(leaveReason != nil)
                .accessibilityIdentifier("\(identifierPrefix).leave")
                .accessibilityHint(leaveReason ?? "")
                #endif
            }
        }
    }

    private var renameButton: some View {
        Button {
            renaming = target
        } label: {
            MediaActionLabel(kind: .rename)
        }
        .disabled(target.editBlockedReason != nil)
        .accessibilityIdentifier("\(identifierPrefix).rename")
        .accessibilityHint(target.editBlockedReason ?? "")
    }

    @ViewBuilder
    private func section<Content: View>(_ reason: String?, @ViewBuilder content: () -> Content) -> some View {
        if let reason {
            Section(reason) { content() }
        } else {
            content()
        }
    }
}

#if os(iOS) || os(macOS)
/// The owner's toolbar button beside More on a Shared Playlist's page: the menu's Share action.
struct SharedPlaylistShareButton: View {
    let target: SharedPlaylistActionTarget
    @Environment(DependencyContainer.self) private var deps

    var body: some View {
        let isActive = target.summary.isSharingActive
        Button {
            Self.share(target, deps: deps)
        } label: {
            Image(systemName: isActive ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.plus")
        }
        .disabled(target.editBlockedReason != nil)
        .accessibilityLabel(isActive ? "Manage Sharing" : "Share Playlist")
        .accessibilityHint(target.editBlockedReason ?? "")
        .accessibilityIdentifier("cloudPlaylist.detail.shareButton")
    }

    static func share(_ target: SharedPlaylistActionTarget, deps: DependencyContainer) {
        ShareSheetPresenter.prepareCloudPlaylistShare(target: target, service: deps.cloudPlaylistService, toasts: deps.toastCenter)
    }
}
#endif

/// A Shared Playlist's row menu: the shared playback and Pin actions, then its edit actions and song count.
/// Its songs are chosen when an action runs, as the page would play them.
struct SharedPlaylistActionsMenu: View {
    let playlist: Playlist
    let nowPlayingVM: NowPlayingViewModel
    var identifierPrefix = "cloudPlaylist.menu"
    @Binding var renaming: SharedPlaylistActionTarget?
    @Binding var deleting: SharedPlaylistActionTarget?
    @Binding var leaving: SharedPlaylistActionTarget?
    /// Replaces the plain pin toggle, for a pinned row that must also leave its selection.
    var customPinAction: ((Bool) -> Void)? = nil
    var presentPlaylistPicker: ((PlaylistActionPresentationRequest) -> Void)? = nil
    @Environment(DependencyContainer.self) private var deps

    var body: some View {
        if let id = playlist.cloudPlaylistID {
            let isPinned = deps.pinManager.isPinned(id: playlist.id, sourceKey: "")
            SwiftUIMediaMenuRenderer(
                sections: MediaMenuCatalog.sections(
                    for: .playlist(isSmart: false),
                    context: .library,
                    availability: MediaMenuAvailability(canGetInfo: false, canShareEnsembleLink: false, canDownload: false)
                ),
                state: MediaMenuState(isPinned: isPinned),
                handlers: MediaMenuHandlers(
                    play: { withTracks(of: id) { nowPlayingVM.play(tracks: $0) } },
                    shuffle: { withTracks(of: id) { nowPlayingVM.shufflePlay(tracks: $0, context: .userInitiated) } },
                    playNext: { withTracks(of: id) { nowPlayingVM.playNext($0) } },
                    playLast: { withTracks(of: id) { nowPlayingVM.playLast($0) } },
                    addToPlaylist: presentPlaylistPicker.map { present in
                        {
                            Task {
                                await PlaylistActionPresentationHost.request(copyingShared: playlist, deps: deps).map(present)
                            }
                        }
                    },
                    pin: {
                        if let customPinAction {
                            customPinAction(isPinned)
                        } else {
                            deps.pinManager.togglePin(
                                id: playlist.id, sourceKey: "", type: .playlist, title: playlist.title, isPinned: isPinned
                            )
                        }
                    }
                )
            )
            if let target = SharedPlaylistActionTarget(id: id, service: deps.cloudPlaylistService) {
                SharedPlaylistEditButtons(
                    target: target, identifierPrefix: identifierPrefix,
                    renaming: $renaming, deleting: $deleting, leaving: $leaving
                )
                MediaMenuInfoSections.sharedPlaylist(target.summary)
            }
        }
    }

    private func withTracks(of id: CloudPlaylistID, perform action: @escaping ([Track]) -> Void) {
        Task {
            let tracks = await deps.cloudPlaylistResolverContext.playableTracks(
                of: id, service: deps.cloudPlaylistService, preferences: deps.settingsManager.mergingPreferences,
                libraryChanges: deps.libraryChanges
            )
            guard !tracks.isEmpty else { return deps.toastCenter.show(.unavailableSharedPlaylistPlayback) }
            action(tracks)
        }
    }
}

extension PlaylistActionPresentationHost {
    /// Add to Playlist for a Shared Playlist row: its saved songs and this device's copies of them. Nil, after a
    /// notice, when it has no songs here.
    public static func request(copyingShared playlist: Playlist, deps: DependencyContainer) async -> PlaylistActionPresentationRequest? {
        guard let id = playlist.cloudPlaylistID else { return nil }
        let preferences = deps.settingsManager.mergingPreferences
        let songs = await deps.cloudPlaylistResolverContext.songsForAdding(
            of: id, service: deps.cloudPlaylistService, preferences: preferences, libraryChanges: deps.libraryChanges
        )
        let request = request(copying: [playlist], tracks: songs.tracks, sharedItems: songs.items, preferences: preferences)
        if request == nil { deps.toastCenter.show(.unavailableSharedPlaylistPlayback) }
        return request
    }
}
