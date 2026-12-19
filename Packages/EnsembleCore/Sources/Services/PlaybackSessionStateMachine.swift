import EnsembleAPI
import Foundation

enum PlaybackSessionStateMachine {
    struct SessionRequest: Equatable {
        let generation: UInt64
        let track: Track
        let forcingFreshItem: Bool
        let recoverySeekTime: TimeInterval?
    }

    enum TerminalFailure: Equatable {
        case tls
        case connection(sourceCompositeKey: String?)
        case generic(message: String)
    }

    static let maxResolutionAttempts = 2
    static let retryableNetworkErrorCodes: Set<Int> = [
        NSURLErrorTimedOut,
        NSURLErrorNetworkConnectionLost,
        NSURLErrorNotConnectedToInternet,
        NSURLErrorCannotConnectToHost,
    ]

    static func buildRequest(
        generation: UInt64,
        track: Track,
        forcingFreshItem: Bool,
        requestedSeekTime: TimeInterval?,
        effectiveTrackDuration: TimeInterval,
        resumingPausedItem: Bool = false
    ) -> SessionRequest {
        SessionRequest(
            generation: generation,
            track: track,
            forcingFreshItem: forcingFreshItem,
            recoverySeekTime: resumingPausedItem
                ? requestedSeekTime
                : validatedRecoverySeekTime(requestedSeekTime, effectiveTrackDuration: effectiveTrackDuration)
        )
    }

    /// The startup retry (after a refresh) also covers DNS failures: a URL assembled from the endpoint a refresh has
    /// since replaced fails to resolve, while the replacement works. Not added to `retryableNetworkErrorCodes`, which
    /// also drives terminal-failure classification and prefetch/recovery scheduling.
    private static let startupRetryNetworkErrorCodes = retryableNetworkErrorCodes
        .union([NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed])

    static func shouldRetryResolution(after error: Error, attempt: Int) -> Bool {
        guard attempt + 1 < maxResolutionAttempts else { return false }
        let nsError = underlyingError(error) as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        return startupRetryNetworkErrorCodes.contains(nsError.code)
    }

    static func isSuperseded(requestGeneration: UInt64, currentGeneration: UInt64) -> Bool {
        requestGeneration != currentGeneration
    }

    static func classifyTerminalFailure(_ error: Error?, track: Track) -> TerminalFailure {
        guard let error else {
            return .generic(message: "Failed to load track")
        }

        let nsError = underlyingError(error) as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorSecureConnectionFailed {
            return .tls
        }
        if nsError.domain == NSURLErrorDomain && retryableNetworkErrorCodes.contains(nsError.code) {
            return .connection(sourceCompositeKey: track.sourceCompositeKey)
        }
        return .generic(message: error.localizedDescription)
    }

    static func isCancellation(_ error: Error) -> Bool {
        let error = underlyingError(error)
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    /// The device or server could not be reached, so the same request may work once it is
    /// back: the connectivity failures the health checker also classifies, DNS included.
    /// Media, delivery, and HTTP status failures (401, 503) are not.
    static func isServerUnreachable(_ error: Error) -> Bool {
        if case PlaybackError.offline = error { return true }
        if case PlaybackError.serverUnavailable = error { return true }
        return PlexErrorClassification.classify(underlyingError(error)) == .connectionFailure
    }

    static func isRecoverableNetworkFailure(_ error: Error) -> Bool {
        let nsError = underlyingError(error) as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        return nsError.code == NSURLErrorSecureConnectionFailed
            || retryableNetworkErrorCodes.contains(nsError.code)
    }

    static func underlyingError(_ error: Error) -> Error {
        if let playbackError = error as? PlaybackError {
            switch playbackError {
            case let .networkError(underlying), let .unknown(underlying):
                return underlyingError(underlying)
            default:
                return error
            }
        }
        if let plexError = error as? PlexAPIError, case let .networkError(underlying) = plexError {
            return underlyingError(underlying)
        }
        return error
    }

    static func validatedRecoverySeekTime(
        _ requestedTime: TimeInterval?,
        effectiveTrackDuration: TimeInterval
    ) -> TimeInterval? {
        guard let requestedTime else { return nil }
        guard requestedTime.isFinite else { return nil }
        guard requestedTime > 1 else { return nil }

        let upperBound = max(1, effectiveTrackDuration - 2)
        return min(requestedTime, upperBound)
    }
}
