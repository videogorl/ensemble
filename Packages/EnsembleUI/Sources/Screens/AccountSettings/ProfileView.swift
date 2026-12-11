import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Settings root: the profile summary, appearance, and links to each settings area.
/// Rendered as an inset-grouped list on iOS and as quiet cards in the macOS window.
public struct ProfileView: View {
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    private var profileStore: UserProfileStore { dependencies.userProfileStore }
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    private var accountManager: AccountManager { dependencies.accountManager }

    @State private var showingPrivacyStorage = false
    @ScaledMetric(relativeTo: .body) private var avatarDimension: CGFloat = 60
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init() {}

    public var body: some View {
        content
            .miniPlayerBottomSpacing()
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle("Settings")
            .navigationDestination(isPresented: $showingPrivacyStorage) {
                PrivacyStorageSettingsView()
            }
            .onAppear(perform: applyStorageRouteIfNeeded)
            .onChange(of: navigationCoordinator.pendingSettingsStorageRoute) { _ in
                applyStorageRouteIfNeeded()
            }
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        EnsembleUtilityScreenScaffold { sections }
        #else
        List { sections }
            #if !os(tvOS)
            .listStyle(.insetGrouped)
            #endif
        #endif
    }

    @ViewBuilder
    private var sections: some View {
        SettingsSection {
            SettingsNavigationRow {
                ProfileSourcesView()
            } label: {
                profileRowLabel
            }
            .accessibilityIdentifier("settings.profileAndSources")
        }

        SettingsSection(
            "Appearance",
            footer:
                "Aurora also appears over Artwork, Color, and Artist in Now Playing. Live effects require a supported source."
        ) {
            #if !os(tvOS)
            appAccentSourceRow
            #endif
            accentColorRow
            SettingsNavigationRow {
                NowPlayingActionsSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.trackActionsCircle,
                    title: "Now Playing",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }
            nowPlayingBackgroundRow
        }

        SettingsSection {
            SettingsNavigationRow {
                AudioQualitySettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.waveform,
                    title: "Audio Quality",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            SettingsNavigationRow {
                PlaybackSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: "play.circle",
                    title: "Playback",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }
        }

        SettingsSection {
            SettingsNavigationRow {
                PrivacyStorageSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: "hand.raised",
                    title: "Privacy & Storage",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            SettingsNavigationRow {
                AboutSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.info,
                    title: "About & Help",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }
        }
    }

    // MARK: - Profile

    private var profileRowLabel: some View {
        // At accessibility text sizes the avatar sits above the text so the name gets the full width.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: EnsembleScaffold.UtilityRow.rowSpacing))
            : AnyLayout(HStackLayout(spacing: TrackListLayoutMetrics.rowInterItemSpacing))
        return layout {
            ProfileAvatar(profileStore: profileStore, dimension: avatarDimension)

            VStack(alignment: .leading, spacing: EnsembleScaffold.UtilityRow.textSpacing) {
                if let name = profileStore.profile.displayName {
                    Text(name)
                        .font(EnsembleDesign.Typography.rowPrimary.weight(.semibold))
                } else {
                    Text("Set Your Name")
                        .font(EnsembleDesign.Typography.rowPrimary.weight(.semibold))
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                }

                Text(sourcesSummary)
                    .font(EnsembleDesign.Typography.rowSecondary)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
            #if !os(tvOS)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            #endif
        }
        .padding(.vertical, EnsembleScaffold.UtilityRow.subtleVerticalPadding)
    }

    private var sourcesSummary: String {
        switch accountManager.enabledSources().count {
        case 0: accountManager.hasAnySources ? "No libraries enabled" : "Add a music source"
        case 1: "1 source"
        case let count: "\(count) sources"
        }
    }

    // MARK: - Appearance

    #if !os(tvOS)
    private var appAccentSourceRow: some View {
        @Bindable var settings = settingsManager
        return SettingsRow {
            Picker("App color follows…", selection: $settings.appAccentSource) {
                #if os(macOS)
                Text("System").tag(AppAccentSource.system)
                #endif
                Text("Chosen Color").tag(AppAccentSource.chosenColor)
                Text("Now Playing").tag(AppAccentSource.nowPlaying)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings.appAccentSource")
        }
    }
    #endif

    private var accentColorRow: some View {
        SettingsRow {
            HStack(spacing: 0) {
                ForEach(AppAccentColor.allCases) { colorOption in
                    let isSelected = settingsManager.accentColor == colorOption
                    Button {
                        settingsManager.setAccentColor(colorOption)
                    } label: {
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
                                        lineWidth: isSelected
                                            ? EnsembleScaffold.ProfileHeader.accentSwatchSelectionLineWidth
                                            : 0
                                    )
                                    .frame(
                                        width: EnsembleScaffold.ProfileHeader.accentSwatchSelectionDimension,
                                        height: EnsembleScaffold.ProfileHeader.accentSwatchSelectionDimension
                                    )
                            )
                            .frame(maxWidth: .infinity, minHeight: Self.swatchHitHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(colorOption.rawValue.capitalized)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    #if os(iOS)
    private static let swatchHitHeight: CGFloat = 44
    #else
    private static let swatchHitHeight = EnsembleScaffold.ProfileHeader.accentSwatchSelectionDimension
    #endif

    /// The Now Playing backdrop, derived from the aurora and visualizer settings.
    private enum NowPlayingBackground: Hashable {
        case artwork
        case aurora
        case visualizer(VisualizerStyle)
    }

    private var nowPlayingBackground: Binding<NowPlayingBackground> {
        Binding(
            get: {
                if settingsManager.visualizerEnabled {
                    return .visualizer(settingsManager.visualizerStyle)
                }
                return settingsManager.auroraVisualizationEnabled ? .aurora : .artwork
            },
            set: { choice in
                switch choice {
                case .artwork:
                    settingsManager.auroraVisualizationEnabled = false
                    settingsManager.visualizerEnabled = false
                case .aurora:
                    settingsManager.auroraVisualizationEnabled = true
                    settingsManager.visualizerEnabled = false
                case .visualizer(let style):
                    settingsManager.visualizerStyle = style
                    settingsManager.visualizerEnabled = true
                }
            }
        )
    }

    private var nowPlayingBackgroundRow: some View {
        SettingsRow {
            Picker(selection: nowPlayingBackground) {
                Text("Artwork").tag(NowPlayingBackground.artwork)
                Text("Aurora").tag(NowPlayingBackground.aurora)
                Section("Spectrum") {
                    ForEach(VisualizerStyle.allCases) { style in
                        Text(style.title).tag(NowPlayingBackground.visualizer(style))
                    }
                }
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.aurora,
                    title: "Ambient Effects",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }
            #if os(iOS)
            .pickerStyle(.menu)
            #endif
        }
    }

    // MARK: - Automation

    /// `surface=profile-storage`, at launch or by deep link, pushes Privacy & Storage.
    private func applyStorageRouteIfNeeded() {
        guard navigationCoordinator.pendingSettingsStorageRoute else { return }
        navigationCoordinator.pendingSettingsStorageRoute = false
        showingPrivacyStorage = true
        UserJourneyLogger.log(
            context: "automation",
            event: "profileRoute",
            details: ["target": "privacy-storage"]
        )
    }
}

struct PreferredLibrariesView: View {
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
struct AppleMusicSourceDetailView: View {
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
