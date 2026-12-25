import AsyncAlgorithms
import EnsembleAPI
import EnsembleDomain
import EnsembleSupport
import Foundation

/// Whether the persisted source configuration was read authoritatively.
public enum AccountCredentialLoadState: Equatable, Sendable {
    case loading
    case loaded
    case unavailable
}

/// Provider-neutral source identities that affect shared browse and playback state.
public struct SourceConfigurationSnapshot: Equatable, Sendable {
    public let configuredSources: [MusicSourceIdentifier]
    public let enabledSources: [MusicSourceIdentifier]
    public let enabledSourceKeys: Set<String>
    public let authoritativeSourceTypes: [MusicSourceType]
    public let hasAnySources: Bool
    /// Whether every supported provider's configuration has settled.
    public let isAuthoritative: Bool

    public init(
        configuredSources: [MusicSourceIdentifier],
        enabledSources: [MusicSourceIdentifier],
        authoritativeSourceTypes: [MusicSourceType],
        hasAnySources: Bool,
        isAuthoritative: Bool
    ) {
        self.configuredSources = configuredSources
        self.enabledSources = enabledSources
        self.enabledSourceKeys = Set(enabledSources.map(\.compositeKey))
        self.authoritativeSourceTypes = authoritativeSourceTypes.sorted { $0.rawValue < $1.rawValue }
        self.hasAnySources = hasAnySources
        self.isAuthoritative = isAuthoritative
    }

    /// Whether this snapshot can enforce enablement for an item's provider.
    /// Missing or malformed ownership waits for full configuration authority.
    public func isAuthoritative(for sourceKey: String?) -> Bool {
        guard let sourceType = MediaSourceIdentity.sourceType(from: sourceKey) else {
            return isAuthoritative
        }
        return authoritativeSourceTypes.contains(sourceType)
    }

    /// Keeps valid enabled items and provisionally keeps valid items whose provider is unresolved.
    public func shouldPreserveSourceKey(_ sourceKey: String?) -> Bool {
        guard MediaSourceIdentity.parse(sourceKey) != nil else { return false }
        guard isAuthoritative(for: sourceKey) else { return true }
        return MediaSourceIdentity.isEnabledSourceKey(sourceKey, within: enabledSourceKeys)
    }
}

/// Manages connected music source accounts (Plex, future Apple Music, etc.)
@MainActor
@Observable
public final class AccountManager {
    struct AppleMusicSetupState: Equatable {
        let isEnabled: Bool
        let isInitialSyncPending: Bool
    }

    private struct AccountLoadResult: Sendable {
        var accounts: [PlexAccountConfig]?
        var markMigrationComplete = false
        var hasUnreadablePayload = false
    }

    private typealias LibraryFlagEntry = EnsembleLibraryFlagEntry

    public struct ServerPlaylistCleanup: Hashable, Sendable {
        public let accountId: String
        public let serverId: String

        public init(accountId: String, serverId: String) {
            self.accountId = accountId
            self.serverId = serverId
        }
    }

    public struct LibraryFlagApplicationResult: Sendable {
        public let enabledSources: [MusicSourceIdentifier]
        public let disabledSources: [MusicSourceIdentifier]
        public let serversNeedingPlaylistCleanup: [ServerPlaylistCleanup]

        public init(
            enabledSources: [MusicSourceIdentifier] = [],
            disabledSources: [MusicSourceIdentifier] = [],
            serversNeedingPlaylistCleanup: [ServerPlaylistCleanup] = []
        ) {
            self.enabledSources = enabledSources
            self.disabledSources = disabledSources
            self.serversNeedingPlaylistCleanup = serversNeedingPlaylistCleanup
        }

        public var hasChanges: Bool {
            !enabledSources.isEmpty || !disabledSources.isEmpty || !serversNeedingPlaylistCleanup.isEmpty
        }
    }

    public private(set) var plexAccounts: [PlexAccountConfig] = [] {
        didSet {
            recordPlexSourceConfigurationChanges(from: oldValue, to: plexAccounts)
            reconcileAPIClients(previousAccounts: oldValue, previousPolicy: connectionPolicy)
            connectionPolicy = AllowInsecureConnectionsPolicy.storedPreference()
            publishSnapshot()
        }
    }
    public private(set) var isAppleMusicEnabled: Bool {
        didSet {
            guard isAppleMusicEnabled != oldValue else { return }
            advanceSourceConfigurationRevision(forSourceKey: MusicSourceIdentifier.appleMusic.compositeKey)
            publishSnapshot()
        }
    }
    public private(set) var isAppleMusicInitialSyncPending: Bool {
        didSet { publishSnapshot() }
    }
    public private(set) var isAwaitingCloudSources = false {
        didSet { publishSnapshot() }
    }
    private var hasUnreadableStoredAccounts = false
    /// Distinguishes a valid empty Keychain from a Keychain access failure.
    public private(set) var credentialLoadState: AccountCredentialLoadState = .loading {
        didSet { publishSnapshot() }
    }

    /// Emits once initially and when configured or enabled source identities change.
    /// The accounts and source state other services and views watch.
    public struct Snapshot: Equatable, Sendable {
        public var plexAccounts: [PlexAccountConfig]
        public var isAppleMusicEnabled: Bool
        public var isAppleMusicInitialSyncPending: Bool
        public var isAwaitingCloudSources: Bool
        public var credentialLoadState: AccountCredentialLoadState
        public var sourceConfiguration: SourceConfigurationSnapshot {
            AccountManager.makeSourceConfigurationSnapshot(
                plexAccounts: plexAccounts,
                isAppleMusicEnabled: isAppleMusicEnabled,
                credentialLoadState: credentialLoadState,
                isAwaitingCloudSources: isAwaitingCloudSources
            )
        }
    }

    public var snapshot: Snapshot {
        Snapshot(
            plexAccounts: plexAccounts,
            isAppleMusicEnabled: isAppleMusicEnabled,
            isAppleMusicInitialSyncPending: isAppleMusicInitialSyncPending,
            isAwaitingCloudSources: isAwaitingCloudSources,
            credentialLoadState: credentialLoadState
        )
    }
    @ObservationIgnored private let broadcast = Broadcast<Snapshot>()
    @ObservationIgnored private var publishedSnapshot: Snapshot?

    /// The current snapshot, then each change.
    public func snapshots() -> AsyncStream<Snapshot> {
        broadcast.stream(startingWith: snapshot)
    }

    /// The current source configuration, then each change.
    public func sourceConfigurations() -> AsyncRemoveDuplicatesSequence<AsyncMapSequence<AsyncStream<Snapshot>, SourceConfigurationSnapshot>> {
        snapshots().map(\.sourceConfiguration).removeDuplicates()
    }

    private func publishSnapshot() {
        let current = snapshot
        guard current != publishedSnapshot else { return }
        publishedSnapshot = current
        broadcast.send(current)
    }

    public var sourceConfigurationSnapshot: SourceConfigurationSnapshot {
        Self.makeSourceConfigurationSnapshot(
            plexAccounts: plexAccounts,
            isAppleMusicEnabled: isAppleMusicEnabled,
            credentialLoadState: credentialLoadState,
            isAwaitingCloudSources: isAwaitingCloudSources
        )
    }

    /// Whether cached data may be filtered against the current configured sources.
    public var isSourceConfigurationAuthoritative: Bool {
        credentialLoadState == .loaded && !isAwaitingCloudSources
    }

    private let keychain: KeychainServiceProtocol
    private struct CachedClient {
        let accountId: String
        let serverId: String
        let client: PlexAPIClient
        var revision: UInt64 = 0
        var wakeTask: Task<Void, Never>?
    }
    private struct ResourceRefresh {
        let id = UUID()
        let authToken: String
        let task: Task<[PlexDevice], Error>
    }
    private let networkMonitor: NetworkMonitor?
    private let urlSession: URLSession?
    private var connectionPolicy = AllowInsecureConnectionsPolicy.storedPreference()
    private var apiClientCache: [String: CachedClient] = [:]
    private var resourceRefreshTasks: [String: ResourceRefresh] = [:]
    private var resourceRefreshDates: [String: [String: Date]] = [:]
    private var syncedLibraryFlagEntries: [String: LibraryFlagEntry] = [:]
    private var libraryFlagModifiedAt: [String: TimeInterval]
    private var accountLoadTask: Task<AccountLoadResult, Never>?
    private var accountLoadGeneration = 0
    private var nextSourceConfigurationRevision: UInt64 = 0
    private var sourceConfigurationRevisions: [String: UInt64] = [:]
    private static let accountLoadTimeout: Duration = .seconds(1)
    nonisolated private static let authMigrationVersionKey = "plex_auth_migration_version"
    nonisolated private static let authMigrationVersion = 2
    private static let libraryFlagModifiedAtKey = "sync.libraryFlagModifiedAt"
    private static let appleMusicEnabledKey = "sources.appleMusic.enabled"
    private static let appleMusicInitialSyncPendingKey = "sources.appleMusic.initialSyncPending"

    @ObservationIgnored private let libraryChanges: LibraryChanges?
    @ObservationIgnored private var policySubscription: StreamSubscription?

    public init(
        keychain: KeychainServiceProtocol,
        networkMonitor: NetworkMonitor? = nil,
        urlSession: URLSession? = nil,
        libraryChanges: LibraryChanges? = nil,
        settingsManager: SettingsManager? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.keychain = keychain
        self.networkMonitor = networkMonitor
        self.urlSession = urlSession
        self.libraryFlagModifiedAt = Self.loadLibraryFlagModifiedAt()
        #if os(iOS) || os(tvOS)
        let appleMusicSetupState = Self.loadAppleMusicSetupState()
        self.isAppleMusicEnabled = appleMusicSetupState.isEnabled
        self.isAppleMusicInitialSyncPending = appleMusicSetupState.isInitialSyncPending
        #else
        self.isAppleMusicEnabled = false
        self.isAppleMusicInitialSyncPending = false
        #endif
        // Re-resolve existing clients as soon as the connection policy setting changes;
        // client reads also pick the policy up lazily.
        policySubscription = settingsManager?.snapshots()
            .map(\.allowInsecureConnectionsPolicy)
            .removeDuplicates()
            .dropFirst()
            .observe(self) { manager, _ in manager.connectionPolicyDidChange() }
        networkMonitor?.onRoutingChanged = { [weak self] in
            self?.networkConditionsDidChange()
        }
    }

    // MARK: - Load / Save

    public func loadAccounts() {
        cancelPendingAccountLoad()
        applyAccountLoadResult(Self.readAccountLoadResult(keychain: keychain))
    }

    /// macOS startup path. Keychain Services can block while the login keychain
    /// is locked or awaiting authorization, so never perform this read on the UI thread.
    public func loadAccountsAsync() async {
        if credentialLoadState == .unavailable {
            cancelPendingAccountLoad()
        }

        if accountLoadTask == nil {
            credentialLoadState = .loading
            let keychain = self.keychain
            accountLoadGeneration += 1
            let generation = accountLoadGeneration
            let task = Task.detached(priority: .userInitiated) {
                Self.readAccountLoadResult(keychain: keychain)
            }
            accountLoadTask = task
        }

        guard let task = accountLoadTask else { return }
        let generation = accountLoadGeneration
        let (finished, signal) = AsyncStream.makeStream(of: Void.self)
        // Every waiter applies the result; whichever runs first clears `accountLoadTask`.
        // A result arriving after the deadline is still applied.
        Task { [weak self] in
            let result = await task.value
            if let self, self.accountLoadGeneration == generation, self.accountLoadTask != nil {
                self.accountLoadTask = nil
                self.applyAccountLoadResult(result)
            }
            signal.yield()
        }
        let deadline = Task {
            try? await Task.sleep(for: Self.accountLoadTimeout)
            signal.yield()
        }
        await finished.first { _ in true }
        deadline.cancel()

        guard accountLoadTask != nil, !Task.isCancelled else { return }
        credentialLoadState = .unavailable
        EnsembleLogger.error("AccountManager: credential read timed out; preserving cached source data")
    }

    private func cancelPendingAccountLoad() {
        accountLoadGeneration += 1
        accountLoadTask?.cancel()
        accountLoadTask = nil
    }

    private func applyAccountLoadResult(_ result: AccountLoadResult) {
        hasUnreadableStoredAccounts = result.hasUnreadablePayload
        guard let accounts = result.accounts else {
            credentialLoadState = .unavailable
            EnsembleLogger.error("AccountManager: credentials unavailable; preserving cached source data")
            return
        }

        if result.markMigrationComplete {
            UserDefaults.standard.set(Self.authMigrationVersion, forKey: Self.authMigrationVersionKey)
        }
        plexAccounts = accounts
        credentialLoadState = .loaded
        _ = enforceAuthTokenPolicy()
    }

    private nonisolated static func readAccountLoadResult(
        keychain: KeychainServiceProtocol
    ) -> AccountLoadResult {
        let defaults = UserDefaults.standard
        let previousVersion = defaults.object(forKey: authMigrationVersionKey) as? Int
        do {
            let json = try keychain.get(KeychainKey.plexAccounts)
            let decoded = json.map { try? JSONDecoder().decode([PlexAccountConfig].self, from: Data($0.utf8)) } ?? []
            guard let accounts = decoded, Set(accounts.map(\.id)).count == accounts.count else {
                return AccountLoadResult(hasUnreadablePayload: true)
            }
            if let previousVersion, previousVersion < authMigrationVersion, json != nil {
                try keychain.delete(KeychainKey.plexAccounts)
                return AccountLoadResult(accounts: [], markMigrationComplete: true)
            }
            return AccountLoadResult(
                accounts: accounts, markMigrationComplete: (previousVersion ?? 0) < authMigrationVersion)
        } catch {
            return AccountLoadResult()
        }
    }

    /// Tracks whether first-connect source hydration is still waiting on iCloud.
    public func setAwaitingCloudSources(_ awaiting: Bool) {
        guard isAwaitingCloudSources != awaiting else { return }
        isAwaitingCloudSources = awaiting
    }

    private func storeAccounts(_ accounts: [PlexAccountConfig], replacingUnreadable: Bool = false) -> Bool {
        guard credentialLoadState == .loaded || replacingUnreadable else { return false }
        do {
            let json = String(decoding: try JSONEncoder().encode(accounts), as: UTF8.self)
            try keychain.save(json, forKey: KeychainKey.plexAccounts)
            plexAccounts = accounts
            if replacingUnreadable {
                hasUnreadableStoredAccounts = false
                credentialLoadState = .loaded
            }
            return true
        } catch {
            EnsembleLogger.error("AccountManager: could not save Plex credentials")
            return false
        }
    }

    private func publishAccountChange(
        syncCredentials: Bool = true,
        replacingUnreadableRemote: Bool = false,
        excludingRemote: (SyncableAccountCredential) -> Bool = { _ in false }
    ) {
        libraryChanges?.send(.catalogChanged)
        if syncCredentials {
            _ = pushSyncCredentials(
                replacingUnreadableRemote: replacingUnreadableRemote, excludingRemote: excludingRemote)
        }
    }

    // MARK: - iCloud Keychain Sync

    /// Callback invoked when synced credentials arrive with new account IDs
    /// not present locally. DependencyContainer wires this to account discovery.
    public var onNewAccountsFromSync: (([SyncableAccountCredential]) -> Void)?

    private func removedAccountTokens() throws -> [String: String] {
        guard let json = try keychain.get(KeychainKey.removedPlexAccountTokens) else { return [:] }
        return try JSONDecoder().decode([String: String].self, from: Data(json.utf8))
    }

    private func setRemovedAccountToken(_ token: String?, for id: String) throws {
        var tokens = try removedAccountTokens()
        guard tokens[id] != token else { return }
        tokens[id] = token
        let json = String(decoding: try JSONEncoder().encode(tokens), as: UTF8.self)
        try keychain.save(json, forKey: KeychainKey.removedPlexAccountTokens)
    }

    private func pushSyncCredentials(
        replacingUnreadableRemote: Bool = false,
        excludingRemote: (SyncableAccountCredential) -> Bool = { _ in false }
    ) -> Bool {
        guard credentialLoadState == .loaded else { return false }
        do {
            let local = canonicalSyncCredentials()
            let localIDs = Set(local.map(\.accountId))
            let removedTokens = try removedAccountTokens()
            let remote: [SyncableAccountCredential]
            do {
                remote = try readSyncedCredentials() ?? []
            } catch is DecodingError where replacingUnreadableRemote {
                remote = []
            }
            let undiscovered = remote.filter {
                !localIDs.contains($0.accountId) && removedTokens[$0.accountId] != $0.authToken
                    && !excludingRemote($0)
            }
            let credentials = (local + undiscovered).sorted { $0.accountId < $1.accountId }
            let json = String(decoding: try JSONEncoder().encode(credentials), as: UTF8.self)
            try keychain.saveSynchronizable(json, forKey: KeychainKey.plexAccountsSync)
            return true
        } catch {
            EnsembleLogger.error("AccountManager: could not read or save iCloud Plex credentials")
            return false
        }
    }

    /// Whether iCloud Keychain already contains a non-empty synced account payload.
    public func hasSyncedCloudCredentials() -> Bool {
        guard let synced = try? readSyncedCredentials() else { return false }
        return !synced.isEmpty
    }

    /// Seed iCloud Keychain from local accounts when this device is the first sync participant.
    @discardableResult
    public func seedCloudSyncCredentialsFromLocal() -> Bool {
        guard !plexAccounts.isEmpty else { return false }
        return pushSyncCredentials()
    }

    /// Pull credentials from iCloud Keychain and compare them against local accounts.
    /// Returns remote credentials that need discovery or re-discovery on this device.
    public func pullSyncCredentials() -> [SyncableAccountCredential] {
        guard let synced = try? readSyncedCredentials(), let removedTokens = try? removedAccountTokens() else {
            return []
        }

        let localAccountsById = Dictionary(uniqueKeysWithValues: plexAccounts.map { ($0.id, $0) })
        return synced.filter { credential in
            guard let localAccount = localAccountsById[credential.accountId] else {
                return removedTokens[credential.accountId] != credential.authToken
            }
            return requiresSyncReconciliation(localAccount: localAccount, remoteCredential: credential)
        }
    }

    // MARK: - Library Flags Sync

    /// Export library enabled flags as a JSON-serializable dictionary.
    /// Key format: "accountId:serverId:libraryKey" → Bool
    public func exportLibraryFlags() -> Data? {
        var flags: [String: Bool] = [:]
        for account in plexAccounts {
            for server in account.servers {
                for library in server.libraries {
                    let key = "\(account.id):\(server.id):\(library.key)"
                    flags[key] = library.isEnabled
                }
            }
        }

        guard !shouldSuppressLibraryFlagsDuringFirstConnect(flags) else {
            EnsembleLogger.debug("Sync library flags: skipped local export while first-connect source discovery is unsettled")
            return nil
        }

        let entries = flags.keys.sorted().map { key in
            LibraryFlagEntry(
                key: key,
                isEnabled: flags[key] ?? false,
                updatedAt: libraryFlagModifiedAt(for: key)
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(entries)
    }

    /// Apply synced library flags from iCloud KVS.
    /// Stores the latest remote flag map even if the matching libraries do not exist yet.
    /// Returns a change-set so callers can trigger cleanup and refresh side effects.
    @discardableResult
    public func applyLibraryFlags(_ data: Data) -> LibraryFlagApplicationResult {
        guard let entriesByKey = decodeLibraryFlagEntries(from: data) else {
            return LibraryFlagApplicationResult()
        }
        let flags = entriesByKey.mapValues(\.isEnabled)

        guard !shouldSuppressLibraryFlagsDuringFirstConnect(flags) else {
            EnsembleLogger.debug("Sync library flags: ignored empty/all-disabled remote payload while first-connect source discovery is unsettled")
            return LibraryFlagApplicationResult()
        }

        guard !shouldSuppressAllDisabledRemoteLibraryFlags(entriesByKey) else {
            EnsembleLogger.info(
                "Sync library flags: ignored all-disabled remote payload while local libraries are enabled"
            )
            return LibraryFlagApplicationResult()
        }

        syncedLibraryFlagEntries = entriesByKey

        guard credentialLoadState == .loaded else { return LibraryFlagApplicationResult() }
        var updatedAccounts = plexAccounts
        var appliedEntries: [LibraryFlagEntry] = []
        var enabledSources: [MusicSourceIdentifier] = []
        var disabledSources: [MusicSourceIdentifier] = []
        var serversNeedingPlaylistCleanup = Set<ServerPlaylistCleanup>()

        for i in plexAccounts.indices {
            for j in plexAccounts[i].servers.indices {
                let server = plexAccounts[i].servers[j]
                var updatedLibraries = server.libraries
                var serverChanged = false
                let hadEnabledLibrariesBefore = server.libraries.contains(where: \.isEnabled)

                for k in updatedLibraries.indices {
                    let key = libraryFlagKey(
                        accountId: plexAccounts[i].id,
                        serverId: server.id,
                        libraryKey: updatedLibraries[k].key
                    )
                    guard let remoteEntry = entriesByKey[key] else { continue }
                    guard shouldApplyRemoteLibraryFlag(remoteEntry) else {
                        EnsembleLogger.debug(
                            "Sync library flags: ignored stale remote flag for \(key)"
                        )
                        continue
                    }

                    appliedEntries.append(remoteEntry)

                    let sourceId = MusicSourceIdentifier(
                        type: .plex,
                        accountId: plexAccounts[i].id,
                        serverId: server.id,
                        libraryId: updatedLibraries[k].key
                    )

                    guard updatedLibraries[k].isEnabled != remoteEntry.isEnabled else {
                        if !remoteEntry.isEnabled {
                            disabledSources.append(sourceId)
                        }
                        continue
                    }

                    if remoteEntry.isEnabled {
                        enabledSources.append(sourceId)
                    } else {
                        disabledSources.append(sourceId)
                    }
                    updatedLibraries[k] = PlexLibraryConfig(
                        id: updatedLibraries[k].id,
                        key: updatedLibraries[k].key,
                        title: updatedLibraries[k].title,
                        isEnabled: remoteEntry.isEnabled,
                        allowSync: updatedLibraries[k].allowSync,
                        trackCount: updatedLibraries[k].trackCount
                    )
                    serverChanged = true
                }

                if serverChanged {
                    let hasEnabledLibrariesAfter = updatedLibraries.contains(where: \.isEnabled)
                    if hadEnabledLibrariesBefore && !hasEnabledLibrariesAfter {
                        serversNeedingPlaylistCleanup.insert(
                            ServerPlaylistCleanup(
                                accountId: plexAccounts[i].id,
                                serverId: server.id
                            )
                        )
                    }
                    var updatedServers = updatedAccounts[i].servers
                    updatedServers[j] = server.replacing(libraries: updatedLibraries)
                    updatedAccounts[i] = updatedAccounts[i].replacing(servers: updatedServers)
                }
            }
        }

        if updatedAccounts != plexAccounts, !storeAccounts(updatedAccounts) {
            return LibraryFlagApplicationResult()
        }
        for entry in appliedEntries {
            recordRemoteLibraryFlagTimestamp(entry)
        }

        return LibraryFlagApplicationResult(
            enabledSources: enabledSources,
            disabledSources: disabledSources,
            serversNeedingPlaylistCleanup: Array(serversNeedingPlaylistCleanup)
        )
    }

    /// Apply the most recently received synced library flags to a discovered account
    /// before it is persisted locally. This preserves remote library selection across
    /// first-connect flows where account discovery finishes after the KVS payload arrives.
    public func applyingSyncedLibraryFlags(to account: PlexAccountConfig) -> PlexAccountConfig {
        guard !syncedLibraryFlagEntries.isEmpty else { return account }

        let existingLibrariesByKey = localLibrariesByFlagKey(for: account.id)

        let updatedServers = account.servers.map { server in
            let updatedLibraries = server.libraries.map { library in
                let key = libraryFlagKey(accountId: account.id, serverId: server.id, libraryKey: library.key)
                guard let remoteEntry = syncedLibraryFlagEntries[key] else { return library }
                guard shouldApplyCachedRemoteLibraryFlag(remoteEntry, existingLibrary: existingLibrariesByKey[key]) else {
                    return library
                }
                guard library.isEnabled != remoteEntry.isEnabled else { return library }
                return PlexLibraryConfig(
                    id: library.id,
                    key: library.key,
                    title: library.title,
                    isEnabled: remoteEntry.isEnabled,
                    allowSync: library.allowSync,
                    trackCount: library.trackCount
                )
            }
            return server.replacing(libraries: updatedLibraries)
        }

        return account.replacing(servers: updatedServers)
    }

    /// Apply the library selection embedded in synced source credentials.
    /// This is a bootstrap fallback for new devices before the dedicated KVS
    /// library-flags payload has arrived.
    public func applyingCredentialLibrarySelection(
        to account: PlexAccountConfig,
        credential: SyncableAccountCredential
    ) -> PlexAccountConfig {
        var credentialFlags: [String: Bool] = [:]
        for server in credential.servers {
            for library in server.libraries {
                let key = libraryFlagKey(
                    accountId: credential.accountId,
                    serverId: server.serverId,
                    libraryKey: library.key
                )
                credentialFlags[key] = library.isEnabled
            }
        }

        guard !credentialFlags.isEmpty else { return account }

        let updatedServers = account.servers.map { server in
            let updatedLibraries = server.libraries.map { library in
                let key = libraryFlagKey(accountId: account.id, serverId: server.id, libraryKey: library.key)
                guard let credentialEnabled = credentialFlags[key] else { return library }
                guard library.isEnabled != credentialEnabled else { return library }
                return PlexLibraryConfig(
                    id: library.id,
                    key: library.key,
                    title: library.title,
                    isEnabled: credentialEnabled,
                    allowSync: library.allowSync,
                    trackCount: library.trackCount
                )
            }
            return server.replacing(libraries: updatedLibraries)
        }

        return account.replacing(servers: updatedServers)
    }

    // MARK: - Account Management

    @discardableResult
    public func addPlexAccount(_ account: PlexAccountConfig, fromCloudSync: Bool = false) -> Bool {
        if credentialLoadState != .loaded, accountLoadTask == nil { loadAccounts() }
        let replacesUnreadable = hasUnreadableStoredAccounts && !fromCloudSync
        guard credentialLoadState == .loaded || replacesUnreadable else { return false }
        let resolvedAccount = applyingSyncedLibraryFlags(to: preservingExistingConfiguration(in: account))
        guard !plexAccounts.contains(resolvedAccount) else { return true }
        guard
            storeAccounts(
                plexAccounts.filter { $0.id != resolvedAccount.id } + [resolvedAccount],
                replacingUnreadable: replacesUnreadable)
        else { return false }
        if !fromCloudSync { try? setRemovedAccountToken(nil, for: resolvedAccount.id) }
        publishAccountChange(syncCredentials: !fromCloudSync, replacingUnreadableRemote: true)
        return true
    }

    #if DEBUG && targetEnvironment(simulator)
    /// The fixture's sources, in memory only: nothing is written to the Keychain or the defaults, so a later
    /// launch of this simulator does not find them (see `AutomationFixture`).
    func installFixtureSources(plex account: PlexAccountConfig) {
        credentialLoadState = .loaded
        plexAccounts = [account]
        isAppleMusicEnabled = true
        isAppleMusicInitialSyncPending = false
    }
    #endif

    @discardableResult
    public func removePlexAccount(id: String) -> Bool {
        guard let account = plexAccounts.first(where: { $0.id == id }) else { return true }
        do {
            try setRemovedAccountToken(account.authToken, for: id)
        } catch {
            EnsembleLogger.error("AccountManager: could not record a Plex account removal")
            return false
        }
        guard storeAccounts(plexAccounts.filter { $0.id != id }) else {
            try? setRemovedAccountToken(nil, for: id)
            return false
        }
        publishAccountChange(excludingRemote: { $0.accountId == id })
        return true
    }

    public func updatePlexAccount(_ account: PlexAccountConfig) {
        let resolvedAccount = applyingSyncedLibraryFlags(to: account)
        guard let index = plexAccounts.firstIndex(where: { $0.id == resolvedAccount.id }),
            plexAccounts[index] != resolvedAccount
        else { return }
        var accounts = plexAccounts
        accounts[index] = resolvedAccount
        if storeAccounts(accounts) { publishAccountChange() }
    }

    public func removeMusicSource(_ sourceId: MusicSourceIdentifier) {
        if sourceId.type == .appleMusic {
            setAppleMusicEnabled(false)
            return
        }
        setLibraryEnabled(
            accountId: sourceId.accountId,
            serverId: sourceId.serverId,
            libraryKey: sourceId.libraryId,
            isEnabled: false
        )
    }

    /// Updates enabled state for a single server library in an account.
    @discardableResult
    public func setLibraryEnabled(
        accountId: String,
        serverId: String,
        libraryKey: String,
        isEnabled: Bool
    ) -> Bool {
        guard let accountIndex = plexAccounts.firstIndex(where: { $0.id == accountId }),
              let serverIndex = plexAccounts[accountIndex].servers.firstIndex(where: { $0.id == serverId }),
              let libraryIndex = plexAccounts[accountIndex].servers[serverIndex].libraries.firstIndex(where: { $0.key == libraryKey }) else {
            return false
        }

        let account = plexAccounts[accountIndex]
        let server = account.servers[serverIndex]
        let library = server.libraries[libraryIndex]

        guard library.isEnabled != isEnabled else {
            return true
        }

        var updatedLibraries = server.libraries
        updatedLibraries[libraryIndex] = PlexLibraryConfig(
            id: library.id,
            key: library.key,
            title: library.title,
            isEnabled: isEnabled,
            allowSync: library.allowSync,
            trackCount: library.trackCount
        )
        var updatedServers = account.servers
        updatedServers[serverIndex] = server.replacing(libraries: updatedLibraries)
        var accounts = plexAccounts
        accounts[accountIndex] = account.replacing(servers: updatedServers)
        guard storeAccounts(accounts) else { return false }
        recordLocalLibraryFlagMutation(accountId: accountId, serverId: serverId, libraryKey: libraryKey)

        let sourceId = MusicSourceIdentifier(
            type: .plex,
            accountId: accountId,
            serverId: serverId,
            libraryId: libraryKey
        )
        EnsembleLogger.info(
            "AccountManager: library selection changed source=\(sourceId.compositeKey) enabled=\(isEnabled)"
        )

        publishAccountChange()
        return true
    }

    /// Monotonic identity for one configured source. Removing and re-adding the
    /// same composite key produces a new value so older provider work can be discarded.
    public func sourceConfigurationRevision(forSourceKey sourceKey: String) -> UInt64 {
        sourceConfigurationRevisions[sourceKey] ?? 0
    }

    private func recordPlexSourceConfigurationChanges(
        from previousAccounts: [PlexAccountConfig],
        to currentAccounts: [PlexAccountConfig]
    ) {
        let previousStates = Self.plexSourceEnablementByKey(in: previousAccounts)
        let currentStates = Self.plexSourceEnablementByKey(in: currentAccounts)
        let sourceKeys = Set(previousStates.keys).union(currentStates.keys)

        for sourceKey in sourceKeys where previousStates[sourceKey] != currentStates[sourceKey] {
            advanceSourceConfigurationRevision(forSourceKey: sourceKey)
        }
    }

    private func advanceSourceConfigurationRevision(forSourceKey sourceKey: String) {
        nextSourceConfigurationRevision &+= 1
        sourceConfigurationRevisions[sourceKey] = nextSourceConfigurationRevision
    }

    private nonisolated static func plexSourceEnablementByKey(
        in accounts: [PlexAccountConfig]
    ) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for account in accounts {
            for server in account.servers {
                for library in server.libraries {
                    let source = MusicSourceIdentifier(
                        type: .plex,
                        accountId: account.id,
                        serverId: server.id,
                        libraryId: library.key
                    )
                    result[source.compositeKey] = library.isEnabled
                }
            }
        }
        return result
    }

    // MARK: - Source Enumeration

    private nonisolated static func makeSourceConfigurationSnapshot(
        plexAccounts: [PlexAccountConfig],
        isAppleMusicEnabled: Bool,
        credentialLoadState: AccountCredentialLoadState,
        isAwaitingCloudSources: Bool
    ) -> SourceConfigurationSnapshot {
        var configuredSources: [MusicSourceIdentifier] = []
        var enabledSources: [MusicSourceIdentifier] = []
        for account in plexAccounts {
            for server in account.servers {
                for library in server.libraries {
                    let source = MusicSourceIdentifier(
                        type: .plex,
                        accountId: account.id,
                        serverId: server.id,
                        libraryId: library.key
                    )
                    configuredSources.append(source)
                    if library.isEnabled {
                        enabledSources.append(source)
                    }
                }
            }
        }

        #if os(iOS) || os(tvOS)
        if isAppleMusicEnabled {
            configuredSources.append(.appleMusic)
            enabledSources.append(.appleMusic)
        }
        #endif

        configuredSources.sort { $0.compositeKey < $1.compositeKey }
        enabledSources.sort { $0.compositeKey < $1.compositeKey }
        let plexIsAuthoritative = credentialLoadState == .loaded && !isAwaitingCloudSources
        var authoritativeSourceTypes: [MusicSourceType] = [.appleMusic]
        if plexIsAuthoritative {
            authoritativeSourceTypes.append(.plex)
        }
        return SourceConfigurationSnapshot(
            configuredSources: configuredSources,
            enabledSources: enabledSources,
            authoritativeSourceTypes: authoritativeSourceTypes,
            hasAnySources: !plexAccounts.isEmpty || isAppleMusicEnabled,
            isAuthoritative: plexIsAuthoritative
        )
    }

    public func setAppleMusicEnabled(_ isEnabled: Bool) {
        #if os(iOS) || os(tvOS)
        guard isAppleMusicEnabled != isEnabled else { return }
        Self.persistAppleMusicEnabled(isEnabled)
        isAppleMusicInitialSyncPending = isEnabled
        isAppleMusicEnabled = isEnabled
        libraryChanges?.send(.catalogChanged)
        #endif
    }

    func markAppleMusicInitialSyncCompleted() {
        #if os(iOS) || os(tvOS)
        guard isAppleMusicInitialSyncPending else { return }
        Self.persistAppleMusicInitialSyncCompleted()
        isAppleMusicInitialSyncPending = false
        #endif
    }

    static func loadAppleMusicSetupState(
        from defaults: UserDefaults = .standard
    ) -> AppleMusicSetupState {
        let isEnabled = defaults.bool(forKey: appleMusicEnabledKey)
        return AppleMusicSetupState(
            isEnabled: isEnabled,
            isInitialSyncPending: isEnabled && defaults.bool(forKey: appleMusicInitialSyncPendingKey)
        )
    }

    static func persistAppleMusicEnabled(
        _ isEnabled: Bool,
        to defaults: UserDefaults = .standard
    ) {
        defaults.set(isEnabled, forKey: appleMusicInitialSyncPendingKey)
        defaults.set(isEnabled, forKey: appleMusicEnabledKey)
    }

    static func persistAppleMusicInitialSyncCompleted(
        to defaults: UserDefaults = .standard
    ) {
        defaults.set(false, forKey: appleMusicInitialSyncPendingKey)
    }

    /// Returns all enabled MusicSourceIdentifiers across all accounts
    public func enabledSources() -> [MusicSourceIdentifier] {
        var sources: [MusicSourceIdentifier] = []
        for account in plexAccounts {
            for server in account.servers {
                for library in server.libraries where library.isEnabled {
                    sources.append(MusicSourceIdentifier(
                        type: .plex,
                        accountId: account.id,
                        serverId: server.id,
                        libraryId: library.key
                    ))
                }
            }
        }
        #if os(iOS) || os(tvOS)
        if isAppleMusicEnabled {
            sources.append(.appleMusic)
        }
        #endif
        return sources
    }

    /// Whether Apple Music is enabled and neither the visibility profile nor a Focus filter hides it.
    /// Search and Shared Playlists both ask this before offering an Apple Music copy.
    public func isAppleMusicVisible(in visibilityStore: LibraryVisibilityStore) -> Bool {
        let sourceKey = MusicSourceIdentifier.appleMusic.compositeKey
        return isAppleMusicEnabled &&
            !visibilityStore.effectiveHiddenSourceCompositeKeys(enabledSourceCompositeKeys: [sourceKey]).contains(sourceKey)
    }

    /// Returns all disabled MusicSourceIdentifiers across all accounts.
    public func disabledSources() -> [MusicSourceIdentifier] {
        var sources: [MusicSourceIdentifier] = []
        for account in plexAccounts {
            for server in account.servers {
                for library in server.libraries where !library.isEnabled {
                    sources.append(MusicSourceIdentifier(
                        type: .plex,
                        accountId: account.id,
                        serverId: server.id,
                        libraryId: library.key
                    ))
                }
            }
        }
        return sources
    }

    public struct SourceLibraryContext: Sendable, Equatable {
        public let accountId: String
        public let accountName: String
        public let serverId: String
        public let serverName: String
        public let libraryId: String
        public let libraryTitle: String
        public let allowSync: Bool?

        public var displayName: String {
            "\(serverName) - \(libraryTitle)"
        }

        public var displaySubtitle: String {
            "\(displayName) · \(accountName)"
        }
    }

    /// Resolves the configured account/server/library tuple for a sourceCompositeKey.
    public func sourceLibraryContext(for sourceCompositeKey: String?) -> SourceLibraryContext? {
        guard
            let sourceCompositeKey,
            let source = MusicSourceIdentifier(compositeKey: sourceCompositeKey),
            let account = plexAccounts.first(where: { $0.id == source.accountId }),
            let server = account.servers.first(where: { $0.id == source.serverId }),
            let library = server.libraries.first(where: { $0.key == source.libraryId })
        else {
            return nil
        }

        return SourceLibraryContext(
            accountId: account.id,
            accountName: account.accountIdentifier,
            serverId: server.id,
            serverName: server.name,
            libraryId: library.key,
            libraryTitle: library.title,
            allowSync: library.allowSync
        )
    }

    /// Normalized provider presentation for UI and interaction policy.
    public func sourcePresentation(for sourceCompositeKey: String?) -> MusicSourcePresentation? {
        guard let sourceCompositeKey else { return nil }
        if MusicSourceIdentifier(compositeKey: sourceCompositeKey)?.type == .appleMusic {
            let capabilities = MusicSourceType.appleMusic.capabilities
            return MusicSourcePresentation(
                capabilities: capabilities,
                serverName: capabilities.displayName,
                libraryName: capabilities.defaultLibraryName,
                accountName: "This Device"
            )
        }
        guard let identity = MediaSourceIdentity.parse(sourceCompositeKey),
              identity.type == MusicSourceType.plex.rawValue,
              let account = plexAccounts.first(where: { $0.id == identity.accountId }),
              let server = account.servers.first(where: { $0.id == identity.serverId }) else { return nil }
        let capabilities = MusicSourceType.plex.capabilities
        let libraryName = identity.libraryId.flatMap { libraryID in
            server.libraries.first(where: { $0.key == libraryID })?.title
        } ?? capabilities.defaultLibraryName
        return MusicSourcePresentation(
            capabilities: capabilities,
            serverName: server.name,
            libraryName: libraryName,
            accountName: account.accountIdentifier
        )
    }

    public var smartMixCrossSourceNotice: String? {
        enabledSources().lazy.compactMap { $0.type.capabilities.smartMixCrossSourceNotice }.first
    }

    /// Resolves a server name from a sourceCompositeKey (format: "plex:accountId:serverId:libraryId").
    /// Returns the server's friendly name, or nil if not found.
    public func serverName(for sourceCompositeKey: String) -> String? {
        sourcePresentation(for: sourceCompositeKey)?.serverName
    }

    /// Whether any sources are configured
    public var hasAnySources: Bool {
        #if os(iOS) || os(tvOS)
        !plexAccounts.isEmpty || isAppleMusicEnabled
        #else
        !plexAccounts.isEmpty
        #endif
    }

    /// Canonical client shared by libraries of one exact account/server.
    public func makeAPIClient(accountId: String, serverId: String) -> PlexAPIClient? {
        connectionPolicyDidChange()
        let key = "\(accountId):\(serverId)"
        if let cached = apiClientCache[key] { return cached.client }
        guard let connection = connectionConfiguration(accountId: accountId, serverId: serverId) else { return nil }
        let instanceID = UUID()
        let client = PlexAPIClient(
            connection: connection,
            keychain: keychain,
            instanceID: instanceID,
            configurationReader: { [weak self] in
                await self?.readConnectionConfiguration(key: key, instanceID: instanceID)
            },
            probeURLSession: urlSession,
            urlSession: urlSession
        )
        apiClientCache[key] = CachedClient(accountId: accountId, serverId: serverId, client: client)
        return client
    }

    func requireAPIClient(sourceKey: String?) throws -> PlexAPIClient {
        guard let identity = MediaSourceIdentity.parse(sourceKey), identity.sourceType == .plex,
              let client = makeAPIClient(accountId: identity.accountId, serverId: identity.serverId) else {
            throw PlexAPIError.noServerSelected
        }
        return client
    }

    public func clearAPIClientCache() {
        for key in Array(apiClientCache.keys) { retireClient(key: key) }
    }

    func connectionPolicyDidChange() {
        let policy = AllowInsecureConnectionsPolicy.storedPreference()
        guard policy != connectionPolicy else { return }
        reconcileAPIClients(previousAccounts: plexAccounts, previousPolicy: connectionPolicy)
        connectionPolicy = policy
    }

    func networkConditionsDidChange() {
        for key in Array(apiClientCache.keys) { advanceClientRevision(key: key) }
    }

    private func readConnectionConfiguration(key: String, instanceID: UUID) -> PlexServerConnection? {
        connectionPolicyDidChange()
        guard let entry = apiClientCache[key], entry.client.instanceID == instanceID else { return nil }
        return connectionConfiguration(accountId: entry.accountId, serverId: entry.serverId, revision: entry.revision)
    }

    private func connectionConfiguration(
        accountId: String, serverId: String, revision: UInt64 = 0,
        accounts: [PlexAccountConfig]? = nil, policy: AllowInsecureConnectionsPolicy? = nil
    ) -> PlexServerConnection? {
        guard let account = (accounts ?? plexAccounts).first(where: { $0.id == accountId }),
              let server = account.servers.first(where: { $0.id == serverId }) else { return nil }
        let policy = policy ?? AllowInsecureConnectionsPolicy.storedPreference()
        let endpoints = policyFilteredConnections(from: server.orderedConnections, allowInsecure: policy).map(\.endpointDescriptor)
        return PlexServerConnection(
            url: endpoints.first?.url ?? "", alternativeURLs: endpoints.dropFirst().map(\.url), endpoints: endpoints,
            selectionPolicy: .plexSpecBalanced, allowInsecurePolicy: policy,
            token: server.token, identifier: server.id, name: server.name,
            revision: revision, routingGeneration: networkMonitor?.routingGeneration ?? 0,
            networkContext: networkMonitor?.reachabilityContext ?? .unknown,
            isDeviceOffline: networkMonitor?.networkState == .offline
        )
    }

    private func reconcileAPIClients(previousAccounts: [PlexAccountConfig], previousPolicy: AllowInsecureConnectionsPolicy) {
        for (key, entry) in apiClientCache {
            guard let current = connectionConfiguration(accountId: entry.accountId, serverId: entry.serverId) else {
                retireClient(key: key)
                continue
            }
            let previous = connectionConfiguration(accountId: entry.accountId, serverId: entry.serverId, accounts: previousAccounts, policy: previousPolicy)
            if previous?.token != current.token || previous?.endpoints != current.endpoints || previous?.allowInsecurePolicy != current.allowInsecurePolicy {
                advanceClientRevision(key: key)
            }
        }
        let policyChanged = previousPolicy != AllowInsecureConnectionsPolicy.storedPreference()
        for accountId in Set(resourceRefreshTasks.keys).union(resourceRefreshDates.keys) {
            guard !policyChanged, let account = plexAccounts.first(where: { $0.id == accountId }),
                let previous = previousAccounts.first(where: { $0.id == accountId }),
                previous.authToken == account.authToken,
                account.servers.allSatisfy({ server in
                    previous.servers.first { $0.id == server.id }?.token == server.token
                })
            else {
                resourceRefreshTasks.removeValue(forKey: accountId)?.task.cancel()
                resourceRefreshDates.removeValue(forKey: accountId)
                continue
            }
            resourceRefreshDates[accountId] = resourceRefreshDates[accountId]?.filter { serverId, _ in
                account.servers.contains(where: { $0.id == serverId })
            }
        }
    }

    private func retireClient(key: String) {
        guard let entry = apiClientCache.removeValue(forKey: key) else { return }
        entry.wakeTask?.cancel()
        Task { await entry.client.refreshConfiguration() }
    }

    private func advanceClientRevision(key: String) {
        guard var entry = apiClientCache[key] else { return }
        entry.revision &+= 1
        let client = entry.client
        if entry.wakeTask == nil {
            entry.wakeTask = Task { [weak self] in
                while !Task.isCancelled {
                    let applied = await client.refreshConfiguration()
                    guard let self, let current = self.apiClientCache[key], current.client === client else { return }
                    if applied == nil || applied == current.revision {
                        self.apiClientCache[key]?.wakeTask = nil
                        return
                    }
                }
            }
        }
        apiClientCache[key] = entry
    }

    /// Refresh candidate descriptors without replacing newer credentials/library choices.
    func refreshServerResources(accountId: String, serverId: String, force: Bool = false) async -> Bool {
        guard networkMonitor?.networkState != .offline,
              let account = plexAccounts.first(where: { $0.id == accountId }),
              let client = makeAPIClient(accountId: accountId, serverId: serverId) else { return false }
        let token = account.authToken
        let revision = apiClientCache["\(accountId):\(serverId)"]?.revision
        let refresh: ResourceRefresh
        if let existing = resourceRefreshTasks[accountId], existing.authToken == token {
            refresh = existing
        } else {
            let obsolete = resourceRefreshTasks.removeValue(forKey: accountId)
            obsolete?.task.cancel()
            if obsolete == nil, !force, let date = resourceRefreshDates[accountId]?[serverId], Date().timeIntervalSince(date) < 60 { return false }
            refresh = ResourceRefresh(authToken: token, task: Task { try await client.getResources(token: token) })
            resourceRefreshTasks[accountId] = refresh
        }
        resourceRefreshDates[accountId, default: [:]][serverId] = Date()
        defer {
            if resourceRefreshTasks[accountId]?.id == refresh.id { resourceRefreshTasks[accountId] = nil }
        }
        do {
            let devices = try await refresh.task.value
            connectionPolicyDidChange()
            guard !Task.isCancelled, apiClientCache["\(accountId):\(serverId)"]?.client === client,
                  apiClientCache["\(accountId):\(serverId)"]?.revision == revision,
                  resourceRefreshTasks[accountId] == nil || resourceRefreshTasks[accountId]?.id == refresh.id,
                let accountIndex = plexAccounts.firstIndex(where: { $0.id == accountId }),
                plexAccounts[accountIndex].authToken == refresh.authToken,
                let server = plexAccounts[accountIndex].servers.first(where: { $0.id == serverId }),
                  let device = devices.first(where: { $0.clientIdentifier == serverId }), !device.connections.isEmpty else { return false }
            let connections = device.connections.map {
                PlexConnectionConfig(uri: $0.uri, local: $0.local, relay: $0.relay, address: $0.address, port: $0.port, protocol: $0.protocol)
            }
            guard
                connections.allSatisfy({ connection in
                    guard let url = URL(string: connection.uri), url.host?.isEmpty == false,
                        let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
                    else { return false }
                    return (connection.protocol?.lowercased() ?? scheme) == scheme
                }), Set(connections.map(\.endpointDescriptor)) != Set(server.connections.map(\.endpointDescriptor))
            else { return false }
            let refreshed = server.replacing(url: device.bestConnection?.uri ?? server.url, connections: connections)
            let latest = plexAccounts[accountIndex]
            var accounts = plexAccounts
            accounts[accountIndex] = latest.replacing(
                servers: latest.servers.map { $0.id == serverId ? refreshed : $0 })
            return storeAccounts(accounts) && apiClientCache["\(accountId):\(serverId)"]?.revision != revision
        } catch {
            EnsembleLogger.debug("Plex resources refresh failed: \(PlexErrorClassification.classify(error))")
            return false
        }
    }

    /// Remove accounts with expired auth tokens.
    @discardableResult
    public func enforceAuthTokenPolicy() -> Bool {
        let now = Date()
        let expiredAccounts = plexAccounts.filter { account in
            let metadata = account.authTokenMetadata ?? PlexAuthService.tokenMetadata(from: account.authToken)
            return metadata.isExpired(now: now)
        }

        guard !expiredAccounts.isEmpty else { return false }
        let expiredTokens = Dictionary(uniqueKeysWithValues: expiredAccounts.map { ($0.id, $0.authToken) })
        let validAccounts = plexAccounts.filter { expiredTokens[$0.id] == nil }
        guard storeAccounts(validAccounts) else { return false }
        EnsembleLogger.debug("🔐 AccountManager: Removed \(expiredAccounts.count) account(s) with expired auth tokens")
        publishAccountChange(excludingRemote: { expiredTokens[$0.accountId] == $0.authToken })
        return true
    }

    private func policyFilteredConnections(
        from connections: [PlexConnectionConfig],
        allowInsecure: AllowInsecureConnectionsPolicy
    ) -> [PlexConnectionConfig] {
        let filtered = connections.filter { connection in
            if networkMonitor?.reachabilityContext == .remoteNetwork && connection.local { return false }
            let isSecure = connection.protocol == "https" || connection.uri.lowercased().hasPrefix("https://")
            guard !isSecure else { return true }
            switch allowInsecure {
            case .always:
                return true
            case .never:
                return false
            case .sameNetwork:
                return connection.local
            }
        }

        return filtered
    }

    private func libraryFlagKey(accountId: String, serverId: String, libraryKey: String) -> String {
        "\(accountId):\(serverId):\(libraryKey)"
    }

    private func shouldSuppressLibraryFlagsDuringFirstConnect(_ flags: [String: Bool]) -> Bool {
        guard isAwaitingCloudSources else { return false }
        return flags.isEmpty || flags.values.allSatisfy { !$0 }
    }

    private func shouldSuppressAllDisabledRemoteLibraryFlags(_ entriesByKey: [String: LibraryFlagEntry]) -> Bool {
        guard !entriesByKey.isEmpty, entriesByKey.values.allSatisfy({ !$0.isEnabled }) else { return false }

        let hasLocalEnabledLibrary = plexAccounts.contains { account in
            account.servers.contains { server in
                server.libraries.contains(where: \.isEnabled)
            }
        }
        guard hasLocalEnabledLibrary else { return false }

        return entriesByKey.values.allSatisfy { entry in
            guard let remoteTimestamp = entry.updatedAt else { return true }
            return remoteTimestamp <= (libraryFlagModifiedAt[entry.key] ?? 0)
        }
    }

    private func shouldApplyRemoteLibraryFlag(_ entry: LibraryFlagEntry) -> Bool {
        guard let remoteTimestamp = entry.updatedAt else {
            return libraryFlagModifiedAt[entry.key] == nil
        }
        return remoteTimestamp >= (libraryFlagModifiedAt[entry.key] ?? 0)
    }

    private func shouldApplyCachedRemoteLibraryFlag(
        _ entry: LibraryFlagEntry,
        existingLibrary: PlexLibraryConfig?
    ) -> Bool {
        if let remoteTimestamp = entry.updatedAt {
            return remoteTimestamp >= (libraryFlagModifiedAt[entry.key] ?? 0)
        }

        // Untimestamped flags are legacy bootstrap hints. They are valid for a
        // newly discovered account, but an existing local library selection is
        // more trustworthy during later server/account refreshes.
        return existingLibrary == nil && libraryFlagModifiedAt[entry.key] == nil
    }

    private func recordRemoteLibraryFlagTimestamp(_ entry: LibraryFlagEntry) {
        guard let remoteTimestamp = entry.updatedAt else { return }
        guard remoteTimestamp >= (libraryFlagModifiedAt[entry.key] ?? 0) else { return }
        libraryFlagModifiedAt[entry.key] = remoteTimestamp
        saveLibraryFlagModifiedAt()
    }

    private func recordLocalLibraryFlagMutation(accountId: String, serverId: String, libraryKey: String) {
        let key = libraryFlagKey(accountId: accountId, serverId: serverId, libraryKey: libraryKey)
        libraryFlagModifiedAt[key] = Date().timeIntervalSince1970
        saveLibraryFlagModifiedAt()
    }

    /// A flag no one has edited or synced here is older than any real edit, so a device
    /// joining sync for the first time never overrides the other devices' choices.
    private func libraryFlagModifiedAt(for key: String) -> TimeInterval {
        libraryFlagModifiedAt[key] ?? 0
    }

    private func preservingExistingConfiguration(in account: PlexAccountConfig) -> PlexAccountConfig {
        guard let existingAccount = plexAccounts.first(where: { $0.id == account.id }) else {
            return account
        }
        let existingLibrariesByKey = localLibrariesByFlagKey(for: account.id)

        var didChange = false
        var updatedServers = account.servers.map { server in
            let updatedLibraries = server.libraries.map { library in
                let key = libraryFlagKey(accountId: account.id, serverId: server.id, libraryKey: library.key)
                guard let existingLibrary = existingLibrariesByKey[key],
                      existingLibrary.isEnabled != library.isEnabled else {
                    return library
                }

                didChange = true
                return PlexLibraryConfig(
                    id: library.id,
                    key: library.key,
                    title: library.title,
                    isEnabled: existingLibrary.isEnabled,
                    allowSync: library.allowSync,
                    trackCount: library.trackCount ?? existingLibrary.trackCount
                )
            }

            guard updatedLibraries != server.libraries else { return server }
            return server.replacing(libraries: updatedLibraries)
        }

        let discoveredServerIDs = Set(updatedServers.map(\.id))
        let omittedServers = existingAccount.servers.filter { !discoveredServerIDs.contains($0.id) }
        if !omittedServers.isEmpty {
            // Plex resources can omit servers that are temporarily offline. Keep
            // their cached configuration until the account is explicitly removed.
            updatedServers.append(contentsOf: omittedServers)
            didChange = true
        }

        guard didChange else { return account }
        return account.replacing(servers: updatedServers)
    }

    private func localLibrariesByFlagKey(for accountId: String) -> [String: PlexLibraryConfig] {
        guard let existingAccount = plexAccounts.first(where: { $0.id == accountId }) else {
            return [:]
        }

        var librariesByKey: [String: PlexLibraryConfig] = [:]
        for server in existingAccount.servers {
            for library in server.libraries {
                let key = libraryFlagKey(accountId: existingAccount.id, serverId: server.id, libraryKey: library.key)
                librariesByKey[key] = library
            }
        }
        return librariesByKey
    }

    private func saveLibraryFlagModifiedAt() {
        guard let data = try? JSONEncoder().encode(libraryFlagModifiedAt) else { return }
        UserDefaults.standard.set(data, forKey: Self.libraryFlagModifiedAtKey)
    }

    private static func loadLibraryFlagModifiedAt() -> [String: TimeInterval] {
        guard let data = UserDefaults.standard.data(forKey: libraryFlagModifiedAtKey),
              let timestamps = try? JSONDecoder().decode([String: TimeInterval].self, from: data) else {
            return [:]
        }
        return timestamps
    }

    private func requiresSyncReconciliation(
        localAccount: PlexAccountConfig,
        remoteCredential: SyncableAccountCredential
    ) -> Bool {
        if localAccount.email != remoteCredential.email
            || localAccount.plexUsername != remoteCredential.plexUsername
            || localAccount.displayTitle != remoteCredential.displayTitle
            || localAccount.authToken != remoteCredential.authToken {
            return true
        }

        let localServersById = Dictionary(uniqueKeysWithValues: localAccount.servers.map { ($0.id, $0) })
        let remoteServerIDs = Set(remoteCredential.servers.map(\.serverId))
        if Set(localServersById.keys) != remoteServerIDs {
            return true
        }

        for remoteServer in remoteCredential.servers {
            guard let localServer = localServersById[remoteServer.serverId] else {
                return true
            }
            if localServer.name != remoteServer.serverName || localServer.token != remoteServer.serverToken {
                return true
            }

            let localLibrariesByKey = Dictionary(uniqueKeysWithValues: localServer.libraries.map { ($0.key, $0) })
            let remoteLibraryKeys = Set(remoteServer.libraries.map(\.key))
            if Set(localLibrariesByKey.keys) != remoteLibraryKeys {
                return true
            }

            for remoteLibrary in remoteServer.libraries {
                guard let localLibrary = localLibrariesByKey[remoteLibrary.key] else {
                    return true
                }
                if localLibrary.id != remoteLibrary.id || localLibrary.title != remoteLibrary.title {
                    return true
                }
            }
        }

        return false
    }

    private func readSyncedCredentials() throws -> [SyncableAccountCredential]? {
        guard let json = try keychain.getSynchronizable(KeychainKey.plexAccountsSync) else { return nil }
        let credentials = try JSONDecoder().decode([SyncableAccountCredential].self, from: Data(json.utf8))
        guard Set(credentials.map(\.accountId)).count == credentials.count else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Repeated account"))
        }
        return credentials
    }

    private func canonicalSyncCredentials() -> [SyncableAccountCredential] {
        plexAccounts
            .map { account in
                SyncableAccountCredential(
                    accountId: account.id,
                    email: account.email,
                    plexUsername: account.plexUsername,
                    displayTitle: account.displayTitle,
                    authToken: account.authToken,
                    servers: account.servers
                        .sorted { $0.id < $1.id }
                        .map { server in
                            SyncableServerCredential(
                                serverId: server.id,
                                serverName: server.name,
                                serverToken: server.token,
                                libraries: server.libraries
                                    .sorted { lhs, rhs in
                                        let lhsKey = "\(lhs.key):\(lhs.id)"
                                        let rhsKey = "\(rhs.key):\(rhs.id)"
                                        return lhsKey < rhsKey
                                    }
                                    .map { SyncableLibraryRef(from: $0) }
                            )
                        }
                )
            }
    }

    private func decodeLibraryFlagEntries(from data: Data) -> [String: LibraryFlagEntry]? {
        EnsembleLibraryFlagPolicy.decodedEntries(from: data)
    }
}
