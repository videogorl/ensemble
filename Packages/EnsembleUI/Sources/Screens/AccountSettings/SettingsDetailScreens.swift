import EnsembleDesignTokens
import EnsembleCore
import EnsemblePersistence
import SwiftUI

// MARK: - Playback

struct PlaybackSettingsView: View {
    @Environment(DependencyContainer.self) private var dependencies
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    private var playbackService: PlaybackService { dependencies.playbackService }

    // Playback is not observable: read it directly until the snapshot stream reports.
    @State private var streamedAutoplayEnabled: Bool?
    #if !os(macOS)
    @AppStorage(ExternalDisplayPreference.nowPlayingEnabledKey)
    private var externalDisplayNowPlayingEnabled = ExternalDisplayPreference.defaultNowPlayingEnabled
    #endif

    private var autoplayBinding: Binding<Bool> {
        Binding(
            get: { streamedAutoplayEnabled ?? playbackService.isAutoplayEnabled },
            set: { enabled in
                if enabled != playbackService.isAutoplayEnabled {
                    playbackService.toggleAutoplay()
                }
            }
        )
    }

    private var scrobblingSubtitle: String {
        guard let focusOverride = settingsManager.focusScrobblingOverride else {
            return "Send play counts to Plex"
        }
        return focusOverride ? "On, set by Focus" : "Off, set by Focus"
    }

    var body: some View {
        SettingsScreen(title: "Playback") {
            SettingsSection {
                SettingsRow {
                    Toggle(isOn: autoplayBinding) {
                        EnsembleUtilityRowLabel(
                            iconSystemName: EnsembleDesign.Icon.autoplay,
                            title: "Autoplay",
                            subtitle: "Play similar songs when the queue ends",
                            iconColor: EnsembleDesign.Color.primaryText
                        )
                    }
                    .task {
                        for await enabled in playbackService.snapshots(\.isAutoplayEnabled) {
                            streamedAutoplayEnabled = enabled
                        }
                    }
                }

                SettingsNavigationRow {
                    SmartMixSettingsView()
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.smartMix,
                        title: "SmartMix",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }

                SettingsRow {
                    Toggle(isOn: Bindable(settingsManager).scrobblingEnabled) {
                        EnsembleUtilityRowLabel(
                            iconSystemName: EnsembleDesign.Icon.scrobble,
                            title: "Scrobbling",
                            subtitle: scrobblingSubtitle,
                            iconColor: EnsembleDesign.Color.primaryText
                        )
                    }
                    .disabled(settingsManager.focusScrobblingOverride != nil)
                }

                #if !os(macOS)
                SettingsRow {
                    Toggle(isOn: $externalDisplayNowPlayingEnabled) {
                        EnsembleUtilityRowLabel(
                            iconSystemName: "tv",
                            title: "Show Now Playing When Mirroring",
                            iconColor: EnsembleDesign.Color.primaryText
                        )
                    }
                }
                #endif
            }

            SettingsSection("Controls") {
                SettingsNavigationRow {
                    TrackSwipeActionsSettingsView()
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.editPlaylist,
                        title: "Track Swipe Actions",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
            }
        }
    }
}

// MARK: - Privacy & Storage

struct PrivacyStorageSettingsView: View {
    @Environment(DependencyContainer.self) private var dependencies
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    private var accountManager: AccountManager { dependencies.accountManager }
    private var syncCoordinator: SyncCoordinator { dependencies.syncCoordinator }
    private var cacheManager: CacheManager { dependencies.cacheManager }

    @State private var showingClearArtworkCacheAlert = false
    @State private var showingClearListeningHistoryAlert = false
    @State private var showingClearDataAlert = false
    @State private var showingRemoveAllAccountsAlert = false
    @State private var downloadUsage: [(sourceKey: String, usage: DownloadUsage)] = []

    var body: some View {
        SettingsScreen(title: "Privacy & Storage") {
            SettingsSection(
                "Listening History",
                footer: "Powers Stats and syncs through iCloud. Clearing removes it from all your devices."
            ) {
                SettingsRow {
                    Toggle(isOn: Bindable(settingsManager).listeningHistoryEnabled) {
                        EnsembleUtilityRowLabel(
                            iconSystemName: EnsembleDesign.Icon.recentPlaylist,
                            title: "Keep Listening History",
                            iconColor: EnsembleDesign.Color.primaryText
                        )
                    }
                    .accessibilityIdentifier(AutomationIdentifiers.Profile.listeningHistoryToggle)
                }

                SettingsButtonRow(role: .destructive) {
                    showingClearListeningHistoryAlert = true
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.delete,
                        title: "Clear Listening History…",
                        iconColor: EnsembleDesign.Color.destructive
                    )
                }
                .accessibilityIdentifier(AutomationIdentifiers.Profile.clearListeningHistory)
            }

            SettingsSection(
                "Storage",
                footer: "Streaming Cache keeps recently played songs for quick replay. Ensemble trims it automatically."
            ) {
                SettingsRow { StorageUsageHeader(infos: cacheManager.cacheInfos) }

                SettingsRow {
                    StorageSizeLabel(category: .downloads, size: size(of: .downloads))
                }

                if downloadUsage.count > 1 {
                    ForEach(downloadUsage, id: \.sourceKey) { usage in
                        SettingsRow { downloadUsageLabel(usage) }
                    }
                }

                #if !os(tvOS)
                SettingsNavigationRow {
                    DownloadManagerSettingsView(dependencies: dependencies)
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.download,
                        title: "Manage Downloads",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
                #endif

                SettingsButtonRow {
                    showingClearArtworkCacheAlert = true
                } label: {
                    StorageSizeLabel(
                        category: .artwork,
                        title: "Clear Artwork Cache…",
                        size: size(of: .artwork),
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
                .accessibilityIdentifier(AutomationIdentifiers.Profile.clearArtworkCache)

                SettingsRow {
                    StorageSizeLabel(category: .streamingCache, size: size(of: .streamingCache))
                }

                SettingsButtonRow(role: .destructive) {
                    showingClearDataAlert = true
                } label: {
                    StorageSizeLabel(
                        category: .libraryData,
                        title: "Clear All Library Data…",
                        size: size(of: .libraryData),
                        iconColor: EnsembleDesign.Color.destructive
                    )
                }
                .accessibilityIdentifier(AutomationIdentifiers.Profile.clearAllLibraryData)
            }

            SettingsSection("Accounts") {
                SettingsButtonRow(role: .destructive) {
                    showingRemoveAllAccountsAlert = true
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.removeAccounts,
                        title: "Remove All Accounts…",
                        iconColor: EnsembleDesign.Color.destructive
                    )
                }
                .accessibilityIdentifier(AutomationIdentifiers.Profile.removeAllAccounts)
            }
        }
        .task { await refreshStorage() }
        .alert("Clear Artwork Cache", isPresented: $showingClearArtworkCacheAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Clear Artwork Cache", role: .destructive) {
                clearArtworkCaches()
            }
        } message: {
            Text("This deletes cached track, album, artist, and playlist images. Your library, downloads, accounts, and settings are preserved.")
        }
        .alert("Clear Listening History", isPresented: $showingClearListeningHistoryAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Clear Listening History", role: .destructive) {
                clearListeningHistory()
            }
        } message: {
            Text("This deletes your listening history on this device and, through iCloud, on all your other devices. Your library, playlists, and Plex play counts are not changed.")
        }
        .alert("Clear All Library Data", isPresented: $showingClearDataAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All Data", role: .destructive) {
                Task {
                    do {
                        try await cacheManager.clearAllCaches()
                    } catch {
                        EnsembleLogger.debug("PrivacyStorageSettingsView: failed to clear all library data: \(error.localizedDescription)")
                    }
                    await refreshStorage()
                }
            }
        } message: {
            Text("This will delete all synced music data (tracks, albums, artists, playlists). Your account settings will be preserved. You'll need to re-sync after clearing.")
        }
        .alert("Remove All Accounts", isPresented: $showingRemoveAllAccountsAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Remove All Accounts", role: .destructive) {
                removeAllAccountsAndCachedData()
            }
        } message: {
            Text("This removes every Plex account and clears synced library data, downloads, artwork, and playlists from this device.")
        }
    }

    // MARK: - Storage

    private func size(of category: StorageCategory) -> Int64? {
        cacheManager.cacheInfos.isEmpty ? nil : category.size(in: cacheManager.cacheInfos)
    }

    private func refreshStorage() async {
        await cacheManager.refreshCacheInfo()
        do {
            downloadUsage = try await cacheManager.downloadUsageBySource()
                .map { (sourceKey: $0.key, usage: $0.value) }
                .sorted { $0.usage.size > $1.usage.size }
        } catch {
            EnsembleLogger.debug("PrivacyStorageSettingsView: failed to read download usage: \(error.localizedDescription)")
            downloadUsage = []
        }
    }

    private func downloadUsageLabel(_ entry: (sourceKey: String, usage: DownloadUsage)) -> some View {
        let presentation = accountManager.sourcePresentation(for: entry.sourceKey)
        let songs = entry.usage.count == 1 ? "1 song" : "\(entry.usage.count) songs"
        return HStack {
            EnsembleUtilityRowLabel(
                iconSystemName: EnsembleDesign.Icon.librarySelections,
                title: presentation?.libraryName ?? "Other",
                subtitle: presentation.map {
                    DemoModeRedaction.serverName(
                        $0.serverName,
                        isEnabled: settingsManager.demoModeEnabled && $0.capabilities.requiresServerConnection
                    )
                },
                iconColor: EnsembleDesign.Color.primaryText
            )
            Spacer()
            VStack(alignment: .trailing) {
                Text(MediaFormatters.fileBytes(entry.usage.size))
                Text(songs).font(EnsembleDesign.Typography.rowSecondary)
            }
            .foregroundColor(EnsembleDesign.Color.secondaryText)
        }
    }

    // MARK: - Actions

    private func removeAllAccountsAndCachedData() {
        let accountCount = accountManager.plexAccounts.count
        guard accountCount > 0 else {
            Task {
                do {
                    try await cacheManager.clearAllCaches()
                } catch {
                    EnsembleLogger.debug("PrivacyStorageSettingsView: failed to clear caches with no accounts present: \(error.localizedDescription)")
                }
            }
            return
        }

        EnsembleLogger.debug("PrivacyStorageSettingsView: removing all accounts and clearing cached library data (accounts=\(accountCount))")
        let accounts = accountManager.plexAccounts
        for account in accounts where !accountManager.removePlexAccount(id: account.id) {
            syncCoordinator.refreshProviders()
            dependencies.toastCenter.show(
                ToastPayload(
                    style: .error,
                    iconSystemName: EnsembleDesign.Icon.error,
                    title: "Couldn’t Remove Account",
                    message: "Unlock your device and try again."
                )
            )
            return
        }
        syncCoordinator.refreshProviders()

        Task {
            do {
                try await cacheManager.clearAllCaches()
                EnsembleLogger.debug("PrivacyStorageSettingsView: removed all accounts and cleared cached library data")
            } catch {
                EnsembleLogger.debug("PrivacyStorageSettingsView: failed to clear cached data after removing all accounts: \(error.localizedDescription)")
            }
            await refreshStorage()
        }
    }

    private func clearListeningHistory() {
        let playback = dependencies.playbackService
        let toastCenter = dependencies.toastCenter
        Task {
            do {
                try await playback.clearListeningHistory()
                await MainActor.run {
                    toastCenter.show(
                        ToastPayload(
                            style: .success,
                            iconSystemName: EnsembleDesign.Icon.recentPlaylist,
                            title: "Listening History Cleared"
                        )
                    )
                }
            } catch {
                EnsembleLogger.debug("PrivacyStorageSettingsView: failed to clear listening history: \(error.localizedDescription)")
                await MainActor.run {
                    toastCenter.show(
                        ToastPayload(
                            style: .error,
                            iconSystemName: EnsembleDesign.Icon.error,
                            title: "Couldn't Clear Listening History",
                            message: error.localizedDescription
                        )
                    )
                }
            }
        }
    }

    private func clearArtworkCaches() {
        Task {
            do {
                try await cacheManager.clearArtworkCaches()
                await refreshStorage()
                await MainActor.run {
                    dependencies.toastCenter.show(
                        ToastPayload(
                            style: .success,
                            iconSystemName: "photo.on.rectangle.angled",
                            title: "Artwork Cache Cleared",
                            message: "Artwork will reload as needed."
                        )
                    )
                }
            } catch {
                EnsembleLogger.debug("PrivacyStorageSettingsView: failed to clear artwork cache: \(error.localizedDescription)")
                await MainActor.run {
                    dependencies.toastCenter.show(
                        ToastPayload(
                            style: .error,
                            iconSystemName: EnsembleDesign.Icon.error,
                            title: "Couldn't Clear Artwork Cache",
                            message: error.localizedDescription
                        )
                    )
                }
            }
        }
    }
}

// MARK: - About & Help

struct AboutSettingsView: View {
    #if DEBUG
    @Environment(DependencyContainer.self) private var dependencies
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    @AppStorage("debugSimulateOffline") private var debugSimulateOffline = false
    #endif

    private static let supportURL = URL(string: "https://ensemble.videogorl.me")!
    private static let trademarkNotice =
        "Plex and the Plex logo are trademarks of Plex and used under license. Apple Music is a trademark of Apple Inc."

    var body: some View {
        SettingsScreen(title: "About & Help") {
            SettingsSection(footer: Self.trademarkNotice) {
                SettingsRow {
                    HStack {
                        EnsembleUtilityRowLabel(
                            iconSystemName: "tag",
                            title: "Version",
                            iconColor: EnsembleDesign.Color.primaryText
                        )
                        Spacer()
                        Text(Bundle.main.appVersion)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                }

                SettingsLinkRow(destination: Self.supportURL) {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.help,
                        title: "Help & Support",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }

                SettingsNavigationRow {
                    LogsSettingsView()
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.logs,
                        title: "Logs",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
            }

            #if DEBUG
            SettingsSection("Debug") {
                SettingsRow {
                    Toggle(isOn: Bindable(settingsManager).demoModeEnabled) {
                        EnsembleUtilityRowLabel(
                            iconSystemName: "eye.slash",
                            title: "Demo mode",
                            subtitle: "Hide account and server names",
                            iconColor: EnsembleDesign.Color.primaryText
                        )
                    }
                }

                SettingsRow {
                    Toggle(isOn: $debugSimulateOffline) {
                        EnsembleUtilityRowLabel(
                            iconSystemName: EnsembleDesign.Icon.offline,
                            title: "Simulate No Connection",
                            iconColor: EnsembleDesign.Color.primaryText
                        )
                    }
                    .onChange(of: debugSimulateOffline) { simulating in
                        dependencies.networkMonitor.simulateOffline(simulating)
                    }
                }

                SettingsButtonRow {
                    dependencies.toastCenter.show(
                        ToastPayload(
                            style: .info,
                            iconSystemName: EnsembleDesign.Icon.notification,
                            title: "Test Toast",
                            message: "This is a test notification"
                        )
                    )
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.notificationBadge,
                        title: "Send Test Toast",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
            }
            #endif
        }
    }
}
