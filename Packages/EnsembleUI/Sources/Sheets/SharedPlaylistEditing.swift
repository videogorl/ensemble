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
                        _ = await deps.mutationCoordinator.leaveCloudPlaylist(
                            id: target.id, title: target.title, service: deps.cloudPlaylistService, generation: target.generation
                        )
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
            _ = await deps.mutationCoordinator.deleteCloudPlaylist(
                id: target.id, title: target.title, service: deps.cloudPlaylistService, generation: target.generation
            )
        }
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

/// The same ownership and access rules apply to the library, sidebar, card, and detail menus.
struct SharedPlaylistEditButtons: View {
    let target: SharedPlaylistActionTarget
    var identifierPrefix = "cloudPlaylist.menu"
    @Binding var renaming: SharedPlaylistActionTarget?
    @Binding var deleting: SharedPlaylistActionTarget?
    @Binding var leaving: SharedPlaylistActionTarget?
    @Environment(DependencyContainer.self) private var deps

    var body: some View {
        if target.summary.access != .view {
            Button {
                renaming = target
            } label: {
                MediaActionLabel(kind: .rename)
            }
            .disabled(target.editBlockedReason != nil)
            .accessibilityIdentifier("\(identifierPrefix).rename")
            .accessibilityHint(target.editBlockedReason ?? "")
        }

        if target.id.isOwned {
            #if os(iOS) || os(macOS)
            Button {
                ShareSheetPresenter.prepareCloudPlaylistShare(
                    target: target, service: deps.cloudPlaylistService, toasts: deps.toastCenter
                )
            } label: {
                Label("Share Playlist…", systemImage: "square.and.arrow.up")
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
        } else {
            #if os(iOS) || os(macOS)
            Button(role: .destructive) {
                leaving = target
            } label: {
                Label("Leave…", systemImage: "rectangle.portrait.and.arrow.right")
            }
            .disabled(target.leaveBlockedReason != nil)
            .accessibilityIdentifier("\(identifierPrefix).leave")
            .accessibilityHint(target.leaveBlockedReason ?? "")
            #endif
        }
    }
}
