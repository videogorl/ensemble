import EnsembleCore
import SwiftUI

/// Rename and Delete for Shared Playlists. The alert confirms the target captured by the action.
private struct SharedPlaylistEditing: ViewModifier {
    @Binding var renaming: CloudPlaylistService.EditTarget?
    @Binding var deleting: CloudPlaylistService.EditTarget?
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
            _ = await deps.mutationCoordinator.deleteCloudPlaylist(
                zone: target.zone, title: target.title, service: deps.cloudPlaylistService, generation: target.generation
            )
        }
    }
}

extension View {
    func sharedPlaylistEditing(
        renaming: Binding<CloudPlaylistService.EditTarget?>,
        deleting: Binding<CloudPlaylistService.EditTarget?>
    ) -> some View {
        modifier(SharedPlaylistEditing(renaming: renaming, deleting: deleting))
    }
}

/// Rename and Delete for a Shared Playlist's row menu, using the target captured with the row.
struct SharedPlaylistEditButtons: View {
    let target: CloudPlaylistService.EditTarget?
    let reason: String?
    @Binding var renaming: CloudPlaylistService.EditTarget?
    @Binding var deleting: CloudPlaylistService.EditTarget?

    var body: some View {
        Button {
            renaming = target
        } label: {
            MediaActionLabel(kind: .rename)
        }
        .disabled(target == nil)
        .accessibilityHint(reason ?? "")
        Button(role: .destructive) {
            deleting = target
        } label: {
            MediaActionLabel(kind: .deletePlaylist)
        }
        .disabled(target == nil)
        .accessibilityHint(reason ?? "")
    }
}
