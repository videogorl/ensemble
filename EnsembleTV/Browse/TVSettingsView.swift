import EnsembleCore
import EnsembleUI
import SwiftUI
import TVServices

/// Settings: Plex sign-in and sign-out, Now Playing choices, and the status and diagnostics the headless
/// milestone showed on its first screen.
struct TVSettingsView: View {
    let container: DependencyContainer

    @State private var status = TVStatus()
    @State private var sync: SyncCoordinator.Snapshot
    @State private var counts = LibraryCounts()
    @State private var isSigningIn = false
    @State private var isConfirmingSignOut = false
    @State private var plexCleanupFailed = false
    @State private var plexRemovalFailed = false
    @State private var isConnectingAppleMusic = false
    @State private var isConfirmingAppleMusicRemoval = false
    @State private var appleMusicError: String?
    @State private var appleMusicCleanupFailed = false
    @AppStorage(TVAmbientDelay.key) private var ambientSeconds = TVAmbientDelay.defaultSeconds

    init(container: DependencyContainer) {
        self.container = container
        _sync = State(initialValue: container.syncCoordinator.snapshot)
    }

    private var settings: SettingsManager { container.settingsManager }

    var body: some View {
        HStack(spacing: 80) {
            VStack(spacing: 16) {
                Image(systemName: "music.note.tv").font(.system(size: 120)).foregroundStyle(.tint)
                Text("Ensemble").font(.largeTitle.bold())
                Text("Your Plex music, on the big screen.").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)

            List {
                Section("Plex") {
                    LabeledContent("Account", value: isSignedIn ? "Signed In" : "Not Signed In")
                        .accessibilityIdentifier("tv.status.account")
                    if isSignedIn {
                        Button("Sync Library") { Task { await container.syncCoordinator.syncAll() } }
                            .disabled(sync.isSyncing)
                            .accessibilityIdentifier("tv.status.sync")
                        Button("Sign Out of Plex", role: .destructive) { isConfirmingSignOut = true }
                            .accessibilityIdentifier("tv.status.signOut")
                    } else {
                        Button("Sign In on This TV") { isSigningIn = true }
                            .accessibilityIdentifier("tv.status.signIn")
                    }
                    if plexRemovalFailed {
                        Text("Couldn’t sign out of Plex. Try again.")
                            .font(.callout).foregroundStyle(.red)
                            .accessibilityIdentifier("tv.status.plexRemovalError")
                    }
                    if plexCleanupFailed {
                        Text("Plex signed out, but some synced data could not be cleared from this TV.")
                            .font(.callout).foregroundStyle(.red)
                            .accessibilityIdentifier("tv.status.plexCleanupError")
                    }
                }
                ForEach(container.accountManager.plexAccounts, id: \.id) { account in
                    TVAccountSources(accountId: account.id, container: container)
                }
                appleMusicSection
                Section("Appearance") {
                    Picker("Accent Color", selection: Binding(get: { settings.accentColor }, set: { settings.setAccentColor($0) })) {
                        ForEach(AppAccentColor.allCases) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    .accessibilityIdentifier("tv.status.accentColor")
                }
                Section("Now Playing") {
                    Picker("Visualizer", selection: Binding(get: { settings.tvVisualizerMode }, set: { settings.tvVisualizerMode = $0 })) {
                        ForEach(TVVisualizerMode.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("tv.status.visualizer")
                    Picker("Ambient Mode After", selection: $ambientSeconds) {
                        ForEach(TVAmbientDelay.options, id: \.seconds) { Text($0.title).tag($0.seconds) }
                    }
                    .accessibilityIdentifier("tv.status.ambientDelay")
                }
                Section("Status") {
                    row("Version", status.version)
                    row("Data directory", status.dataDirectory)
                    row("Sync", syncSummary)
                    row("Library", counts.summary)
                    row("Profile storage", status.profileHint)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 60)
        .task { status = await TVStatus.load(from: container) }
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
        .fullScreenCover(isPresented: $isSigningIn) {
            AddPlexAccountView(embedded: true, dependencies: container) {
                isSigningIn = false
                Task { status = await TVStatus.load(from: container) }
            }
            .environment(container)
            .background(Color.black.ignoresSafeArea())
        }
        .confirmationDialog("Sign out of Plex?", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { signOut() }
                .accessibilityIdentifier("tv.status.confirmSignOut")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your library is removed from this TV. Your music stays on your server.")
        }
        .confirmationDialog("Disconnect Apple Music?", isPresented: $isConfirmingAppleMusicRemoval, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { disconnectAppleMusic() }
                .accessibilityIdentifier("tv.appleMusic.confirmDisconnect")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Apple Music is removed from Ensemble and its synced library data is cleared from this TV.")
        }
    }

    @ViewBuilder
    private var appleMusicSection: some View {
        Section("Apple Music") {
            if container.accountManager.isAppleMusicEnabled {
                LabeledContent("Account", value: appleMusicStatus)
                    .accessibilityIdentifier("tv.appleMusic.status")
                if let message = appleMusicSyncError {
                    Text(message).font(.callout).foregroundStyle(.red)
                        .accessibilityIdentifier("tv.appleMusic.syncError")
                    Button("Try Again") { Task { await container.syncCoordinator.sync(source: .appleMusic) } }
                        .accessibilityIdentifier("tv.appleMusic.retrySync")
                }
                Button("Disconnect Apple Music", role: .destructive) { isConfirmingAppleMusicRemoval = true }
                    .accessibilityIdentifier("tv.appleMusic.disconnect")
            } else if appleMusicCleanupFailed {
                Text("Apple Music was disconnected, but its synced data could not be fully cleared.")
                    .font(.callout).foregroundStyle(.red)
                    .accessibilityIdentifier("tv.appleMusic.cleanupError")
                Button("Try Again") { clearAppleMusicData() }
                    .accessibilityIdentifier("tv.appleMusic.retryCleanup")
            } else {
                Button("Connect Apple Music") { connectAppleMusic() }
                    .disabled(isConnectingAppleMusic)
                    .accessibilityIdentifier("tv.appleMusic.connect")
                if let appleMusicError {
                    Text(appleMusicError).font(.callout).foregroundStyle(.red)
                        .accessibilityIdentifier("tv.appleMusic.error")
                }
            }
        }
    }

    private var appleMusicSyncError: String? {
        guard case let .error(message) = sync.sourceStatuses[.appleMusic]?.syncStatus else { return nil }
        return message
    }

    private var appleMusicStatus: String {
        if appleMusicSyncError != nil { return "Sync Failed" }
        if case .syncing = sync.sourceStatuses[.appleMusic]?.syncStatus { return "Syncing" }
        return container.accountManager.isAppleMusicInitialSyncPending ? "Waiting to Sync" : "Connected"
    }

    /// The system asks for access under the current profile's Apple Account; the shared flow does the rest.
    private func connectAppleMusic() {
        isConnectingAppleMusic = true
        appleMusicError = nil
        Task {
            defer { isConnectingAppleMusic = false }
            do {
                try await container.syncCoordinator.connectAppleMusic()
            } catch is CancellationError {
            } catch {
                appleMusicError = error.localizedDescription
                TVRoot.logger.error("Apple Music connect failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Same sequence as removing Apple Music on iOS.
    private func disconnectAppleMusic() {
        container.playbackService.stop()
        container.accountManager.setAppleMusicEnabled(false)
        container.syncCoordinator.refreshProviders()
        clearAppleMusicData()
    }

    /// Runs again from Try Again until the cleanup succeeds, so a failure never leaves stale data behind.
    private func clearAppleMusicData() {
        Task {
            appleMusicCleanupFailed = await !container.syncCoordinator.cleanupRemovedSource(.appleMusic)
            if appleMusicCleanupFailed { TVRoot.logger.error("Apple Music removal: some local data could not be cleared") }
            counts = await LibraryCounts.load(from: container)
        }
    }

    private var isSignedIn: Bool { !container.accountManager.plexAccounts.isEmpty }

    private var syncSummary: String {
        if let progress = sync.sourceStatuses.values.compactMap({ status -> Double? in
            if case let .syncing(progress) = status.syncStatus { return progress }
            return nil
        }).first {
            return "Syncing \(Int(progress * 100))%"
        }
        return sync.isSyncing ? "Syncing" : "Idle"
    }

    /// Same sequence as removing an account on iOS: remove it, then clean up each source, which
    /// cancels its in-flight sync and fences out later batches.
    private func signOut() {
        Task {
            container.playbackService.stop()
            plexRemovalFailed = false
            var failed = false
            var accounts = container.accountManager.plexAccounts
            #if DEBUG
            // A scripted run only ever signs out the account it seeded.
            if TVAutomation.isActive { accounts = accounts.filter { $0.id == TVAutomation.seedAccountId } }
            #endif
            for account in accounts {
                let sources = account.servers.flatMap { server in
                    server.libraries.map {
                        MusicSourceIdentifier(type: .plex, accountId: account.id, serverId: server.id, libraryId: $0.key)
                    }
                }
                guard container.accountManager.removePlexAccount(id: account.id) else {
                    plexRemovalFailed = true
                    return
                }
                container.syncCoordinator.refreshProviders()
                for source in sources where await !container.syncCoordinator.cleanupRemovedSource(source) {
                    failed = true
                }
                for server in account.servers {
                    await container.syncCoordinator.cleanupServerPlaylists(accountId: account.id, serverId: server.id)
                }
            }
            plexCleanupFailed = failed
            if failed { TVRoot.logger.error("Sign out: some local data could not be cleared") }
            status = await TVStatus.load(from: container)
            counts = await LibraryCounts.load(from: container)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value).lineLimit(1).truncationMode(.middle)
        }
        .focusable()   // The remote can only scroll to a row that can take focus.
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tv.status.\(title)")
    }
}

struct TVStatus {
    var version = "–"
    var dataDirectory = "–"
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
            profileHint: TVUserManager().shouldStorePreferencesForCurrentUser
                ? "Per-profile data is on" : "Per-profile data is off"
        )
        TVRoot.logger.info("Settings: store directory \(initial.dataDirectory, privacy: .public)")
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

/// One account's servers and libraries, with the same selection toggles as the iPhone's account screen.
private struct TVAccountSources: View {
    let container: DependencyContainer
    @State private var model: MusicSourceAccountDetailViewModel

    init(accountId: String, container: DependencyContainer) {
        self.container = container
        _model = State(initialValue: MusicSourceAccountDetailViewModel(
            accountId: accountId,
            accountManager: container.accountManager,
            accountDiscoveryService: container.accountDiscoveryService,
            syncCoordinator: container.syncCoordinator,
            mutationCoordinator: container.mutationCoordinator,
            webSocketCoordinator: container.webSocketCoordinator,
            libraryRepository: container.libraryRepository
        ))
    }

    var body: some View {
        ForEach(model.sections) { section in
            Section("Sources · \(section.serverName)") {
                ForEach(section.libraries) { row in
                    Toggle(row.title, isOn: Binding(get: { row.isEnabled }, set: { _ in Task { await model.toggleLibrary(row) } }))
                        .accessibilityIdentifier("tv.source.\(row.title)")
                }
            }
        }
        .task {
            model.start()
            await model.performInitialRefreshIfNeeded()
        }
    }
}
