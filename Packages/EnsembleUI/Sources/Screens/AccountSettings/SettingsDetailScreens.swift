import EnsembleDesignTokens
import EnsembleCore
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
        }
    }
}

// MARK: - Gestures & Controls

struct GesturesSettingsView: View {
    var body: some View {
        SettingsScreen(title: "Gestures & Controls") {
            SettingsSection {
                SettingsNavigationRow {
                    TrackSwipeActionsSettingsView()
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.editPlaylist,
                        title: "Track Swipe Actions",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }

                SettingsNavigationRow {
                    NowPlayingActionsSettingsView()
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.trackActionsCircle,
                        title: "Now Playing Actions",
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

            SettingsSection("Storage") {
                SettingsButtonRow {
                    showingClearArtworkCacheAlert = true
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: "photo.on.rectangle.angled",
                        title: "Clear Artwork Cache…",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
                .accessibilityIdentifier(AutomationIdentifiers.Profile.clearArtworkCache)

                SettingsButtonRow(role: .destructive) {
                    showingClearDataAlert = true
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.delete,
                        title: "Clear All Library Data…",
                        iconColor: EnsembleDesign.Color.destructive
                    )
                }
                .accessibilityIdentifier(AutomationIdentifiers.Profile.clearAllLibraryData)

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
        for account in accounts {
            accountManager.removePlexAccount(id: account.id)
        }
        syncCoordinator.refreshProviders()

        Task {
            do {
                try await cacheManager.clearAllCaches()
                EnsembleLogger.debug("PrivacyStorageSettingsView: removed all accounts and cleared cached library data")
            } catch {
                EnsembleLogger.debug("PrivacyStorageSettingsView: failed to clear cached data after removing all accounts: \(error.localizedDescription)")
            }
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
                await MainActor.run {
                    dependencies.toastCenter.show(
                        ToastPayload(
                            style: .success,
                            iconSystemName: EnsembleDesign.Icon.paintPalette,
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
            SettingsSection(footer: aboutFooter) {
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
            SettingsSection("Debug", footer: Self.trademarkNotice) {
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

    /// The trademark notice closes the screen: under the last section.
    private var aboutFooter: String? {
        #if DEBUG
        nil
        #else
        Self.trademarkNotice
        #endif
    }
}
