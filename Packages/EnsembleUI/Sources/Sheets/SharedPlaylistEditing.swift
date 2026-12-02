import EnsembleCore
import SwiftUI

/// Rename and Delete for Shared Playlists, shared by the list, the sidebar and the page. A target is taken when the
/// user chooses the action, so it carries the generation the screen was showing then; the alert confirms that edit
/// and no other. Whether iCloud really made the change is the service's answer, shown as a toast.
private struct SharedPlaylistEditing: ViewModifier {
    @Binding var renaming: CloudPlaylistService.EditTarget?
    @Binding var deleting: CloudPlaylistService.EditTarget?
    let onDeleted: () -> Void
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
                Text("This will permanently delete \"\(target.title)\" from iCloud on all your devices.")
            }
    }

    private func isPresented(_ binding: Binding<CloudPlaylistService.EditTarget?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }

    private func rename(_ target: CloudPlaylistService.EditTarget) {
        let title = newTitle
        Task {
            _ = await deps.mutationCoordinator.renameCloudPlaylist(
                zone: target.zone, to: title, service: deps.cloudPlaylistService, generation: target.generation
            )
        }
    }

    private func delete(_ target: CloudPlaylistService.EditTarget) {
        Task {
            let deleted = await deps.mutationCoordinator.deleteCloudPlaylist(
                zone: target.zone, title: target.title, service: deps.cloudPlaylistService, generation: target.generation
            )
            if deleted { onDeleted() }
        }
    }
}

extension View {
    func sharedPlaylistEditing(
        renaming: Binding<CloudPlaylistService.EditTarget?>,
        deleting: Binding<CloudPlaylistService.EditTarget?>,
        onDeleted: @escaping () -> Void = {}
    ) -> some View {
        modifier(SharedPlaylistEditing(renaming: renaming, deleting: deleting, onDeleted: onDeleted))
    }
}

/// Rename and Delete for a Shared Playlist's row menu. Off, with the reason as a hint, while edits are.
struct SharedPlaylistEditButtons: View {
    let playlistID: UUID
    @Binding var renaming: CloudPlaylistService.EditTarget?
    @Binding var deleting: CloudPlaylistService.EditTarget?
    @Environment(DependencyContainer.self) private var deps

    var body: some View {
        let service = deps.cloudPlaylistService
        let target = service.editTarget(id: playlistID)
        let reason = service.editBlockedReason()
        Button {
            renaming = service.editTarget(id: playlistID)
        } label: {
            MediaActionLabel(kind: .rename)
        }
        .disabled(target == nil)
        .accessibilityHint(reason ?? "")
        Button(role: .destructive) {
            deleting = service.editTarget(id: playlistID)
        } label: {
            MediaActionLabel(kind: .deletePlaylist)
        }
        .disabled(target == nil)
        .accessibilityHint(reason ?? "")
    }
}
