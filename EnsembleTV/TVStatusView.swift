import EnsembleCore
import EnsembleUI
import SwiftUI
import TVServices

/// Minimal first screen: proves the shared stack runs on tvOS. Real UI replaces it in the browse steps.
struct TVStatusView: View {
    let container: DependencyContainer

    @State private var status = TVStatus()
    @State private var isSigningIn = false
    @State private var sync: SyncCoordinator.Snapshot

    init(container: DependencyContainer) {
        self.container = container
        _sync = State(initialValue: container.syncCoordinator.snapshot)
    }
    @State private var playback = PlaybackSnapshot()
    @State private var elapsed: TimeInterval = 0
    @State private var isStarting = false
    @State private var counts = LibraryCounts()
    @State private var path: [TVRoute] = []
    private var isShowingNowPlaying: Bool { !path.isEmpty }
    private enum TVRoute: Hashable { case nowPlaying }
    @AppStorage(TVAmbientDelay.key) private var ambientSeconds = TVAmbientDelay.defaultSeconds

    var body: some View {
        NavigationStack(path: $path) { content }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 80) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Ensemble")
                    .font(.largeTitle.bold())
                row("Version", status.version)
                row("Data directory", status.dataDirectory)
                row("Plex account", status.plexSignedIn ? "Signed in" : "Not signed in")
                row("Sync", syncSummary)
                row("Library", counts.summary)
                row("Profile storage", status.profileHint)
                Button("Open Now Playing") { path = [.nowPlaying] }
                    .accessibilityIdentifier("tv.status.nowPlaying")
                Picker("Ambient Mode After", selection: $ambientSeconds) {
                    ForEach(TVAmbientDelay.options, id: \.seconds) { Text($0.title).tag($0.seconds) }
                }
                .accessibilityIdentifier("tv.status.ambientDelay")
                if status.plexSignedIn {
                    Button("Sync Library") { Task { await container.syncCoordinator.syncAll() } }
                        .disabled(sync.isSyncing)
                        .accessibilityIdentifier("tv.status.sync")
                    Button("Sign Out of Plex") { signOut() }
                        .accessibilityIdentifier("tv.status.signOut")
                } else {
                    Button("Sign In to Plex") { isSigningIn = true }
                        .accessibilityIdentifier("tv.status.signIn")
                }
            }
            .focusSection()
            if status.plexSignedIn && counts.tracks > 0 {
                // Full height so the focus engine can move across from the left column.
                playbackControls
                    .frame(maxHeight: .infinity, alignment: .top)
                    .focusSection()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(60)
        .background(alignment: .bottom) {
            // Now Playing draws its own backdrop; two Metal surfaces at once would double the GPU cost.
            if !isShowingNowPlaying {
                AuroraVisualizationView(
                    playbackService: container.playbackService,
                    consumer: .tvNowPlaying,
                    accentColor: container.settingsManager.accentColor.color
                )
                .accessibilityHidden(true)
            }
        }
                .navigationDestination(for: TVRoute.self) { _ in
            TVNowPlayingView(viewModel: TVRoot.nowPlaying) { path = [] }
        }
        .task { status = await TVStatus.load(from: container) }
        #if DEBUG
        .task {
            // The status screen reappears after a pop, which restarts this task; run the options once.
            guard !TVAutomation.didRun else { return }
            TVAutomation.didRun = true
            await TVRoot.startUpTask?.value
            if TVAutomation.seedsQueue { await container.playbackService.play(tracks: TVAutomation.seededTracks(), startingAt: 0) }
            if TVAutomation.opensNowPlaying { path = [.nowPlaying] }
        }
        #endif
        // Counts follow sync progress and catalog changes; no timer.
        .task {
            for await snapshot in container.syncCoordinator.snapshots() {
                sync = snapshot
                counts = await LibraryCounts.load(from: container)
            }
        }
        .task {
            for await _ in container.libraryChanges.events([.catalogChanged]) {
                counts = await LibraryCounts.load(from: container)
            }
        }
        .task {
            for await snapshot in container.playbackService.snapshots() { playback = snapshot }
        }
        .onReceive(container.playbackService.currentTimePublisher) { elapsed = $0 }
        .fullScreenCover(isPresented: $isSigningIn) {
            AddPlexAccountView(embedded: true, dependencies: container) {
                isSigningIn = false
                Task { status = await TVStatus.load(from: container) }
            }
            .environment(container)
            .background(Color.black.ignoresSafeArea())
        }
    }

    private var syncSummary: String {
        if let progress = sync.sourceStatuses.values.compactMap({ status -> Double? in
            if case let .syncing(progress) = status.syncStatus { return progress }
            return nil
        }).first {
            return "Syncing \(Int(progress * 100))%"
        }
        return sync.isSyncing ? "Syncing" : "Idle"
    }

    @ViewBuilder
    private var playbackControls: some View {
        let service = container.playbackService
        let isPlaying = playback.playbackState == .playing
        VStack(alignment: .leading, spacing: 12) {
            if let track = playback.currentTrack {
                Text(track.title).font(.title2.bold())
                    .accessibilityIdentifier("tv.player.title")
                Text(track.artistName ?? "").font(.title3).foregroundStyle(.secondary)
                    .accessibilityIdentifier("tv.player.artist")
                Text("\(playbackStateName) \(Self.clock(elapsed)) / \(Self.clock(service.duration))")
                    .font(.callout.monospacedDigit())
                    .accessibilityIdentifier("tv.player.time")
                Button(isPlaying ? "Pause" : "Play") {
                    if isPlaying { service.pause() } else { service.resume() }
                }
                .accessibilityIdentifier("tv.player.playPause")
            }
            Button("Play Something") { playSomething() }
                .disabled(isStarting)
                .accessibilityIdentifier("tv.player.playSomething")
        }
    }

    private var playbackStateName: String {
        switch playback.playbackState {
        case .playing: "Playing"
        case .paused: "Paused"
        case .loading, .buffering: "Loading"
        case .stopped: "Stopped"
        case .failed: "Failed"
        }
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// Starts a random album through the same queue API the iOS app uses.
    private func playSomething() {
        isStarting = true
        Task {
            defer { isStarting = false }
            let repository = container.libraryRepository
            guard let album = try? await repository.fetchAlbums().randomElement(),
                  let sourceKey = album.sourceCompositeKey,
                  let cdTracks = try? await repository.fetchTracks(forAlbum: album.ratingKey, sourceCompositeKey: sourceKey),
                  !cdTracks.isEmpty else {
                TVRoot.logger.error("Play Something found no playable album")
                return
            }
            let tracks = cdTracks.map { Track(from: $0) }
            TVRoot.logger.info("Play Something: \(tracks.count) tracks from a random album")
            await container.playbackService.play(tracks: tracks, startingAt: 0)
            path = [.nowPlaying]
        }
    }

    /// Same sequence as removing an account on iOS: remove it, then clean up each source, which
    /// cancels its in-flight sync and fences out later batches.
    private func signOut() {
        Task {
            container.playbackService.stop()
            var failed = false
            for account in container.accountManager.plexAccounts {
                let sources = account.servers.flatMap { server in
                    server.libraries.map {
                        MusicSourceIdentifier(type: .plex, accountId: account.id, serverId: server.id, libraryId: $0.key)
                    }
                }
                container.accountManager.removePlexAccount(id: account.id)
                container.syncCoordinator.refreshProviders()
                for source in sources where await !container.syncCoordinator.cleanupRemovedSource(source) {
                    failed = true
                }
                for server in account.servers {
                    await container.syncCoordinator.cleanupServerPlaylists(accountId: account.id, serverId: server.id)
                }
            }
            if failed { TVRoot.logger.error("Sign out: some local data could not be cleared") }
            status = await TVStatus.load(from: container)
            counts = await LibraryCounts.load(from: container)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title3).lineLimit(2).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tv.status.\(title)")
    }
}

struct TVStatus {
    var version = "–"
    var dataDirectory = "–"
    var plexSignedIn = false
    var profileHint = "–"

    @MainActor
    static func load(from container: DependencyContainer) async -> TVStatus {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"

        await container.accountManager.loadAccountsAsync()

        let storeURL = CoreDataStack.shared.persistentContainer.persistentStoreDescriptions.first?.url
        let initial = TVStatus(
            version: "\(short) (\(build))",
            dataDirectory: storeURL?.deletingLastPathComponent().path ?? "Unavailable",
            plexSignedIn: !container.accountManager.plexAccounts.isEmpty,
            profileHint: TVUserManager().shouldStorePreferencesForCurrentUser
                ? "Per-profile data is on" : "Per-profile data is off"
        )
        TVRoot.logger.info("Status screen: store directory \(initial.dataDirectory, privacy: .public), plex signed in \(initial.plexSignedIn)")
        return initial
    }
}

struct LibraryCounts {
    var tracks = 0
    var albums = 0
    var artists = 0

    var summary: String { "\(tracks) tracks, \(albums) albums, \(artists) artists" }

    static func load(from container: DependencyContainer) async -> LibraryCounts {
        let repository = container.libraryRepository
        return LibraryCounts(
            tracks: (try? await repository.countTracks(sourceCompositeKeys: nil)) ?? 0,
            albums: (try? await repository.countAlbums(sourceCompositeKeys: nil)) ?? 0,
            artists: (try? await repository.countArtists(sourceCompositeKeys: nil)) ?? 0
        )
    }
}
