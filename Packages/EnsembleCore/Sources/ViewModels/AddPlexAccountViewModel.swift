import Combine
import EnsembleAPI
import Foundation
import Observation

public enum AddAccountState: Equatable {
    case ready
    case authenticating(code: String, linkURL: URL)
    case selectingServer
    case selectingLibraries
    case complete
}

@MainActor
@Observable
public final class AddPlexAccountViewModel {
    public private(set) var state: AddAccountState = .ready
    public private(set) var servers: [Server] = []
    public private(set) var selectedServer: Server?
    public private(set) var libraries: [Library] = []
    public private(set) var serverLibraryErrors: [String: String] = [:]
    public var selectedLibraryKeys: Set<String> = []
    public var selectedLibraryCompositeKeys: Set<String> = []
    public private(set) var error: String?
    public private(set) var isLoading = false
    /// The TV has no way to retry by hand, so an expired code is replaced with a fresh one.
    public var renewsExpiredPIN = false

    private let authService: PlexAuthService
    private let accountDiscoveryService: any PlexAccountDiscoveryServiceProtocol
    private let accountManager: AccountManager
    private let syncCoordinator: SyncCoordinator
    private var pollTask: Task<Void, Never>?
    private var authToken: String?
    private var discoveredServers: [PlexServerConfig] = []
    private var discoveredIdentity: PlexAccountIdentity?
    internal var refreshProvidersHandlerForTesting: (() -> Void)?
    internal var syncAllHandlerForTesting: (() async -> Void)?

    public init(
        authService: PlexAuthService,
        accountDiscoveryService: any PlexAccountDiscoveryServiceProtocol,
        accountManager: AccountManager,
        syncCoordinator: SyncCoordinator
    ) {
        self.authService = authService
        self.accountDiscoveryService = accountDiscoveryService
        self.accountManager = accountManager
        self.syncCoordinator = syncCoordinator
    }

    // MARK: - Auth Flow

    public func startAuth() async {
        isLoading = true
        error = nil

        do {
            let authState = try await authService.requestPIN()
            state = .authenticating(code: authState.pin.code, linkURL: authState.linkURL)

            pollTask?.cancel()
            pollTask = Task {
                await pollForAuthorization(pin: authState.pin)
            }
        } catch {
            self.error = error.localizedDescription
            state = .ready
        }

        isLoading = false
    }

    private func pollForAuthorization(pin: PlexPIN) async {
        do {
            let token = try await authService.waitForAuthorization(pin: pin)
            authToken = token

            // Trigger local network permission dialog before server discovery
            // so the user sees the prompt before we try to probe local endpoints
            await LocalNetworkPermissionProbe.promptIfNeeded()

            state = .selectingServer
            await loadServers()
        } catch {
            if !Task.isCancelled {
                if renewsExpiredPIN, case PlexAuthError.pinExpired = error {
                    await startAuth()
                    return
                }
                self.error = error.localizedDescription
                state = .ready
            }
        }
    }

    // MARK: - Server Selection

    public func loadServers() async {
        guard let token = authToken else { return }
        isLoading = true
        error = nil

        do {
            let discovery = try await accountDiscoveryService.discoverAccount(authToken: token)
            discoveredIdentity = discovery.identity
            serverLibraryErrors = discovery.serverLibraryErrors
            discoveredServers = discovery.servers
            servers = discovery.servers.map(Self.mapServerConfigToServer)

            // Default to all discovered libraries selected.
            selectedLibraryCompositeKeys = Set(discovery.servers.flatMap { server in
                server.libraries.map { Self.selectionKey(serverId: server.id, libraryKey: $0.key) }
            })
        } catch {
            self.error = error.localizedDescription
        }

        isLoading = false
    }

    // MARK: - Library Selection

    public func loadLibraries() async {
        guard let server = selectedServer else { return }
        await loadLibraries(for: server.id)
    }

    public func loadLibraries(for serverId: String) async {
        isLoading = true
        error = nil

        if let server = discoveredServers.first(where: { $0.id == serverId }) {
            libraries = server.libraries.map {
                Library(id: $0.key, key: $0.key, title: $0.title, type: "music")
            }
            selectedLibraryKeys = Set(
                server.libraries
                    .filter { selectedLibraryCompositeKeys.contains(Self.selectionKey(serverId: server.id, libraryKey: $0.key)) }
                    .map(\.key)
            )
        } else {
            libraries = []
            selectedLibraryKeys = []
        }

        isLoading = false
    }

    public func toggleLibrary(_ library: Library) {
        guard let selectedServer else { return }
        toggleLibrary(for: selectedServer.id, library: library)
    }

    public func toggleLibrary(for serverId: String, library: Library) {
        let compositeKey = Self.selectionKey(serverId: serverId, libraryKey: library.key)
        if selectedLibraryCompositeKeys.contains(compositeKey) {
            selectedLibraryCompositeKeys.remove(compositeKey)
            if selectedServer?.id == serverId {
                selectedLibraryKeys.remove(library.key)
            }
        } else {
            selectedLibraryCompositeKeys.insert(compositeKey)
            if selectedServer?.id == serverId {
                selectedLibraryKeys.insert(library.key)
            }
        }
    }

    public func libraries(for serverId: String) -> [Library] {
        guard let server = discoveredServers.first(where: { $0.id == serverId }) else {
            return []
        }

        return server.libraries.map {
            Library(id: $0.key, key: $0.key, title: $0.title, type: "music")
        }
    }

    public func isLibrarySelected(serverId: String, libraryKey: String) -> Bool {
        selectedLibraryCompositeKeys.contains(Self.selectionKey(serverId: serverId, libraryKey: libraryKey))
    }

    public func confirmLibraries() {
        guard let authToken = authToken else { return }
        guard !selectedLibraryCompositeKeys.isEmpty else {
            error = "Please select at least one library"
            return
        }

        guard !discoveredServers.isEmpty else {
            error = "No servers found for this account"
            return
        }

        let serverConfigs = discoveredServers.map { server in
            let updatedLibraries = server.libraries.map { library in
                PlexLibraryConfig(
                    id: library.id,
                    key: library.key,
                    title: library.title,
                    isEnabled: selectedLibraryCompositeKeys.contains(
                        Self.selectionKey(serverId: server.id, libraryKey: library.key)
                    ),
                    allowSync: library.allowSync,
                    trackCount: library.trackCount
                )
            }

            return PlexServerConfig(
                id: server.id,
                name: server.name,
                url: server.url,
                connections: server.connections,
                token: server.token,
                owned: server.owned,
                platform: server.platform,
                libraries: updatedLibraries
            )
        }

        let accountId = discoveredIdentity?.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAccountID = (accountId?.isEmpty == false) ? accountId! : UUID().uuidString
        guard !accountManager.plexAccounts.contains(where: { $0.id == resolvedAccountID }) else {
            error = "This Plex account has already been added."
            return
        }

        let tokenMetadata = PlexAuthService.tokenMetadata(from: authToken)
        let account = PlexAccountConfig(
            id: resolvedAccountID,
            email: discoveredIdentity?.email,
            plexUsername: discoveredIdentity?.plexUsername,
            displayTitle: discoveredIdentity?.displayTitle,
            authToken: authToken,
            authTokenMetadata: tokenMetadata,
            servers: serverConfigs
        )

        guard accountManager.addPlexAccount(account) else {
            error = "Couldn’t save this account to the Keychain. Unlock your device and try again."
            return
        }
        error = nil
        
        // Refresh sync providers to include the new account
        if let refreshProvidersHandlerForTesting {
            refreshProvidersHandlerForTesting()
        } else {
            syncCoordinator.refreshProviders()
        }
        
        // Trigger initial sync in the background
        Task {
            if let syncAllHandlerForTesting {
                await syncAllHandlerForTesting()
            } else {
                await syncCoordinator.syncAll()
            }
        }
        
        state = .complete
    }

    #if DEBUG
    /// Automation sign-in: discovers the account for a token and adds the first music library of
    /// the first owned server (else the first server with one), as the confirm button would.
    /// Returns a status for `AutomationSignIn.status`.
    public func signInForAutomation(token: String) async -> String {
        guard accountManager.plexAccounts.isEmpty else { return "existing" }
        authToken = token
        await loadServers()
        if let error { return "failed:\(error)" }
        let candidates = discoveredServers.filter { !$0.libraries.isEmpty }
        // A server can hold several artist-type libraries (audiobooks, for one); prefer the one named.
        let wanted = ProcessInfo.processInfo.environment[AutomationSignIn.libraryEnvironmentKey] ?? "Music"
        guard let server = candidates.first(where: \.owned) ?? candidates.first,
              let library = server.libraries.first(where: { $0.title.caseInsensitiveCompare(wanted) == .orderedSame })
                ?? server.libraries.first else {
            return "failed:noMusicLibrary"
        }
        selectedLibraryCompositeKeys = [Self.selectionKey(serverId: server.id, libraryKey: library.key)]
        confirmLibraries()
        if let error { return "failed:\(error)" }
        return state == .complete ? "signedIn" : "failed:incomplete"
    }
    #endif

    // MARK: - Cancel

    public func cancelAuth() {
        if pollTask != nil { EnsembleLogger.debug("AddPlexAccount: PIN polling cancelled") }
        pollTask?.cancel()
        pollTask = nil
        state = .ready
    }

    public func reset() {
        pollTask?.cancel()
        pollTask = nil
        state = .ready
        servers = []
        selectedServer = nil
        libraries = []
        selectedLibraryKeys = []
        selectedLibraryCompositeKeys = []
        serverLibraryErrors = [:]
        error = nil
        isLoading = false
        authToken = nil
        discoveredServers = []
        discoveredIdentity = nil
    }

    internal func applyDiscoveryForTesting(
        authToken: String,
        identity: PlexAccountIdentity,
        servers: [PlexServerConfig]
    ) {
        self.authToken = authToken
        discoveredIdentity = identity
        discoveredServers = servers
        self.servers = servers.map(Self.mapServerConfigToServer)
        selectedLibraryCompositeKeys = Set(servers.flatMap { server in
            server.libraries.map { Self.selectionKey(serverId: server.id, libraryKey: $0.key) }
        })
    }

    private static func selectionKey(serverId: String, libraryKey: String) -> String {
        "\(serverId):\(libraryKey)"
    }

    private static func mapServerConfigToServer(_ server: PlexServerConfig) -> Server {
        Server(
            id: server.id,
            name: server.name,
            url: server.url,
            connections: server.connections.map {
                ServerConnection(
                    uri: $0.uri,
                    local: $0.local,
                    relay: $0.relay ?? false,
                    address: $0.address,
                    port: $0.port,
                    protocol: $0.protocol
                )
            },
            accessToken: server.token,
            platform: server.platform,
            isLocal: server.connections.first(where: \.local) != nil
        )
    }
}
