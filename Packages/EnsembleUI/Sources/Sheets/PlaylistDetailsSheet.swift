import EnsembleCloud
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

#if os(iOS) || os(macOS)
import ImagePlayground
import PhotosUI
#endif

enum PlaylistDetailsTarget: Identifiable {
    case source(Playlist)
    case shared(SharedPlaylistActionTarget)

    var id: String {
        switch self {
        case .source(let playlist): playlist.sourceScopedID
        case .shared(let target): target.id.playlistRowID
        }
    }
}

struct PlaylistDetailsSheet: View {
    let capabilities: PlaylistDetailsCapabilities
    let hasCustomCover: Bool
    let artwork: AnyView
    let onSave: (PlaylistDetailsEdit) -> Void

    @State private var name: String
    @State private var summary: String
    @State private var cover: PlaylistDetailsEdit.Cover = .keep
    @State private var isPreparingCover = false
    #if os(iOS) || os(macOS)
    @State private var photo: PhotosPickerItem?
    #endif
    @Environment(\.dismiss) private var dismiss

    init(
        title: String, summary: String, capabilities: PlaylistDetailsCapabilities, hasCustomCover: Bool,
        artwork: AnyView, onSave: @escaping (PlaylistDetailsEdit) -> Void
    ) {
        _name = State(initialValue: title)
        _summary = State(initialValue: summary)
        self.capabilities = capabilities
        self.hasCustomCover = hasCustomCover
        self.artwork = artwork
        self.onSave = onSave
    }

    var body: some View {
        Form {
            #if os(iOS) || os(macOS)
            if capabilities.canEditCover {
                coverSection
            }
            #endif
            Section("Name") {
                TextField("Playlist name", text: $name)
                    .accessibilityIdentifier("playlistDetails.name")
            }
            if capabilities.canEditSummary {
                Section("Description") {
                    TextField("Description", text: $summary, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("playlistDetails.description")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Edit Details")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    onSave(PlaylistDetailsEdit(title: name, summary: summary, cover: cover))
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isPreparingCover)
                .accessibilityIdentifier("playlistDetails.save")
            }
        }
    }

    #if os(iOS) || os(macOS)
    private var coverSection: some View {
        Section("Cover") {
            HStack {
                Spacer()
                coverPreview
                    .frame(width: 160, height: 160)
                    .clipShape(
                        RoundedRectangle(cornerRadius: ArtworkCornerRadius.square(for: .medium), style: .continuous)
                    )
                    .overlay { if isPreparingCover { ProgressView() } }
                Spacer()
            }
            PhotosPicker(selection: $photo, matching: .images) {
                Label("Choose Photo", systemImage: "photo.on.rectangle")
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                prepareCover { try await item.loadTransferable(type: Data.self) }
            }
            if #available(iOS 18.1, macOS 15.1, *) {
                ImagePlaygroundCoverButton(concept: name) { url in
                    prepareCover { try Data(contentsOf: url) }
                }
            }
            if hasCustomCover || cover != .keep {
                Button("Use Generated Cover", role: .destructive) {
                    cover = hasCustomCover ? .remove : .keep
                }
                .disabled(cover == .remove)
            }
        }
    }

    @ViewBuilder
    private var coverPreview: some View {
        switch cover {
        case .set(let data):
            ResolvedArtworkImageView(image: PlatformImage(data: data))
        case .remove:
            ResolvedArtworkImageView(image: nil, placeholderSystemName: EnsembleDesign.Icon.sharedPlaylist)
        case .keep:
            artwork
        }
    }

    private func prepareCover(_ load: @escaping @Sendable () async throws -> Data?) {
        isPreparingCover = true
        Task {
            let data = try? await load()
            let jpeg = await Task.detached {
                data.flatMap { PlaylistCoverImage.jpeg(from: $0, maxPixelSize: 1024) }
            }.value
            if let jpeg { cover = .set(jpeg) }
            isPreparingCover = false
        }
    }
    #endif
}

#if os(iOS) || os(macOS)
@available(iOS 18.1, macOS 15.1, *)
private struct ImagePlaygroundCoverButton: View {
    let concept: String
    let onImage: (URL) -> Void
    @State private var isPresented = false
    @Environment(\.supportsImagePlayground) private var supportsImagePlayground

    var body: some View {
        if supportsImagePlayground {
            Button {
                isPresented = true
            } label: {
                Label("Create with Image Playground", systemImage: "sparkles")
            }
            .imagePlaygroundSheet(isPresented: $isPresented, concepts: concept.isEmpty ? [] : [.text(concept)]) {
                url in
                onImage(url)
            }
        }
    }
}
#endif

private struct PlaylistDetailsEditing: ViewModifier {
    @Binding var target: PlaylistDetailsTarget?
    let renameSource: (Playlist, String) -> Void
    @Environment(DependencyContainer.self) private var deps

    func body(content: Content) -> some View {
        content.sheet(item: $target) { target in
            sheet(for: target).nativeSheetNavigationContainer()
        }
    }

    @ViewBuilder
    private func sheet(for target: PlaylistDetailsTarget) -> some View {
        switch target {
        case .source(let playlist):
            PlaylistDetailsSheet(
                title: playlist.title, summary: playlist.summary ?? "", capabilities: playlist.detailsCapabilities,
                hasCustomCover: playlist.hasCustomCover,
                artwork: AnyView(PlaylistArtwork(playlist: playlist, size: .medium, isResponsive: true))
            ) { save(playlist, $0) }
        case .shared(let shared):
            PlaylistDetailsSheet(
                title: shared.title, summary: shared.summary.summary ?? "", capabilities: .all,
                hasCustomCover: shared.summary.coverURL != nil,
                artwork: AnyView(SharedPlaylistArtwork(id: shared.id, size: .medium, isResponsive: true))
            ) { edit in
                Task {
                    _ = await deps.mutationCoordinator.editCloudPlaylistDetails(
                        id: shared.id, edit, service: deps.cloudPlaylistService, generation: shared.generation
                    )
                }
            }
        }
    }

    private func save(_ playlist: Playlist, _ edit: PlaylistDetailsEdit) {
        let title = edit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = edit.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let capabilities = playlist.detailsCapabilities
        let summaryChange = capabilities.canEditSummary && summary != (playlist.summary ?? "") ? summary : nil
        let cover = capabilities.canEditCover ? edit.cover : .keep
        let renames = !title.isEmpty && title != playlist.title
        Task {
            if summaryChange != nil || cover != .keep {
                let pending = ToastPayload(
                    style: .info, iconSystemName: "pencil", title: "Saving \(playlist.title)…", isPersistent: true,
                    dedupeKey: "playlist-details-\(playlist.sourceScopedID)", showsActivityIndicator: true
                )
                deps.toastCenter.show(pending)
                do {
                    try await deps.mutationCoordinator.editPlaylistDetails(
                        playlist, summary: summaryChange, cover: cover)
                    deps.toastCenter.dismiss(id: pending.id)
                    if !renames {
                        deps.toastCenter.show(
                            ToastPayload(
                                style: .success, iconSystemName: "checkmark.circle.fill",
                                title: "Saved \(playlist.title)",
                                dedupeKey: "playlist-details-\(playlist.sourceScopedID)"
                            ))
                    }
                } catch {
                    deps.toastCenter.dismiss(id: pending.id)
                    deps.toastCenter.show(
                        ToastPayload(
                            style: .error, iconSystemName: "xmark.octagon.fill",
                            title: "Could not save \(playlist.title)",
                            message: error.localizedDescription,
                            dedupeKey: "playlist-details-\(playlist.sourceScopedID)"
                        ))
                    return
                }
            }
            if renames { renameSource(playlist, title) }
        }
    }
}

extension Playlist {
    var hasCustomCover: Bool {
        sourceType == .plex && compositePath?.hasPrefix("/library/metadata/") == true
    }
}

extension View {
    func playlistDetailsEditing(
        _ target: Binding<PlaylistDetailsTarget?>, renameSource: @escaping (Playlist, String) -> Void = { _, _ in }
    ) -> some View {
        modifier(PlaylistDetailsEditing(target: target, renameSource: renameSource))
    }
}
