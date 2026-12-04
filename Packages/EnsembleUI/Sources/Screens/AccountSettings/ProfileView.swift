import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Main profile view that owns profile and settings content.
/// Shows profile header (image + name) followed by all settings sections.
/// Modeled after Apple's iCloud Settings panel aesthetic.
public struct ProfileView: View {
    @Environment(DependencyContainer.self) private var dependencies
    private var profileStore: UserProfileStore { dependencies.userProfileStore }
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    private var accountManager: AccountManager { dependencies.accountManager }
    private var syncCoordinator: SyncCoordinator { dependencies.syncCoordinator }
    private var playbackService: PlaybackService { dependencies.playbackService }
    private var cacheManager: CacheManager { dependencies.cacheManager }

    @State private var showingDeleteAlert = false
    @State private var showingClearArtworkCacheAlert = false
    @State private var showingClearListeningHistoryAlert = false
    @State private var showingClearDataAlert = false
    @State private var showingRemoveAllAccountsAlert = false
    @State private var showingNameEditor = false
    @State private var accountToDelete: PlexAccountConfig?
    @State private var isAddingSource = false
    // Playback is not observable: read it directly until the snapshot stream reports.
    @State private var streamedAutoplayEnabled: Bool?
    @State private var hasAppliedAutomationScroll = false

    #if DEBUG
    @AppStorage("debugSimulateOffline") private var debugSimulateOffline = false
    @AppStorage(AuroraStyle.storageKey) private var debugAuroraStyle: AuroraStyle = .standard

    private var stereoGlowAuroraEnabled: Binding<Bool> {
        Binding(
            get: { debugAuroraStyle == .stereoGlow },
            set: { debugAuroraStyle = $0 ? .stereoGlow : .standard }
        )
    }

    private var stereoGlowAuroraToggle: some View {
        Toggle(isOn: stereoGlowAuroraEnabled) {
            EnsembleUtilityRowLabel(
                iconSystemName: EnsembleDesign.Icon.aurora,
                title: "Stereo Glow Aurora",
                subtitle: "Draws Aurora as Zune's stereo spectrum glow",
                iconColor: EnsembleDesign.Color.primaryText
            )
        }
    }
    #endif
    @AppStorage(ExternalDisplayPreference.nowPlayingEnabledKey)
    private var externalDisplayNowPlayingEnabled = ExternalDisplayPreference.defaultNowPlayingEnabled

    private static let supportURL = URL(string: "https://ensemble.videogorl.me")!
    private static let storageScrollTarget = "profile-storage-section"

    private var scrobblingSubtitle: String {
        guard let focusOverride = settingsManager.focusScrobblingOverride else {
            return "Report play counts to your Plex server"
        }
        return focusOverride ? "Enabled by Focus" : "Disabled by Focus"
    }

    public init() {}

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

    public var body: some View {
        profileContent
            .miniPlayerBottomSpacing()
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .sheet(isPresented: $showingNameEditor) {
                TextInputView(
                    title: "Edit Name",
                    placeholder: "Your Name",
                    initialText: profileStore.profile.displayName ?? "",
                    actionTitle: "Save"
                ) { newName in
                    profileStore.updateName(newName)
                }
            }
            .navigationTitle("Profile")
            .alert("Remove Account", isPresented: $showingDeleteAlert) {
                Button("Cancel", role: .cancel) {
                    accountToDelete = nil
                }
                Button("Remove", role: .destructive) {
                    if let account = accountToDelete {
                        let sourceIds = allSources(for: account)
                        let serverIds = account.servers.map(\.id)
                        accountManager.removePlexAccount(id: account.id)
                        syncCoordinator.refreshProviders()

                        Task {
                            var cleanupSucceeded = true
                            for sourceId in sourceIds {
                                let sourceCleanupSucceeded = await syncCoordinator.cleanupRemovedSource(sourceId)
                                cleanupSucceeded = cleanupSucceeded && sourceCleanupSucceeded
                            }
                            for serverId in serverIds {
                                await syncCoordinator.cleanupServerPlaylists(accountId: account.id, serverId: serverId)
                            }
                            if !cleanupSucceeded {
                                dependencies.toastCenter.show(
                                    ToastPayload(
                                        style: .error,
                                        iconSystemName: EnsembleDesign.Icon.error,
                                        title: "Account Removed",
                                        message: "Some local data could not be fully cleared. Try clearing all library data from Storage."
                                    )
                                )
                            }
                        }

                        accountToDelete = nil
                    }
                }
            } message: {
                if let account = accountToDelete {
                    Text("Remove Plex account \(displayAccountIdentifier(for: account))? Libraries from this account will be removed from local cache.")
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
                            EnsembleLogger.debug("ProfileView: failed to clear all library data: \(error.localizedDescription)")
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

    @ViewBuilder
    private var profileContent: some View {
        #if os(macOS)
        macOSProfileContent
        #else
        ScrollViewReader { scrollProxy in
            List {
                // Profile header — image + name
                Section {
                    ProfileHeaderView(
                        profileStore: profileStore,
                        onEditName: { showingNameEditor = true }
                    )
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }

                // Music Sources
                sourcesSection

                Section {
                    NavigationLink {
                        MergingSettingsView()
                    } label: {
                        EnsembleUtilityRowLabel(
                            iconSystemName: "arrow.triangle.merge",
                            title: "Merging",
                            iconColor: EnsembleDesign.Color.primaryText
                        )
                    }

                    NavigationLink {
                        SyncSettingsView()
                    } label: {
                        EnsembleUtilityRowLabel(
                            iconSystemName: EnsembleDesign.Icon.cloud,
                            title: "iCloud Sync",
                            iconColor: EnsembleDesign.Color.primaryText
                        )
                    }
                }

                // Appearance
                appearanceSection

                // Playback
                playbackSection

                // Listening History
                listeningHistorySection

                // Storage
                storageSection
                    .id(Self.storageScrollTarget)

                // Reset
                resetSection

                // Developer
                developerSection

                // About
                aboutSection
            }
            #if !os(tvOS)
            .listStyle(.insetGrouped)
            #endif
            .onAppear {
                applyAutomationScrollIfNeeded(scrollProxy)
            }
        }
        #endif
    }

    private func applyAutomationScrollIfNeeded(_ scrollProxy: ScrollViewProxy) {
        guard !hasAppliedAutomationScroll,
              AutomationLaunchOptions.current.startSurface == .profileStorage
        else { return }

        hasAppliedAutomationScroll = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                scrollProxy.scrollTo(Self.storageScrollTarget, anchor: .top)
            }
            UserJourneyLogger.log(
                context: "automation",
                event: "profileScroll",
                details: ["target": "storage"]
            )
        }
    }

    // MARK: - Music Sources

    private var sourcesSection: some View {
        Section {
            ForEach(accountManager.plexAccounts) { account in
                NavigationLink {
                    MusicSourceAccountDetailView(accountId: account.id, dependencies: dependencies)
                } label: {
                    MusicSourceAccountRow(
                        sourceType: .plex,
                        sourceName: "Plex",
                        accountIdentifier: displayAccountIdentifier(for: account)
                    )
                }
            }
            .onDelete { indexSet in
                guard let index = indexSet.first else { return }
                let accounts = accountManager.plexAccounts
                guard accounts.indices.contains(index) else { return }
                accountToDelete = accounts[index]
                showingDeleteAlert = true
            }

            #if os(iOS)
            if accountManager.isAppleMusicEnabled {
                NavigationLink {
                    AppleMusicSourceDetailView()
                } label: {
                    MusicSourceAccountRow(
                        sourceType: .appleMusic,
                        sourceName: "Apple Music",
                        accountIdentifier: appleMusicAccountIdentifier
                    )
                }
            }
            #endif

            if accountManager.enabledSources().count >= 2 {
                NavigationLink {
                    PreferredLibrariesView()
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.librarySelections,
                        title: "Preferred Libraries",
                        subtitle: "Choose which copy Ensemble uses first",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
            }

            // Navigate within the profile sheet rather than opening a second sheet.
            // iOS doesn't allow stacking sheets — the add-account sheet won't appear
            // while the profile sheet is already presented.
            NavigationLink(isActive: $isAddingSource) {
                AddSourceView(embedded: true) {
                    isAddingSource = false
                }
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.addCircle,
                    title: "Add Source",
                    iconColor: EnsembleDesign.Color.accent
                )
            }
        } header: {
            EnsembleUtilitySectionHeader("Music Sources")
        } footer: {
            if !accountManager.hasAnySources {
                Text("Add a music source account to access your libraries.")
            }
        }
    }

    private var appleMusicAccountIdentifier: String {
        guard let syncStatus = syncCoordinator.sourceStatuses[.appleMusic]?.syncStatus else {
            return accountManager.isAppleMusicInitialSyncPending
                ? "This Device • Sync Pending"
                : "This Device"
        }

        switch syncStatus {
        case .syncing:
            return "This Device • Syncing"
        case .error:
            return "This Device • Sync Failed"
        case .idle where accountManager.isAppleMusicInitialSyncPending:
            return "This Device • Sync Pending"
        case .idle, .lastSynced:
            return "This Device"
        }
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.md) {
                HStack(spacing: EnsembleDesign.Spacing.lg) {
                    ForEach(AppAccentColor.allCases) { colorOption in
                        Circle()
                            .fill(colorOption.color)
                            .frame(
                                width: EnsembleScaffold.ProfileHeader.accentSwatchDimension,
                                height: EnsembleScaffold.ProfileHeader.accentSwatchDimension
                            )
                            .overlay(
                                Circle()
                                    .stroke(
                                        EnsembleDesign.Color.primaryText,
                                        lineWidth: settingsManager.accentColor == colorOption
                                            ? EnsembleScaffold.ProfileHeader.accentSwatchSelectionLineWidth
                                            : 0
                                    )
                                    .frame(
                                        width: EnsembleScaffold.ProfileHeader.accentSwatchSelectionDimension,
                                        height: EnsembleScaffold.ProfileHeader.accentSwatchSelectionDimension
                                    )
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                settingsManager.setAccentColor(colorOption)
                            }
                    }
                }
                .padding(.vertical, EnsembleScaffold.UtilityRow.subtleVerticalPadding)
            }
            .padding(.vertical, EnsembleScaffold.UtilityRow.subtleVerticalPadding)

            Toggle(isOn: Bindable(settingsManager).auroraVisualizationEnabled) {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.aurora,
                    title: "Aurora Visualization",
                    subtitle: "Animated background that reacts to music",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            NavigationLink {
                VisualizerSettingsView()
            } label: {
                visualizerRowLabel
            }
        } header: {
            EnsembleUtilitySectionHeader("Accent Color: \(settingsManager.accentColor.rawValue.capitalized)")
        }
    }

    private var visualizerRowLabel: some View {
        EnsembleUtilityRowLabel(
            iconSystemName: EnsembleDesign.Icon.visualizer,
            title: "Visualizer",
            subtitle: settingsManager.visualizerEnabled ? "On · \(settingsManager.visualizerStyle.title)" : "Off",
            iconColor: EnsembleDesign.Color.primaryText
        )
    }

    // MARK: - Playback

    private var playbackSection: some View {
        Section(header: EnsembleUtilitySectionHeader("Playback")) {
            Toggle(isOn: autoplayBinding) {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.autoplay,
                    title: "Autoplay",
                    subtitle: "Continue with similar tracks when queue ends",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }
            .task {
                for await enabled in playbackService.snapshots(\.isAutoplayEnabled) {
                    streamedAutoplayEnabled = enabled
                }
            }

            NavigationLink {
                SmartMixSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.smartMix,
                    title: "SmartMix",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            Toggle(isOn: Bindable(settingsManager).scrobblingEnabled) {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.scrobble,
                    title: "Scrobbling",
                    subtitle: scrobblingSubtitle,
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }
            .disabled(settingsManager.focusScrobblingOverride != nil)

            NavigationLink {
                AudioQualitySettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.waveform,
                    title: "Audio Quality",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            Toggle(isOn: $externalDisplayNowPlayingEnabled) {
                EnsembleUtilityRowLabel(
                    iconSystemName: "tv",
                    title: "Now Playing on Mirrored Display",
                    subtitle: "Off shows the app itself when mirroring. This device only.",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            NavigationLink {
                ConnectionPolicySettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.secureConnection,
                    title: "Connection Security",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            NavigationLink {
                TrackSwipeActionsSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.editPlaylist,
                    title: "Track Swipe Actions",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            NavigationLink {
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

    // MARK: - Storage

    private static let listeningHistoryFooter = "Keeps your listening history to power Stats. Plays you hear in Ensemble sync through your iCloud, and Clear removes the history from all your devices."

    private var listeningHistorySection: some View {
        Section {
            Toggle(isOn: Bindable(settingsManager).listeningHistoryEnabled) {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.recentPlaylist,
                    title: "Listening History",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }
            .accessibilityIdentifier(AutomationIdentifiers.Profile.listeningHistoryToggle)

            Button(role: .destructive) {
                showingClearListeningHistoryAlert = true
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.delete,
                    title: "Clear Listening History…",
                    iconColor: EnsembleDesign.Color.destructive
                )
                .foregroundColor(EnsembleDesign.Color.destructive)
            }
            .accessibilityIdentifier(AutomationIdentifiers.Profile.clearListeningHistory)
        } header: {
            EnsembleUtilitySectionHeader("Listening History")
        } footer: {
            Text(Self.listeningHistoryFooter)
        }
    }

    private var storageSection: some View {
        Section(header: EnsembleUtilitySectionHeader("Storage")) {
            Button {
                showingClearArtworkCacheAlert = true
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.paintPalette,
                    title: "Clear Artwork Cache…",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }
            .accessibilityIdentifier(AutomationIdentifiers.Profile.clearArtworkCache)

            Button(role: .destructive) {
                showingClearDataAlert = true
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.delete,
                    title: "Clear All Library Data",
                    iconColor: EnsembleDesign.Color.destructive
                )
                .foregroundColor(EnsembleDesign.Color.destructive)
            }
            .accessibilityIdentifier(AutomationIdentifiers.Profile.clearAllLibraryData)
        }
    }

    // MARK: - Reset

    private var resetSection: some View {
        Section(header: EnsembleUtilitySectionHeader("Reset")) {
            Button(role: .destructive) {
                showingRemoveAllAccountsAlert = true
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.removeAccounts,
                    title: "Remove All Accounts",
                    iconColor: EnsembleDesign.Color.destructive
                )
                .foregroundColor(EnsembleDesign.Color.destructive)
            }
            .accessibilityIdentifier(AutomationIdentifiers.Profile.removeAllAccounts)
        }
    }

    // MARK: - Developer

    private var developerSection: some View {
        Section(header: EnsembleUtilitySectionHeader("Developer")) {
            NavigationLink {
                LogsSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.logs,
                    title: "Logs",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            #if DEBUG
            Toggle(isOn: Bindable(settingsManager).demoModeEnabled) {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.secureConnection,
                    title: "Demo mode",
                    subtitle: "Hides account and server details in the UI",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            Toggle(isOn: $debugSimulateOffline) {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.offline,
                    title: "Simulate No Connection",
                    subtitle: "Forces app into offline mode for testing",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }
            .onChange(of: debugSimulateOffline) { simulating in
                dependencies.networkMonitor.simulateOffline(simulating)
            }

            stereoGlowAuroraToggle

            Button {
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
            #endif
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section {
            HStack {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.info,
                    title: "Version",
                    iconColor: EnsembleDesign.Color.primaryText
                )
                Spacer()
                Text(Bundle.main.appVersion)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }

            Link(destination: Self.supportURL) {
                HStack {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.help,
                        title: "Help & Support",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                    Spacer()
                    Image(systemName: EnsembleDesign.Icon.externalLinkSquare)
                        .font(EnsembleDesign.Typography.rowSecondary)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                }
            }
        } header: {
            EnsembleUtilitySectionHeader("About")
        } footer: {
            Text("Plex and the Plex logo are trademarks of Plex and used under license. Apple Music is a trademark of Apple Inc.")
        }
    }

    #if os(macOS)
    private var macOSProfileContent: some View {
        EnsembleUtilityScreenScaffold {
            EnsembleUtilityCardSection {
                ProfileHeaderView(
                    profileStore: profileStore,
                    onEditName: { showingNameEditor = true }
                )
            }

            macOSSourcesSection

            EnsembleUtilityCardSection {
                macNavigationRow {
                    MergingSettingsView()
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: "arrow.triangle.merge",
                        title: "Merging",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }

                EnsembleUtilityCardDivider()

                macNavigationRow {
                    SyncSettingsView()
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.cloud,
                        title: "iCloud Sync",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
            }

            macOSAppearanceSection
            macOSPlaybackSection
            macOSListeningHistorySection
            macOSStorageSection
            macOSResetSection
            macOSDeveloperSection
            macOSAboutSection
        }
    }

    private var macOSSourcesSection: some View {
        EnsembleUtilityCardSection(
            "Music Sources",
            footer: accountManager.plexAccounts.isEmpty ? "Add a music source account to access your libraries." : nil
        ) {
            ForEach(accountManager.plexAccounts) { account in
                EnsembleUtilityCardRow {
                    HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
                        NavigationLink {
                            MusicSourceAccountDetailView(accountId: account.id, dependencies: dependencies)
                        } label: {
                            HStack {
                                MusicSourceAccountRow(
                                    sourceType: .plex,
                                    sourceName: "Plex",
                                    accountIdentifier: displayAccountIdentifier(for: account)
                                )
                                Spacer()
                                macChevron
                            }
                        }
                        .buttonStyle(.plain)

                        Button(role: .destructive) {
                            accountToDelete = account
                            showingDeleteAlert = true
                        } label: {
                            Image(systemName: EnsembleDesign.Icon.delete)
                                .foregroundColor(EnsembleDesign.Color.destructive)
                        }
                        .buttonStyle(.plain)
                        .help("Remove account")
                    }
                }
            }

            if !accountManager.plexAccounts.isEmpty {
                EnsembleUtilityCardDivider()
            }

            if accountManager.enabledSources().count >= 2 {
                macNavigationRow {
                    PreferredLibrariesView()
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.librarySelections,
                        title: "Preferred Libraries",
                        subtitle: "Choose which copy Ensemble uses first",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
                EnsembleUtilityCardDivider()
            }

            NavigationLink(isActive: $isAddingSource) {
                AddSourceView(embedded: true) {
                    isAddingSource = false
                }
            } label: {
                EnsembleUtilityCardRow {
                    HStack {
                        EnsembleUtilityRowLabel(
                            iconSystemName: EnsembleDesign.Icon.addCircle,
                            title: "Add Source",
                            iconColor: EnsembleDesign.Color.accent
                        )
                        Spacer()
                        macChevron
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var macOSAppearanceSection: some View {
        EnsembleUtilityCardSection("Accent Color: \(settingsManager.accentColor.rawValue.capitalized)") {
            EnsembleUtilityCardRow {
                HStack(spacing: EnsembleDesign.Spacing.lg) {
                    ForEach(AppAccentColor.allCases) { colorOption in
                        Circle()
                            .fill(colorOption.color)
                            .frame(
                                width: EnsembleScaffold.ProfileHeader.accentSwatchDimension,
                                height: EnsembleScaffold.ProfileHeader.accentSwatchDimension
                            )
                            .overlay(
                                Circle()
                                    .stroke(
                                        EnsembleDesign.Color.primaryText,
                                        lineWidth: settingsManager.accentColor == colorOption
                                            ? EnsembleScaffold.ProfileHeader.accentSwatchSelectionLineWidth
                                            : 0
                                    )
                                    .frame(
                                        width: EnsembleScaffold.ProfileHeader.accentSwatchSelectionDimension,
                                        height: EnsembleScaffold.ProfileHeader.accentSwatchSelectionDimension
                                    )
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                settingsManager.setAccentColor(colorOption)
                            }
                    }
                }
            }

            EnsembleUtilityCardDivider()

            macNavigationRow {
                SmartMixSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.smartMix,
                    title: "SmartMix",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            EnsembleUtilityCardDivider()

            EnsembleUtilityCardRow {
                Toggle(isOn: Bindable(settingsManager).auroraVisualizationEnabled) {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.aurora,
                        title: "Aurora Visualization",
                        subtitle: "Animated background that reacts to music",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
            }

            EnsembleUtilityCardDivider()

            macNavigationRow {
                VisualizerSettingsView()
            } label: {
                visualizerRowLabel
            }
        }
    }

    private var macOSPlaybackSection: some View {
        EnsembleUtilityCardSection("Playback") {
            EnsembleUtilityCardRow {
                Toggle(isOn: autoplayBinding) {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.autoplay,
                        title: "Autoplay",
                        subtitle: "Continue with similar tracks when queue ends",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
                .task {
                    for await enabled in playbackService.snapshots(\.isAutoplayEnabled) {
                        streamedAutoplayEnabled = enabled
                    }
                }
            }

            EnsembleUtilityCardDivider()

            EnsembleUtilityCardRow {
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

            EnsembleUtilityCardDivider()

            macNavigationRow {
                AudioQualitySettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.waveform,
                    title: "Audio Quality",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            EnsembleUtilityCardDivider()

            macNavigationRow {
                ConnectionPolicySettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.secureConnection,
                    title: "Connection Security",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            EnsembleUtilityCardDivider()

            macNavigationRow {
                TrackSwipeActionsSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.editPlaylist,
                    title: "Track Swipe Actions",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            EnsembleUtilityCardDivider()

            macNavigationRow {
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

    private var macOSListeningHistorySection: some View {
        EnsembleUtilityCardSection("Listening History", footer: Self.listeningHistoryFooter) {
            EnsembleUtilityCardRow {
                Toggle(isOn: Bindable(settingsManager).listeningHistoryEnabled) {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.recentPlaylist,
                        title: "Listening History",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
                .accessibilityIdentifier(AutomationIdentifiers.Profile.listeningHistoryToggle)
            }

            EnsembleUtilityCardDivider()

            macDestructiveButtonRow {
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
    }

    private var macOSStorageSection: some View {
        EnsembleUtilityCardSection("Storage") {
            macButtonRow {
                showingClearArtworkCacheAlert = true
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.paintPalette,
                    title: "Clear Artwork Cache…",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }
            .accessibilityIdentifier(AutomationIdentifiers.Profile.clearArtworkCache)

            EnsembleUtilityCardDivider()

            macDestructiveButtonRow {
                showingClearDataAlert = true
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.delete,
                    title: "Clear All Library Data",
                    iconColor: EnsembleDesign.Color.destructive
                )
            }
            .accessibilityIdentifier(AutomationIdentifiers.Profile.clearAllLibraryData)
        }
    }

    private var macOSResetSection: some View {
        EnsembleUtilityCardSection("Reset") {
            macDestructiveButtonRow {
                showingRemoveAllAccountsAlert = true
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.removeAccounts,
                    title: "Remove All Accounts",
                    iconColor: EnsembleDesign.Color.destructive
                )
            }
            .accessibilityIdentifier(AutomationIdentifiers.Profile.removeAllAccounts)
        }
    }

    private var macOSDeveloperSection: some View {
        EnsembleUtilityCardSection("Developer") {
            macNavigationRow {
                LogsSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.logs,
                    title: "Logs",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            #if DEBUG
            EnsembleUtilityCardDivider()

            EnsembleUtilityCardRow {
                Toggle(isOn: Bindable(settingsManager).demoModeEnabled) {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.secureConnection,
                        title: "Demo mode",
                        subtitle: "Hides account and server details in the UI",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
            }

            EnsembleUtilityCardDivider()

            EnsembleUtilityCardRow {
                Toggle(isOn: $debugSimulateOffline) {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.offline,
                        title: "Simulate No Connection",
                        subtitle: "Forces app into offline mode for testing",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
                .onChange(of: debugSimulateOffline) { simulating in
                    dependencies.networkMonitor.simulateOffline(simulating)
                }
            }

            EnsembleUtilityCardDivider()

            EnsembleUtilityCardRow {
                stereoGlowAuroraToggle
            }

            EnsembleUtilityCardDivider()

            macButtonRow {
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
            #endif
        }
    }

    private var macOSAboutSection: some View {
        EnsembleUtilityCardSection("About") {
            EnsembleUtilityCardRow {
                HStack {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.info,
                        title: "Version",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                    Spacer()
                    Text(Bundle.main.appVersion)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                }
            }

            EnsembleUtilityCardDivider()

            Link(destination: Self.supportURL) {
                EnsembleUtilityCardRow {
                    HStack {
                        EnsembleUtilityRowLabel(
                            iconSystemName: EnsembleDesign.Icon.help,
                            title: "Help & Support",
                            iconColor: EnsembleDesign.Color.primaryText
                        )
                        Spacer()
                        Image(systemName: EnsembleDesign.Icon.externalLinkSquare)
                            .font(EnsembleDesign.Typography.rowSecondary)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func macNavigationRow<Destination: View, LabelContent: View>(
        @ViewBuilder destination: () -> Destination,
        @ViewBuilder label: () -> LabelContent
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            EnsembleUtilityCardRow {
                HStack {
                    label()
                    Spacer()
                    macChevron
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func macButtonRow<LabelContent: View>(
        action: @escaping () -> Void,
        @ViewBuilder label: () -> LabelContent
    ) -> some View {
        Button(action: action) {
            EnsembleUtilityCardRow {
                label()
            }
        }
        .buttonStyle(.plain)
    }

    private func macDestructiveButtonRow<LabelContent: View>(
        action: @escaping () -> Void,
        @ViewBuilder label: () -> LabelContent
    ) -> some View {
        Button(role: .destructive, action: action) {
            EnsembleUtilityCardRow {
                label()
                    .foregroundColor(EnsembleDesign.Color.destructive)
            }
        }
        .buttonStyle(.plain)
    }

    private var macChevron: some View {
        Image(systemName: EnsembleDesign.Icon.chevronRight)
            .font(EnsembleDesign.Typography.rowSecondary.weight(.semibold))
            .foregroundColor(EnsembleDesign.Color.secondaryText.opacity(EnsembleScaffold.UtilityRow.chevronSubtleOpacity))
            .frame(width: EnsembleScaffold.UtilityRow.chevronLaneWidth, alignment: .trailing)
    }
    #endif

    // MARK: - Helpers

    private func allSources(for account: PlexAccountConfig) -> [MusicSourceIdentifier] {
        account.servers.flatMap { server in
            server.libraries.map { library in
                return MusicSourceIdentifier(
                    type: .plex,
                    accountId: account.id,
                    serverId: server.id,
                    libraryId: library.key
                )
            }
        }
    }

    private func removeAllAccountsAndCachedData() {
        let accountCount = accountManager.plexAccounts.count
        guard accountCount > 0 else {
            Task {
                do {
                    try await cacheManager.clearAllCaches()
                } catch {
                    EnsembleLogger.debug("ProfileView: failed to clear caches with no accounts present: \(error.localizedDescription)")
                }
            }
            return
        }

        EnsembleLogger.debug("ProfileView: removing all accounts and clearing cached library data (accounts=\(accountCount))")
        let accounts = accountManager.plexAccounts
        for account in accounts {
            accountManager.removePlexAccount(id: account.id)
        }
        syncCoordinator.refreshProviders()

        Task {
            do {
                try await cacheManager.clearAllCaches()
                EnsembleLogger.debug("ProfileView: removed all accounts and cleared cached library data")
            } catch {
                EnsembleLogger.debug("ProfileView: failed to clear cached data after removing all accounts: \(error.localizedDescription)")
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
                EnsembleLogger.debug("ProfileView: failed to clear listening history: \(error.localizedDescription)")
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
                EnsembleLogger.debug("ProfileView: failed to clear artwork cache: \(error.localizedDescription)")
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

    private func preferredAccountSubtitle(for account: PlexAccountConfig) -> String {
        let trimmedEmail = account.email?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedEmail, !trimmedEmail.isEmpty {
            return trimmedEmail
        }

        let trimmedUsername = account.plexUsername?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedUsername, !trimmedUsername.isEmpty {
            return trimmedUsername
        }

        return "Plex Account"
    }

    private func displayAccountIdentifier(for account: PlexAccountConfig) -> String {
        DemoModeRedaction.accountIdentifier(
            preferredAccountSubtitle(for: account),
            isEnabled: settingsManager.demoModeEnabled
        )
    }
}

private struct PreferredLibrariesView: View {
    @Environment(DependencyContainer.self) private var dependencies
    private var accountManager: AccountManager { dependencies.accountManager }
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    @State private var sourceKeys: [String] = []

    var body: some View {
        List {
            Section {
                ForEach(sourceKeys, id: \.self) { sourceKey in
                    let presentation = accountManager.sourcePresentation(for: sourceKey)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(presentation?.libraryName ?? "Music Library")
                        if let presentation {
                            Text("\(presentation.serverName) · \(presentation.accountName)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove { source, destination in
                    sourceKeys.move(fromOffsets: source, toOffset: destination)
                    settingsManager.updateMergingPreferences {
                        $0.replaceVisibleSourceOrder(sourceKeys)
                    }
                }
            } footer: {
                Text("Ensemble falls through to the next available library when a preferred source is unavailable.")
            }
        }
        .preferredLibrariesEditMode()
        .navigationTitle("Preferred Libraries")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            sourceKeys = settingsManager.mergingPreferences.ordered(
                accountManager.enabledSources().map(\.compositeKey),
                sourceKey: { $0 }
            )
        }
    }
}

private extension View {
    @ViewBuilder
    func preferredLibrariesEditMode() -> some View {
        #if os(iOS)
        environment(\.editMode, .constant(.active))
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct AppleMusicSourceDetailView: View {
    @Environment(DependencyContainer.self) private var dependencies
    private var accountManager: AccountManager { dependencies.accountManager }
    private var syncCoordinator: SyncCoordinator { dependencies.syncCoordinator }
    @Environment(\.dismiss) private var dismiss
    @State private var showingRemoveAlert = false
    @State private var isRemoving = false
    @State private var cleanupError: String?

    var body: some View {
        List {
            Section {
                HStack {
                    Text("Device")
                    Spacer()
                    Text("This Device")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Apple Music library data stays on this device and is managed by the Music app.")
            }

            Section {
                HStack {
                    Text("Library")
                    Spacer()
                    Text(syncStatusText)
                        .foregroundStyle(syncStatusColor)
                }

                if syncNeedsRetry {
                    Button("Retry Sync") {
                        syncCoordinator.refreshProviders()
                        Task {
                            await syncCoordinator.sync(source: .appleMusic)
                        }
                    }
                }
            } footer: {
                if let syncErrorMessage {
                    Text(syncErrorMessage)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button("Remove Source", role: .destructive) {
                    showingRemoveAlert = true
                }
                .disabled(isRemoving)
            } footer: {
                if let cleanupError {
                    Text(cleanupError)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Apple Music")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Remove Source", isPresented: $showingRemoveAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                isRemoving = true
                cleanupError = nil
                accountManager.setAppleMusicEnabled(false)
                syncCoordinator.refreshProviders()
                Task {
                    if await syncCoordinator.cleanupRemovedSource(.appleMusic) {
                        dismiss()
                    } else {
                        isRemoving = false
                        cleanupError = "Apple Music was removed, but its local data could not be fully cleared. Tap Remove Source to retry."
                    }
                }
            }
        } message: {
            Text("This removes Apple Music from Ensemble and clears its synced library data from this device.")
        }
    }

    private var syncStatusText: String {
        guard let syncStatus = syncCoordinator.sourceStatuses[.appleMusic]?.syncStatus else {
            return accountManager.isAppleMusicInitialSyncPending ? "Pending" : "Ready"
        }

        switch syncStatus {
        case .idle:
            return accountManager.isAppleMusicInitialSyncPending ? "Pending" : "Ready"
        case .syncing(let progress):
            return "Syncing \(Int(progress * 100))%"
        case .error:
            return "Failed"
        case .lastSynced:
            return "Up to Date"
        }
    }

    private var syncStatusColor: Color {
        guard let syncStatus = syncCoordinator.sourceStatuses[.appleMusic]?.syncStatus else {
            return .secondary
        }
        switch syncStatus {
        case .syncing:
            return EnsembleDesign.Color.accent
        case .error:
            return EnsembleDesign.Color.destructive
        case .idle, .lastSynced:
            return .secondary
        }
    }

    private var syncNeedsRetry: Bool {
        if case .syncing = syncCoordinator.sourceStatuses[.appleMusic]?.syncStatus {
            return false
        }
        return accountManager.isAppleMusicInitialSyncPending || syncErrorMessage != nil
    }

    private var syncErrorMessage: String? {
        guard case .error(let message) = syncCoordinator.sourceStatuses[.appleMusic]?.syncStatus else {
            return nil
        }
        return message
    }
}
#endif
