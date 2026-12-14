import EnsembleSupport
import Foundation

/// Manages connection testing and automatic failover between multiple server connections
public actor ConnectionFailoverManager {
    typealias DataRequestPerformer = (URLRequest) async throws -> (Data, URLResponse)

    private let requestPerformer: DataRequestPerformer
    private let timeout: TimeInterval
    private let preferredConnectionReuseWindow: TimeInterval = 5 * 60
    private let transportFailureCooldownDuration: TimeInterval = 60
    private var connectionHealth: [String: ConnectionHealth] = [:]
    private var lastProbeResultsByURL: [String: ConnectionProbeResult] = [:]
    private var inFlightSelections: [ConnectionSelectionKey: Task<ConnectionSelectionResult, Never>] = [:]

    // TLS failure cooldown tracking - deprioritize endpoints with persistent TLS errors
    private var tlsFailureCooldowns: [String: Date] = [:]  // URL -> cooldown expiry
    private var isRetired = false
    private let tlsCooldownDuration: TimeInterval = 300     // 5 minutes
    
    public init(timeout: TimeInterval = 5.0, urlSession: URLSession? = nil) {
        self.timeout = timeout

        let config = URLSessionConfiguration.default
        // Set session-level timeouts high so per-request timeouts (set on
        // individual URLRequests) are the effective ceiling. This allows
        // local endpoints to use a short timeout (1.5s) without the session
        // overriding it.
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 2
        let session = urlSession ?? URLSession(configuration: config)
        self.requestPerformer = { request in
            try await session.data(for: request)
        }
    }

    internal init(
        timeout: TimeInterval,
        requestPerformer: @escaping DataRequestPerformer
    ) {
        self.timeout = timeout
        self.requestPerformer = requestPerformer
    }
    
    /// Test a connection and return whether it's reachable.
    public func testConnection(url: String, token: String) async -> Bool {
        let endpoint = PlexEndpointDescriptor(url: url, local: false, relay: false)
        let result = await probeConnection(endpoint: endpoint, token: token)
        return result.success
    }
    
    /// Test connections in parallel and return the best one based on protocol and speed
    /// Prefers HTTPS connections even if they're slightly slower (better for remote access)
    public func findFastestConnection(
        urls: [String],
        token: String
    ) async -> String? {
        let descriptors = urls.map { PlexEndpointDescriptor(url: $0, local: false, relay: false) }
        let result = await findBestConnection(
            endpoints: descriptors,
            token: token,
            selectionPolicy: .plexSpecBalanced,
            allowInsecure: .always
        )
        return result.selected?.url
    }

    /// Policy-aware endpoint probing used by API client and server health checks.
    /// - Parameters:
    ///   - endpoints: All available endpoints for the server
    ///   - token: Auth token for probing
    ///   - selectionPolicy: Policy for ordering candidates
    ///   - allowInsecure: Policy for insecure connections
    ///   - networkContext: Current network reachability context for filtering unreachable endpoints
    public func findBestConnection(
        endpoints: [PlexEndpointDescriptor],
        token: String,
        selectionPolicy: ConnectionSelectionPolicy,
        allowInsecure: AllowInsecureConnectionsPolicy,
        networkContext: NetworkReachabilityContext = .unknown
    ) async -> ConnectionSelectionResult {
        guard !isRetired, !Task.isCancelled else {
            return ConnectionSelectionResult(selected: nil, probes: [], reusedPreferredPath: false, skippedInsecureCount: 0)
        }
        let key = ConnectionSelectionKey(
            endpoints: endpoints,
            token: token,
            selectionPolicy: selectionPolicy,
            allowInsecure: allowInsecure,
            networkContext: networkContext
        )

        if let task = inFlightSelections[key] {
            EnsembleLogger.debug(
                "🌐 ConnectionFailover: Reusing in-flight selection endpoints=\(endpoints.count) context=\(networkContext.logDescription)"
            )
            return await task.value
        }

        let task = Task {
            await self.performFindBestConnection(
                endpoints: endpoints,
                token: token,
                selectionPolicy: selectionPolicy,
                allowInsecure: allowInsecure,
                networkContext: networkContext
            )
        }
        inFlightSelections[key] = task
        let result = await task.value
        inFlightSelections[key] = nil
        return result
    }

    @MainActor
    private static func waitForProbeDeadline(_ delay: Duration, clock: any Clock<Duration>) async {
        let timer = Debouncer(delay: delay, clock: clock)
        let (deadline, signal) = AsyncStream.makeStream(of: Void.self)
        timer.schedule { signal.finish() }
        defer { timer.cancel() }
        var iterator = deadline.makeAsyncIterator()
        _ = await iterator.next()
    }

    private func performFindBestConnection(
        endpoints: [PlexEndpointDescriptor],
        token: String,
        selectionPolicy: ConnectionSelectionPolicy,
        allowInsecure: AllowInsecureConnectionsPolicy,
        networkContext: NetworkReachabilityContext
    ) async -> ConnectionSelectionResult {
        let selectionStart = Date()
        guard !endpoints.isEmpty else {
            let result = ConnectionSelectionResult(
                selected: nil,
                probes: [],
                reusedPreferredPath: false,
                skippedInsecureCount: 0
            )
            logSelectionCompleted(result, startedAt: selectionStart, originalCount: 0, networkContext: networkContext)
            return result
        }

        // Filter by network reachability first to skip unreachable endpoint classes
        let reachableEndpoints = filterByNetworkReachability(endpoints, context: networkContext)

        // Filter out endpoints in TLS cooldown (recent persistent TLS failures)
        let activeCandidates = filterByTLSCooldown(reachableEndpoints)

        // Skip endpoints that recently failed at the transport layer while keeping
        // them as fallbacks if every candidate is currently cooling down.
        let viableCandidates = filterByRecentTransportFailures(activeCandidates)

        let ordering = PlexEndpointPolicy.orderedCandidates(
            from: viableCandidates,
            selectionPolicy: selectionPolicy,
            allowInsecure: allowInsecure
        )
        let candidates = ordering.candidates

        // Compute adaptive timeout based on network context
        let adaptiveTimeout = probeTimeout(for: networkContext)

        EnsembleLogger.debug(
            "🌐 ConnectionFailover: Selection start endpoints=\(endpoints.count) reachable=\(reachableEndpoints.count) active=\(activeCandidates.count) candidates=\(candidates.count) context=\(networkContext.logDescription) timeoutMs=\(Int(adaptiveTimeout * 1000)) skippedInsecure=\(ordering.skippedInsecureCount)"
        )

        enum Event {
            case probe(ConnectionProbeResult)
            case headStartExpired
            case graceExpired
        }

        let preferred = preferredRecentHealthyEndpoint(from: candidates)
        let (selected, probes) = await withTaskGroup(of: Event.self) {
            group -> (PlexEndpointDescriptor?, [ConnectionProbeResult]) in
            var remaining = Set(candidates)
            var deferred: [PlexEndpointDescriptor] = []
            var collected: [ConnectionProbeResult] = []
            var best: ConnectionProbeResult?
            var graceStarted = false

            func start(_ endpoint: PlexEndpointDescriptor) {
                let limit = probeTimeout(for: endpoint, context: networkContext)
                group.addTask {
                    .probe(await self.probeConnection(endpoint: endpoint, token: token, probeTimeout: limit))
                }
            }

            if let preferred {
                start(preferred)
                deferred = candidates.filter { $0 != preferred }
                if !deferred.isEmpty {
                    group.addTask {
                        await Self.waitForProbeDeadline(.milliseconds(200), clock: ContinuousClock())
                        return .headStartExpired
                    }
                }
            } else {
                for endpoint in candidates { start(endpoint) }
            }

            defer { group.cancelAll() }
            while let event = await group.next() {
                switch event {
                case .graceExpired:
                    return (best?.endpoint, collected)
                case .headStartExpired:
                    break
                case .probe(let probe):
                    remaining.remove(probe.endpoint)
                    if probe.failureCategory != .cancelled { collected.append(probe) }
                    if probe.success {
                        if let current = best {
                            let rank = (probe.endpoint.endpointClass, probe.duration)
                            if rank < (current.endpoint.endpointClass, current.duration) { best = probe }
                        } else {
                            best = probe
                        }
                    }
                    if let best {
                        guard remaining.contains(where: { $0.endpointClass < best.endpoint.endpointClass }) else {
                            return (best.endpoint, collected)
                        }
                        if !graceStarted {
                            graceStarted = true
                            group.addTask {
                                await Self.waitForProbeDeadline(.milliseconds(250), clock: ContinuousClock())
                                return .graceExpired
                            }
                        }
                    }
                }
                if remaining.isEmpty { break }
                for endpoint in deferred { start(endpoint) }
                deferred.removeAll()
            }
            return (best?.endpoint, collected)
        }

        guard let selected else {
            EnsembleLogger.debug("❌ ConnectionFailover: No successful endpoints from \(candidates.count) probes")
            let result = ConnectionSelectionResult(
                selected: nil,
                probes: probes,
                reusedPreferredPath: false,
                skippedInsecureCount: ordering.skippedInsecureCount
            )
            logSelectionCompleted(result, startedAt: selectionStart, originalCount: endpoints.count, networkContext: networkContext)
            return result
        }

        EnsembleLogger.debug(
            "🏆 ConnectionFailover: Selected endpoint \(probeLogDescription(for: selected))"
        )

        let result = ConnectionSelectionResult(
            selected: selected,
            probes: probes,
            reusedPreferredPath: selected == preferred,
            skippedInsecureCount: ordering.skippedInsecureCount
        )
        logSelectionCompleted(result, startedAt: selectionStart, originalCount: endpoints.count, networkContext: networkContext)
        return result
    }
    
    /// Get connection health status
    public func getConnectionHealth(url: String) -> ConnectionHealth? {
        connectionHealth[url]
    }

    /// Last probe result for diagnostics/classification.
    public func getLastProbeResult(url: String) -> ConnectionProbeResult? {
        lastProbeResultsByURL[url]
    }

    /// Older failures must not overwrite a newer successful request or probe.
    public func recordConnectionFailure(endpoint: PlexEndpointDescriptor, error: Error, startedAt: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        recordObservation(ConnectionProbeResult(endpoint: endpoint, success: false, duration: 0,
            failureCategory: failureCategory(for: error)), startedAt: startedAt)
    }

    public func recordConnectionSuccess(endpoint: PlexEndpointDescriptor, startedAt: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        recordObservation(ConnectionProbeResult(endpoint: endpoint, success: true, duration: 0,
            failureCategory: nil), startedAt: startedAt)
    }

    /// A replacement owns fresh history; old callbacks can only reach this retired helper.
    func retire() {
        isRetired = true
        for task in inFlightSelections.values { task.cancel() }
        inFlightSelections.removeAll()
    }

    // MARK: - Private Methods

    /// Filter endpoints by network reachability context.
    /// On cellular/remote networks, local endpoints (private IPs) are unreachable.
    private func filterByNetworkReachability(
        _ endpoints: [PlexEndpointDescriptor],
        context: NetworkReachabilityContext
    ) -> [PlexEndpointDescriptor] {
        switch context {
        case .remoteNetwork:
            // On cellular: skip local endpoints (they'll timeout anyway)
            let filtered = endpoints.filter { !$0.local }
            let skipped = endpoints.count - filtered.count
            if skipped > 0 {
                EnsembleLogger.debug("🌐 ConnectionFailover: Skipping \(skipped) local endpoint(s) on remote network")
            }
            return filtered
        case .localNetwork, .unknown:
            // On local network or unknown: keep all candidates
            return endpoints
        }
    }

    private func probeTimeout(for endpoint: PlexEndpointDescriptor, context: NetworkReachabilityContext) -> TimeInterval
    {
        let limit = probeTimeout(for: context)
        if endpoint.local { return min(1.5, limit) }
        guard context == .localNetwork,
            lastProbeResultsByURL[endpoint.url]?.failureCategory == .timeout,
            let lastAttempt = connectionHealth[endpoint.url]?.lastAttempt,
            Date().timeIntervalSince(lastAttempt) < 10
        else { return limit }
        return min(3, limit)
    }

    private func probeTimeout(for context: NetworkReachabilityContext) -> TimeInterval {
        context == .remoteNetwork ? 4 : timeout
    }

    /// Check if a URL is in TLS cooldown (had recent TLS failures)
    private func isInTLSCooldown(_ url: String) -> Bool {
        guard let expiry = tlsFailureCooldowns[url] else { return false }
        return Date() < expiry
    }

    /// Record a TLS failure for a URL (places it in cooldown)
    private func recordTLSFailure(_ url: String) {
        tlsFailureCooldowns[url] = Date().addingTimeInterval(tlsCooldownDuration)
        EnsembleLogger.debug("🔒 ConnectionFailover: Endpoint entered TLS cooldown for \(Int(tlsCooldownDuration))s")
    }

    /// Filter out endpoints that are in TLS cooldown
    private func filterByTLSCooldown(_ endpoints: [PlexEndpointDescriptor]) -> [PlexEndpointDescriptor] {
        let filtered = endpoints.filter { !isInTLSCooldown($0.url) }
        let skipped = endpoints.count - filtered.count
        if skipped > 0 {
            EnsembleLogger.debug("🔒 ConnectionFailover: Skipping \(skipped) endpoint(s) in TLS cooldown")
        }
        if filtered.isEmpty, !endpoints.isEmpty {
            EnsembleLogger.debug("🔒 ConnectionFailover: Retrying \(endpoints.count) TLS-cooled endpoint(s); no fallback candidates remain")
            return endpoints
        }
        return filtered
    }

    /// Filter endpoints that had a recent transport-layer failure.
    private func filterByRecentTransportFailures(_ endpoints: [PlexEndpointDescriptor]) -> [PlexEndpointDescriptor] {
        let now = Date()
        var filtered: [PlexEndpointDescriptor] = []
        var skippedCount = 0

        for endpoint in endpoints {
            if let lastResult = lastProbeResultsByURL[endpoint.url],
               !lastResult.success,
               shouldCoolDownFailureCategory(lastResult.failureCategory),
               let lastAttempt = connectionHealth[endpoint.url]?.lastAttempt,
               now.timeIntervalSince(lastAttempt) < transportFailureCooldownDuration {
                skippedCount += 1
            } else {
                filtered.append(endpoint)
            }
        }

        guard !filtered.isEmpty else {
            if skippedCount > 0 {
                EnsembleLogger.debug("🌐 ConnectionFailover: Retrying \(skippedCount) transport-failed endpoint(s); no fallback candidates remain")
            }
            return endpoints
        }

        if skippedCount > 0 {
            EnsembleLogger.debug("🌐 ConnectionFailover: Skipping \(skippedCount) endpoint(s) in transport failure cooldown")
        }

        return filtered
    }

    private func shouldCoolDownFailureCategory(_ category: ConnectionProbeFailureCategory?) -> Bool {
        switch category {
        case .dns, .network, .refused, .timeout:
            return true
        case .cancelled, .other, .tls, nil:
            return false
        }
    }

    private func recordObservation(_ result: ConnectionProbeResult, startedAt: UInt64) {
        guard !isRetired, !Task.isCancelled, result.failureCategory != .cancelled else { return }
        var health = connectionHealth[result.endpoint.url] ?? ConnectionHealth()
        guard startedAt >= health.lastEvidenceStartedAt else { return }
        health.lastEvidenceStartedAt = startedAt
        health.recordAttempt(success: result.success)
        connectionHealth[result.endpoint.url] = health
        lastProbeResultsByURL[result.endpoint.url] = result
        if result.success { tlsFailureCooldowns.removeValue(forKey: result.endpoint.url) }
        if result.failureCategory == .tls { recordTLSFailure(result.endpoint.url) }
    }

    private func preferredRecentHealthyEndpoint(from endpoints: [PlexEndpointDescriptor]) -> PlexEndpointDescriptor? {
        let now = Date()
        let candidates = endpoints.compactMap { endpoint -> (endpoint: PlexEndpointDescriptor, health: ConnectionHealth)? in
            let url = endpoint.url
            guard let health = connectionHealth[url],
                  let lastSuccess = health.lastSuccess,
                  health.isHealthy,
                  now.timeIntervalSince(lastSuccess) <= preferredConnectionReuseWindow else {
                return nil
            }
            return (endpoint, health)
        }

        return candidates.sorted { lhs, rhs in
            if lhs.health.successRate == rhs.health.successRate {
                return (lhs.health.lastSuccess ?? .distantPast) > (rhs.health.lastSuccess ?? .distantPast)
            }
            return lhs.health.successRate > rhs.health.successRate
        }.first?.endpoint
    }

    private func probeConnection(
        endpoint: PlexEndpointDescriptor,
        token: String,
        probeTimeout: TimeInterval? = nil
    ) async -> ConnectionProbeResult {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        let url = endpoint.url
        let logDescription = probeLogDescription(for: endpoint)
        guard URL(string: url) != nil else {
            EnsembleLogger.debug("❌ ConnectionTest \(logDescription): Invalid URL")
            let result = ConnectionProbeResult(
                endpoint: endpoint,
                success: false,
                duration: 0,
                failureCategory: .other
            )
            recordObservation(result, startedAt: startedAt)
            return result
        }

        var testURL = URLComponents(string: url)
        testURL?.path = "/identity"
        testURL?.queryItems = [URLQueryItem(name: "X-Plex-Token", value: token)]

        guard let requestURL = testURL?.url else {
            EnsembleLogger.debug("❌ ConnectionTest \(logDescription): Failed to build test URL")
            let result = ConnectionProbeResult(
                endpoint: endpoint,
                success: false,
                duration: 0,
                failureCategory: .other
            )
            recordObservation(result, startedAt: startedAt)
            return result
        }

        var request = URLRequest(url: requestURL)
        request.httpMethod = "GET"
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        request.timeoutInterval = probeTimeout ?? timeout

        EnsembleLogger.debug(
            "🔄 ConnectionTest \(logDescription): Testing timeoutMs=\(Int(request.timeoutInterval * 1000))")

        if Task.isCancelled || isRetired {
            let result = ConnectionProbeResult(
                endpoint: endpoint,
                success: false,
                duration: 0,
                failureCategory: .cancelled
            )
            recordObservation(result, startedAt: startedAt)
            EnsembleLogger.debug("ℹ️ ConnectionTest \(logDescription): Cancelled before test (hedged probe)")
            return result
        }

        let startTime = Date()
        do {
            let (_, response) = try await requestPerformer(request)
            let duration = Date().timeIntervalSince(startTime)
            if Task.isCancelled || isRetired {
                return ConnectionProbeResult(endpoint: endpoint, success: false, duration: duration, failureCategory: .cancelled)
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                let result = ConnectionProbeResult(
                    endpoint: endpoint,
                    success: false,
                    duration: duration,
                    failureCategory: .other
                )
                recordObservation(result, startedAt: startedAt)
                EnsembleLogger.debug("❌ ConnectionTest \(logDescription): Invalid response after \(String(format: "%.1f", duration))s")
                return result
            }

            let isSuccessful = (200...299).contains(httpResponse.statusCode)
            let result = ConnectionProbeResult(
                endpoint: endpoint,
                success: isSuccessful,
                duration: duration,
                failureCategory: isSuccessful ? nil : .other
            )
            recordObservation(result, startedAt: startedAt)

            if isSuccessful {
                EnsembleLogger.debug("✅ ConnectionTest \(logDescription): Success in \(String(format: "%.1f", duration))s")
            } else {
                EnsembleLogger.debug("❌ ConnectionTest \(logDescription): HTTP \(httpResponse.statusCode) after \(String(format: "%.1f", duration))s")
            }

            return result
        } catch {
            let duration = Date().timeIntervalSince(startTime)
            let category = failureCategory(for: error)
            let result = ConnectionProbeResult(
                endpoint: endpoint,
                success: false,
                duration: duration,
                failureCategory: category
            )
            recordObservation(result, startedAt: startedAt)

            EnsembleLogger.debug("❌ ConnectionTest \(logDescription): Failed category=\(category.rawValue)")
            return result
        }
    }

    private func probeLogDescription(for endpoint: PlexEndpointDescriptor) -> String {
        "class=\(endpoint.endpointClass.rawValue) local=\(endpoint.local ? 1 : 0) relay=\(endpoint.relay ? 1 : 0) secure=\(endpoint.secure ? 1 : 0)"
    }

    private func logSelectionCompleted(
        _ result: ConnectionSelectionResult,
        startedAt: Date,
        originalCount: Int,
        networkContext: NetworkReachabilityContext
    ) {
        let elapsedMs = Int((Date().timeIntervalSince(startedAt) * 1000).rounded())
        EnsembleLogger.debug(
            "🌐 ConnectionFailover: Selection complete elapsedMs=\(elapsedMs) originalEndpoints=\(originalCount) context=\(networkContext.logDescription) \(result.diagnosticSummary)"
        )
    }

    private func failureCategory(for error: Error) -> ConnectionProbeFailureCategory {
        if error is CancellationError {
            return .cancelled
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return .timeout
            case .cancelled:
                return .cancelled
            case .cannotFindHost, .dnsLookupFailed:
                return .dns
            case .cannotConnectToHost, .networkConnectionLost:
                return .refused
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
                return .tls
            case .notConnectedToInternet, .dataNotAllowed:
                return .network
            default:
                return .other
            }
        }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorSecureConnectionFailed {
            return .tls
        }
        return .other
    }
}

private struct ConnectionSelectionKey: Hashable {
    let endpoints: [EndpointKey]
    let token: String
    let selectionPolicy: String
    let allowInsecure: String
    let networkContext: String

    init(
        endpoints: [PlexEndpointDescriptor],
        token: String,
        selectionPolicy: ConnectionSelectionPolicy,
        allowInsecure: AllowInsecureConnectionsPolicy,
        networkContext: NetworkReachabilityContext
    ) {
        self.endpoints = endpoints.map(EndpointKey.init)
        self.token = token
        self.selectionPolicy = selectionPolicy.rawValue
        self.allowInsecure = allowInsecure.rawValue
        self.networkContext = networkContext.logDescription
    }
}

private struct EndpointKey: Hashable {
    let url: String
    let local: Bool
    let relay: Bool
    let secure: Bool

    init(_ endpoint: PlexEndpointDescriptor) {
        url = endpoint.url
        local = endpoint.local
        relay = endpoint.relay
        secure = endpoint.secure
    }
}

private extension NetworkReachabilityContext {
    var logDescription: String {
        switch self {
        case .localNetwork:
            return "local"
        case .remoteNetwork:
            return "remote"
        case .unknown:
            return "unknown"
        }
    }
}

/// Tracks the health of a connection over time
public struct ConnectionHealth: Sendable {
    var lastEvidenceStartedAt: UInt64 = 0
    public private(set) var successCount: Int = 0
    public private(set) var failureCount: Int = 0
    public private(set) var lastAttempt: Date?
    public private(set) var lastSuccess: Date?
    
    public var totalAttempts: Int {
        successCount + failureCount
    }
    
    public var successRate: Double {
        guard totalAttempts > 0 else { return 0 }
        return Double(successCount) / Double(totalAttempts)
    }
    
    public var isHealthy: Bool {
        // Consider healthy if success rate > 50% or if no recent failures
        if totalAttempts == 0 { return true }
        if successRate > 0.5 { return true }
        
        // If we have recent failures, consider unhealthy
        if let last = lastAttempt, Date().timeIntervalSince(last) < 60 {
            return false
        }
        
        return true
    }
    
    public mutating func recordAttempt(success: Bool) {
        lastAttempt = Date()
        if success {
            successCount += 1
            lastSuccess = Date()
        } else {
            failureCount += 1
        }
    }
}
