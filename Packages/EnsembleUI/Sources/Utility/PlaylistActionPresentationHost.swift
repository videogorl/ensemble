import EnsembleCloud
import EnsembleCore
import SwiftUI

/// Request model for presenting the shared playlist picker from any media surface.
public struct PlaylistActionPresentationRequest: Identifiable {
    public let id = UUID()
    public let tracks: [Track]
    public let title: String
    public let createsPlaylistAcrossSources: Bool
    /// A Shared Playlist's saved songs, which another Shared Playlist copies as they are.
    public let sharedItems: [CloudPlaylistItem]?
    /// `Playlist.sourceScopedID`s of the playlist being copied, which is no target.
    public let excludedPlaylistIDs: Set<String>

    public init?(
        tracks: [Track],
        title: String = "Add to Playlist",
        createsPlaylistAcrossSources: Bool = false,
        sharedItems: [CloudPlaylistItem]? = nil,
        excludedPlaylistIDs: Set<String> = []
    ) {
        guard !tracks.isEmpty || sharedItems?.isEmpty == false else { return nil }
        self.tracks = tracks
        self.title = title
        self.createsPlaylistAcrossSources = createsPlaylistAcrossSources
        self.sharedItems = sharedItems
        self.excludedPlaylistIDs = excludedPlaylistIDs
    }
}

/// Shared presentation and quick-action helpers for add-to-playlist flows.
@MainActor
public enum PlaylistActionPresentationHost {
    public static func request(
        for tracks: [Track],
        title: String = "Add to Playlist",
        createsPlaylistAcrossSources: Bool = false
    ) -> PlaylistActionPresentationRequest? {
        PlaylistActionPresentationRequest(
            tracks: tracks,
            title: title,
            createsPlaylistAcrossSources: createsPlaylistAcrossSources
        )
    }

    /// Add to Playlist for a whole playlist: its songs, never itself as a target, and with playlist merging on,
    /// created across sources as Save Queue does. A Shared Playlist passes its saved `sharedItems` too.
    public static func request(
        copying playlists: [Playlist],
        tracks: [Track],
        sharedItems: [CloudPlaylistItem]? = nil,
        preferences: EnsembleMergingPreferences
    ) -> PlaylistActionPresentationRequest? {
        PlaylistActionPresentationRequest(
            tracks: tracks,
            createsPlaylistAcrossSources: preferences.isEnabled && preferences.mergePlaylists,
            sharedItems: sharedItems,
            excludedPlaylistIDs: Set(playlists.map(\.sourceScopedID))
        )
    }

    public static func recentPlaylistTitle(
        for tracks: [Track],
        nowPlayingVM: NowPlayingViewModel
    ) -> String? {
        guard let target = nowPlayingVM.lastPlaylistTarget(for: tracks) else { return nil }
        // A Shared Playlist takes any song.
        if target.cloudPlaylistID != nil { return target.title }
        return nowPlayingVM.compatibleTrackCount(
            tracks,
            forServerSourceKey: target.sourceCompositeKey
        ) > 0 ? target.title : nil
    }

    public static func recentPlaylistTitle(
        for tracks: [Track],
        target: Playlist?,
        nowPlayingVM: NowPlayingViewModel
    ) -> String? {
        guard let target else { return nil }
        if target.cloudPlaylistID != nil { return target.title }
        return nowPlayingVM.compatibleTrackCount(tracks, for: target) > 0 ? target.title : nil
    }

    public static func resolveRecentPlaylistTarget(
        for tracks: [Track],
        nowPlayingVM: NowPlayingViewModel
    ) async -> Playlist? {
        await nowPlayingVM.resolveLastPlaylistTarget(for: tracks)
    }

    public static func addToRecentPlaylist(
        _ tracks: [Track],
        nowPlayingVM: NowPlayingViewModel,
        toastCenter: ToastCenter
    ) {
        guard recentPlaylistTitle(for: tracks, nowPlayingVM: nowPlayingVM) != nil else { return }
        Task {
            guard let playlist = await nowPlayingVM.resolveLastPlaylistTarget(for: tracks) else { return }
            await add(tracks, to: playlist, nowPlayingVM: nowPlayingVM, toastCenter: toastCenter)
        }
    }

    public static func addToRecentPlaylist(
        _ tracks: [Track],
        target: Playlist?,
        nowPlayingVM: NowPlayingViewModel,
        toastCenter: ToastCenter
    ) {
        guard recentPlaylistTitle(for: tracks, target: target, nowPlayingVM: nowPlayingVM) != nil,
              let target else { return }
        Task { await add(tracks, to: target, nowPlayingVM: nowPlayingVM, toastCenter: toastCenter) }
    }

    private static func add(
        _ tracks: [Track],
        to playlist: Playlist,
        nowPlayingVM: NowPlayingViewModel,
        toastCenter: ToastCenter
    ) async {
        if playlist.cloudPlaylistID != nil {
            await nowPlayingVM.addToSharedPlaylist(tracks, playlist)
        } else {
            do {
                _ = try await nowPlayingVM.addTracks(tracks, to: playlist)
            } catch {
                toastCenter.show(
                    ToastPayload(
                        style: .error,
                        iconSystemName: "xmark.octagon.fill",
                        title: "Couldn’t add to playlist",
                        message: error.localizedDescription,
                        dedupeKey: "playlist-add-error-\(playlist.id)"
                    ))
            }
        }
    }
}

private struct PlaylistActionPresentationModifier: ViewModifier {
    let nowPlayingVM: NowPlayingViewModel
    @Binding var request: PlaylistActionPresentationRequest?

    func body(content: Content) -> some View {
        content
            .sheet(item: $request) { request in
                PlaylistPickerSheet(
                    nowPlayingVM: nowPlayingVM,
                    tracks: request.tracks,
                    title: request.title,
                    createsPlaylistAcrossSources: request.createsPlaylistAcrossSources,
                    sharedItems: request.sharedItems,
                    excludedPlaylistIDs: request.excludedPlaylistIDs
                )
            }
    }
}

private struct RecentPlaylistTargetObservationModifier: ViewModifier {
    let nowPlayingVM: NowPlayingViewModel
    let tracks: [Track]
    let isEnabled: Bool
    @Binding var target: Playlist?
    @State private var lastPlaylistTarget: LastPlaylistTarget?

    private var refreshKey: String {
        let trackIDs = tracks.map(\.playbackIdentity).joined(separator: "|")
        return "\(isEnabled):\(trackIDs)"
    }

    func body(content: Content) -> some View {
        content
            .task(id: refreshKey) {
                lastPlaylistTarget = nowPlayingVM.lastPlaylistTarget
                await refreshTarget()
            }
            // The whole target, so a rename of the same playlist also re-resolves it.
            .onChange(of: nowPlayingVM.lastPlaylistTarget) { _, target in
                guard target != lastPlaylistTarget else { return }
                lastPlaylistTarget = target
                Task { @MainActor in await refreshTarget() }
            }
    }

    @MainActor
    private func refreshTarget() async {
        guard isEnabled, !tracks.isEmpty else {
            target = nil
            return
        }
        target = await PlaylistActionPresentationHost.resolveRecentPlaylistTarget(
            for: tracks,
            nowPlayingVM: nowPlayingVM
        )
    }
}

public extension View {
    func playlistActionPresentation(
        request: Binding<PlaylistActionPresentationRequest?>,
        nowPlayingVM: NowPlayingViewModel
    ) -> some View {
        modifier(
            PlaylistActionPresentationModifier(
                nowPlayingVM: nowPlayingVM,
                request: request
            )
        )
    }

    func recentPlaylistTargetObservation(
        nowPlayingVM: NowPlayingViewModel,
        tracks: [Track],
        isEnabled: Bool = true,
        target: Binding<Playlist?>
    ) -> some View {
        modifier(
            RecentPlaylistTargetObservationModifier(
                nowPlayingVM: nowPlayingVM,
                tracks: tracks,
                isEnabled: isEnabled,
                target: target
            )
        )
    }
}
