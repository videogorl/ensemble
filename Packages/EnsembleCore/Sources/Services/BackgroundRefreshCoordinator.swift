import Foundation

public struct BackgroundRefreshResult: Sendable, Equatable {
    public let didRunIncrementalSync: Bool
    public let errorDescriptions: [String]

    public var succeeded: Bool { errorDescriptions.isEmpty }
}

/// Runs the app's background freshness path.
public final class BackgroundRefreshCoordinator {
    public typealias AsyncStep = @MainActor @Sendable () async throws -> Void
    public typealias FeedStep = @MainActor @Sendable () async throws -> Bool
    public typealias SiriIndexStep = @MainActor @Sendable () async throws -> Bool

    private let appEndpointRefresh: AsyncStep
    private let incrementalSync: AsyncStep
    private let feedRefresh: FeedStep
    private let siriIndexRefresh: SiriIndexStep
    private let siriContextRefresh: AsyncStep
    private let isNetworkAvailable: @MainActor @Sendable () -> Bool
    private var isRefreshInFlight = false
    private let willBeginRefresh: @MainActor () throws -> Void
    private let prepareLocalData: AsyncStep

    #if DEBUG
    /// One-shot runtime controls exercise the production deadline and handoff path.
    public var debugNextTimeBudget: TimeInterval?
    public var debugNextDelay: TimeInterval = 0
    #endif

    public convenience init(
        syncCoordinator: SyncCoordinator,
        homeHubLoader: HomeHubLoaderProtocol,
        siriMediaUserContextManager: SiriMediaUserContextManager,
        systemMediaIntegrationService: SystemMediaIntegrationService
    ) {
        self.init(
            appEndpointRefresh: {
                await syncCoordinator.refreshBackgroundEndpoints()
            },
            incrementalSync: {
                try await syncCoordinator.refreshPendingBackgroundSources()
            },
            feedRefresh: {
                await homeHubLoader.loadSnapshot(applySavedOrder: true, hubCount: "12") != nil
            },
            siriIndexRefresh: {
                await systemMediaIntegrationService.refreshSiriCatalog()
            },
            siriContextRefresh: {
                await siriMediaUserContextManager.updateMediaUserContext()
            },
            isNetworkAvailable: {
                !syncCoordinator.isOffline
            },
            willBeginRefresh: { try syncCoordinator.requestBackgroundRefresh() },
            prepareLocalData: {
                if !(await systemMediaIntegrationService.refreshSiriCatalog()) {
                    throw BackgroundRefreshIncompleteError(message: "Siri catalog refresh remains pending.")
                }
            }
        )
    }

    internal init(
        appEndpointRefresh: @escaping AsyncStep,
        incrementalSync: @escaping AsyncStep,
        feedRefresh: @escaping FeedStep,
        siriIndexRefresh: @escaping SiriIndexStep,
        siriContextRefresh: @escaping AsyncStep,
        isNetworkAvailable: @escaping @MainActor @Sendable () -> Bool = { true },
        willBeginRefresh: @escaping @MainActor () throws -> Void = {},
        prepareLocalData: @escaping AsyncStep = {}
    ) {
        self.willBeginRefresh = willBeginRefresh
        self.prepareLocalData = prepareLocalData
        self.appEndpointRefresh = appEndpointRefresh
        self.incrementalSync = incrementalSync
        self.feedRefresh = feedRefresh
        self.siriIndexRefresh = siriIndexRefresh
        self.siriContextRefresh = siriContextRefresh
        self.isNetworkAvailable = isNetworkAvailable
    }

    @discardableResult
    @MainActor
    public func performAppRefresh() async -> BackgroundRefreshResult {
        var budget: TimeInterval = 25
        var delay: TimeInterval = 0
        #if DEBUG
        budget = debugNextTimeBudget ?? budget
        delay = debugNextDelay
        debugNextTimeBudget = nil
        debugNextDelay = 0
        #endif
        return await RefreshExecution.withBudget(budget) { [self] in
            await run(initialDelay: delay)
        }
    }

    /// Keeps the existing description for the result and logs the failure's type and
    /// code, never its message, which can carry titles, URLs, or tokens.
    private func record(_ step: String, _ error: Error, in errors: inout [String]) {
        errors.append("\(step): \(error.localizedDescription)")
        let nsError = error as NSError
        EnsembleLogger.info("Background refresh step failed step=\(step) type=\(type(of: error)) domain=\(nsError.domain) code=\(nsError.code)")
    }

    @MainActor
    private func run(initialDelay: TimeInterval) async -> BackgroundRefreshResult {
        if isRefreshInFlight {
            EnsembleLogger.debug("🔄 BackgroundRefreshCoordinator: app refresh coalesced")
            return BackgroundRefreshResult(
                didRunIncrementalSync: false,
                errorDescriptions: []
            )
        }

        isRefreshInFlight = true
        defer { isRefreshInFlight = false }

        var errors: [String] = []
        var didRunIncrementalSync = false
        var didRefreshFeedSnapshot = false

        var handoffReady = false
        do {
            try willBeginRefresh()
            handoffReady = true
            if initialDelay > 0 {
                try await Task.sleep(nanoseconds: UInt64(initialDelay * 1_000_000_000))
            }
            try RefreshExecution.checkCancellation()
            try await prepareLocalData()
        } catch {
            record("preparation", error, in: &errors)
        }

        guard handoffReady, isNetworkAvailable(), !Task.isCancelled else {
            EnsembleLogger.info("Background refresh deferred cancelled=\(Task.isCancelled) networkAvailable=\(isNetworkAvailable())")
            return BackgroundRefreshResult(
                didRunIncrementalSync: false,
                errorDescriptions: errors
            )
        }

        do {
            try RefreshExecution.checkCancellation()
            try await appEndpointRefresh()
            try RefreshExecution.checkCancellation()
        } catch {
            record("endpoint", error, in: &errors)
        }

        do {
            try RefreshExecution.checkCancellation()
            try await incrementalSync()
            try RefreshExecution.checkCancellation()
            didRunIncrementalSync = true
        } catch {
            record("sync", error, in: &errors)
        }

        do {
            try RefreshExecution.checkCancellation()
            didRefreshFeedSnapshot = try await feedRefresh()
        } catch {
            record("feed", error, in: &errors)
        }

        do {
            try RefreshExecution.checkCancellation()
            if !(try await siriIndexRefresh()) { errors.append("siri-index: deferred") }
        } catch {
            record("siri-index", error, in: &errors)
        }

        do {
            try RefreshExecution.checkCancellation()
            try await siriContextRefresh()
        } catch {
            record("siri-context", error, in: &errors)
        }

        EnsembleLogger.debug(
            "Background refresh finished syncComplete=\(didRunIncrementalSync) feed=\(didRefreshFeedSnapshot) cancelled=\(Task.isCancelled) errors=\(errors.count)"
        )
        return BackgroundRefreshResult(
            didRunIncrementalSync: didRunIncrementalSync,
            errorDescriptions: errors
        )
    }
}
