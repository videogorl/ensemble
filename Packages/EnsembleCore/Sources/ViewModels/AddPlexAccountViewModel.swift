import Combine
import EnsembleAPI
import Foundation
import Observation

public enum AddAccountState: Equatable {
    case ready
    case authenticating(code: String, linkURL: URL)
    case selectingServer
    case complete
}

@MainActor
@Observable
public final class AddPlexAccountViewModel {
    public private(set) var state: AddAccountState = .ready
    public private(set) var servers: [Server] = []
    public private(set) var serverLibraryErrors: [String: String] = [:]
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
            applyDiscovery(discovery)
        } catch {
            self.error = error.localizedDescription
        }

        isLoading = false
    }

    // MARK: - Library Selection

    private var discoveredAccountID: String? {
        guard let id = discoveredIdentity?.id.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return nil
        }
        return id
    }

    private var existingAccount: PlexAccountConfig? {
        accountManager.plexAccounts.first { $0.id == discoveredAccountID }
    }

    public var canConfirmLibraries: Bool {
        !discoveredServers.isEmpty && (existingAccount != nil || !selectedLibraryCompositeKeys.isEmpty)
    }

    public func toggleLibrary(for serverId: String, library: Library) {
        let compositeKey = Self.selectionKey(serverId: serverId, libraryKey: library.key)
        if selectedLibraryCompositeKeys.contains(compositeKey) {
            selectedLibraryCompositeKeys.remove(compositeKey)
        } else {
            selectedLibraryCompositeKeys.insert(compositeKey)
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
        let isSigningInAgain = existingAccount != nil
        guard isSigningInAgain || !selectedLibraryCompositeKeys.isEmpty else {
            error = "Please select at least one library"
            return
        }

        guard !discoveredServers.isEmpty else {
            error = "No servers found for this account"
            return
        }

        let serverConfigs = discoveredServers.map { server in
            guard serverLibraryErrors[server.id] == nil else { return server }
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

            return server.replacing(libraries: updatedLibraries)
        }

        let resolvedAccountID = discoveredAccountID ?? UUID().uuidString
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

        guard accountManager.addPlexAccount(account, serversWithLibraryErrors: Set(serverLibraryErrors.keys)) else {
            error = "Couldn’t save this account to the Keychain. Unlock your device and try again."
            return
        }
        if isSigningInAgain {
            for server in serverConfigs where serverLibraryErrors[server.id] == nil {
                for library in server.libraries {
                    guard
                        accountManager.setLibraryEnabled(
                            accountId: resolvedAccountID, serverId: server.id, libraryKey: library.key,
                            isEnabled: library.isEnabled
                        )
                    else {
                        error = "Couldn’t save library selections. Unlock your device and try again."
                        return
                    }
                }
            }
        }
        error = nil
        
        if let refreshProvidersHandlerForTesting {
            refreshProvidersHandlerForTesting()
        } else {
            syncCoordinator.refreshProviders()
        }
        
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

    internal func applyDiscoveryForTesting(
        authToken: String,
        identity: PlexAccountIdentity,
        servers: [PlexServerConfig],
        serverLibraryErrors: [String: String] = [:]
    ) {
        self.authToken = authToken
        applyDiscovery(.init(identity: identity, servers: servers, serverLibraryErrors: serverLibraryErrors))
    }

    private func applyDiscovery(_ discovery: PlexAccountDiscoveryResult) {
        discoveredIdentity = discovery.identity
        discoveredServers = discovery.servers
        serverLibraryErrors = discovery.serverLibraryErrors
        servers = discoveredServers.map(Self.mapServerConfigToServer)
        let savedSelection = existingAccount.map { account in
            Set(
                account.servers.flatMap { server in
                    server.libraries.filter(\.isEnabled).map {
                        Self.selectionKey(serverId: server.id, libraryKey: $0.key)
                    }
                })
        }
        selectedLibraryCompositeKeys = Set(
            discoveredServers.flatMap { server -> [String] in
                guard serverLibraryErrors[server.id] == nil else { return [] }
                return server.libraries.map { Self.selectionKey(serverId: server.id, libraryKey: $0.key) }
                    .filter { savedSelection?.contains($0) ?? true }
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
