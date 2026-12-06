import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Profile photo and name, the connected music sources, and how their libraries combine.
struct ProfileSourcesView: View {
    @Environment(DependencyContainer.self) private var dependencies
    private var profileStore: UserProfileStore { dependencies.userProfileStore }
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    private var accountManager: AccountManager { dependencies.accountManager }
    private var syncCoordinator: SyncCoordinator { dependencies.syncCoordinator }

    @State private var showingNameEditor = false
    @State private var showingDeleteAlert = false
    @State private var accountToDelete: PlexAccountConfig?
    @State private var isAddingSource = false

    var body: some View {
        SettingsScreen(title: "Profile & Sources") {
            profileSection
            sourcesSection
            librarySettingsSection
        }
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
                                    message: "Some local data could not be fully cleared. Try clearing all library data from Privacy & Storage."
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
    }

    // MARK: - Sections

    private var profileSection: some View {
        SettingsSection {
            ProfileHeaderView(
                profileStore: profileStore,
                onEditName: { showingNameEditor = true }
            )
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    private var sourcesSection: some View {
        SettingsSection(
            "Music Sources",
            footer: accountManager.hasAnySources ? nil : "Add a music source account to access your libraries."
        ) {
            ForEach(accountManager.plexAccounts) { account in
                SettingsNavigationRow {
                    MusicSourceAccountDetailView(accountId: account.id, dependencies: dependencies)
                } label: {
                    MusicSourceAccountRow(
                        sourceType: .plex,
                        sourceName: "Plex",
                        subtitle: displayAccountIdentifier(for: account)
                    )
                }
                .contextMenu {
                    Button("Remove Account…", role: .destructive) {
                        accountToDelete = account
                        showingDeleteAlert = true
                    }
                }
            }
            #if os(iOS)
            .onDelete { indexSet in
                guard let index = indexSet.first else { return }
                let accounts = accountManager.plexAccounts
                guard accounts.indices.contains(index) else { return }
                accountToDelete = accounts[index]
                showingDeleteAlert = true
            }
            #endif

            #if os(iOS)
            if accountManager.isAppleMusicEnabled {
                SettingsNavigationRow {
                    AppleMusicSourceDetailView()
                } label: {
                    MusicSourceAccountRow(
                        sourceType: .appleMusic,
                        sourceName: "Apple Music",
                        subtitle: appleMusicStatus
                    )
                }
            }
            #endif

            // Navigate within the settings sheet rather than opening a second sheet.
            // iOS doesn't allow stacking sheets — the add-account sheet won't appear
            // while the settings sheet is already presented.
            SettingsNavigationRow(isActive: $isAddingSource) {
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
        }
    }

    private var librarySettingsSection: some View {
        SettingsSection {
            SettingsNavigationRow {
                MergingSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: "arrow.triangle.merge",
                    title: "Merging",
                    subtitle: "Combine copies found in more than one library",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            if accountManager.enabledSources().count >= 2 {
                SettingsNavigationRow {
                    PreferredLibrariesView()
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: EnsembleDesign.Icon.librarySelections,
                        title: "Preferred Libraries",
                        subtitle: "Which library plays when a song is in more than one",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
            }

            SettingsNavigationRow {
                SyncSettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.cloud,
                    title: "iCloud Sync",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }

            SettingsNavigationRow {
                ConnectionPolicySettingsView()
            } label: {
                EnsembleUtilityRowLabel(
                    iconSystemName: EnsembleDesign.Icon.secureConnection,
                    title: "Connection Security",
                    iconColor: EnsembleDesign.Color.primaryText
                )
            }
        }
    }

    // MARK: - Helpers

    /// Apple Music's sync status when there is one to report.
    private var appleMusicStatus: String? {
        guard let syncStatus = syncCoordinator.sourceStatuses[.appleMusic]?.syncStatus else {
            return accountManager.isAppleMusicInitialSyncPending ? "Sync Pending" : nil
        }

        switch syncStatus {
        case .syncing:
            return "Syncing"
        case .error:
            return "Sync Failed"
        case .idle where accountManager.isAppleMusicInitialSyncPending:
            return "Sync Pending"
        case .idle, .lastSynced:
            return nil
        }
    }

    private func allSources(for account: PlexAccountConfig) -> [MusicSourceIdentifier] {
        account.servers.flatMap { server in
            server.libraries.map { library in
                MusicSourceIdentifier(
                    type: .plex,
                    accountId: account.id,
                    serverId: server.id,
                    libraryId: library.key
                )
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
