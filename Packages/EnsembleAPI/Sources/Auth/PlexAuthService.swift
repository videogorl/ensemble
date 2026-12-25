import Foundation

public enum PlexAuthError: Error, LocalizedError {
    case pinRequestFailed
    case pinExpired
    case pinNotAuthorized
    case invalidResponse
    case networkError(Error)
    case tokenNotFound

    public var errorDescription: String? {
        switch self {
        case .pinRequestFailed:
            return "Failed to request PIN from Plex"
        case .pinExpired:
            return "PIN has expired. Please try again."
        case .pinNotAuthorized:
            return "PIN was not authorized"
        case .invalidResponse:
            return "Invalid response from Plex"
        case .networkError(let error):
            return "Network error: \(error.localizedDescription)"
        case .tokenNotFound:
            return "No authentication token found"
        }
    }
}

public struct PlexAuthState: Sendable {
    public let pin: PlexPIN
    public let linkURL: URL

    public init(pin: PlexPIN, linkURL: URL) {
        self.pin = pin
        self.linkURL = linkURL
    }
}

public actor PlexAuthService {
    private let session: URLSession
    private let clientIdentifier: String
    private let productName: String
    private let productVersion: String
    private let deviceName: String

    private static let plexTVBaseURL = "https://plex.tv"
    private static let clientIdentifierDefaultsKey = "plex_client_identifier"
    // Hardcoded link URL — safe to force-unwrap as a named constant (literal cannot fail)
    private static let plexLinkURL = URL(string: "https://plex.tv/link")!

    public init(
        keychain _: KeychainServiceProtocol = KeychainService.shared,
        userDefaults: UserDefaults = .standard,
        productName: String = "Ensemble",
        productVersion: String = "1.0",
        deviceName: String? = nil
    ) {
        self.productName = productName
        self.productVersion = productVersion

        self.deviceName = deviceName ?? PlexClientDeviceInfo.defaultDeviceName()

        // The Plex device identifier is not a credential. Keeping it in defaults
        // avoids a blocking Keychain round trip during dependency bootstrap.
        self.clientIdentifier = Self.storedClientIdentifier(userDefaults: userDefaults)

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15  // Reduced from 30s for better responsiveness
        self.session = URLSession(configuration: config)
    }

    public static func storedClientIdentifier(userDefaults: UserDefaults = .standard) -> String {
        if let existing = userDefaults.string(forKey: clientIdentifierDefaultsKey), !existing.isEmpty {
            return existing
        }

        let identifier = UUID().uuidString
        userDefaults.set(identifier, forKey: clientIdentifierDefaultsKey)
        return identifier
    }

    // MARK: - Public Methods

    /// Start the PIN-based OAuth flow
    public func requestPIN() async throws -> PlexAuthState {
        guard let url = URL(string: "\(Self.plexTVBaseURL)/api/v2/pins") else {
            throw PlexAuthError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("true", forHTTPHeaderField: "strong")
        addPlexHeaders(to: &request)

        do {
            let (data, response) = try await session.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 201 else {
                throw PlexAuthError.pinRequestFailed
            }

            let pin = try JSONDecoder().decode(PlexPIN.self, from: data)

            return PlexAuthState(pin: pin, linkURL: Self.plexLinkURL)
        } catch let error as PlexAuthError {
            throw error
        } catch {
            throw PlexAuthError.networkError(error)
        }
    }

    /// Poll for PIN authorization status
    public func checkPIN(_ pin: PlexPIN) async throws -> String? {
        guard let url = URL(string: "\(Self.plexTVBaseURL)/api/v2/pins/\(pin.id)") else {
            throw PlexAuthError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        addPlexHeaders(to: &request)

        do {
            let (data, response) = try await session.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw PlexAuthError.invalidResponse
            }

            if httpResponse.statusCode == 404 {
                throw PlexAuthError.pinExpired
            }

            guard httpResponse.statusCode == 200 else {
                throw PlexAuthError.invalidResponse
            }

            let updatedPIN = try JSONDecoder().decode(PlexPIN.self, from: data)

            if let token = updatedPIN.authToken, !token.isEmpty {
                return token
            }

            return nil
        } catch let error as PlexAuthError {
            throw error
        } catch {
            throw PlexAuthError.networkError(error)
        }
    }

    /// Poll until authorized or timeout
    public func waitForAuthorization(
        pin: PlexPIN,
        pollInterval: TimeInterval = 2.0,
        timeout: TimeInterval = 300.0
    ) async throws -> String {
        let startTime = Date()

        while Date().timeIntervalSince(startTime) < timeout {
            try Task.checkCancellation()
            do {
                if let token = try await checkPIN(pin) {
                    try Task.checkCancellation()
                    return token
                }
            } catch {
                try Task.checkCancellation()
                switch error {
                case PlexAuthError.networkError(let underlying):
                    let transportError = underlying as NSError
                    guard transportError.domain == NSURLErrorDomain,
                        transportError.code != NSURLErrorCancelled
                    else { throw error }
                case PlexAuthError.invalidResponse:
                    break
                default:
                    throw error
                }
            }

            try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }

        throw PlexAuthError.pinExpired
    }

    public static func tokenMetadata(from token: String) -> PlexAuthTokenMetadata {
        PlexJWTParser.decodeMetadata(from: token)
    }

    // MARK: - Private Methods

    private func addPlexHeaders(to request: inout URLRequest) {
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(clientIdentifier, forHTTPHeaderField: "X-Plex-Client-Identifier")
        request.setValue(productName, forHTTPHeaderField: "X-Plex-Product")
        request.setValue(productVersion, forHTTPHeaderField: "X-Plex-Version")
        request.setValue(deviceName, forHTTPHeaderField: "X-Plex-Device-Name")
        request.setValue(deviceName, forHTTPHeaderField: "X-Plex-Device")
        request.setValue("controller", forHTTPHeaderField: "X-Plex-Provides")

        request.setValue(PlexClientDeviceInfo.platformName, forHTTPHeaderField: "X-Plex-Platform")
    }
}
