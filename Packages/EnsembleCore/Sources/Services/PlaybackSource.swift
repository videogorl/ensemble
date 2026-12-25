import Foundation

struct PlaybackSourceMetadata: Sendable, Equatable {
    let trackId: String
    let duration: TimeInterval?
    let startTime: TimeInterval
    let isSeekable: Bool
    let cacheFileExtension: String
    let artifactKey: PlaybackArtifactKey?
    /// The Plex server a direct (original-quality) download comes from; nil for anything else.
    let directServerKey: String?

    init(
        trackId: String,
        duration: TimeInterval?,
        startTime: TimeInterval = 0,
        isSeekable: Bool,
        cacheFileExtension: String,
        artifactKey: PlaybackArtifactKey? = nil,
        directServerKey: String? = nil
    ) {
        self.trackId = trackId
        self.duration = duration
        self.startTime = startTime
        self.isSeekable = isSeekable
        self.cacheFileExtension = cacheFileExtension
        self.artifactKey = artifactKey
        self.directServerKey = directServerKey
    }
}

enum PlaybackSource: Sendable {
    case localFile(URL)
    case cachedFile(URL)
    case directHTTP(URLRequest, metadata: PlaybackSourceMetadata)
    case transcodedHTTP(URLRequest, metadata: PlaybackSourceMetadata)

    var fileURL: URL? {
        switch self {
        case let .localFile(url), let .cachedFile(url):
            return url
        case .directHTTP, .transcodedHTTP:
            return nil
        }
    }

    var initialBufferedProgress: Double {
        switch self {
        case .localFile, .cachedFile:
            return 1
        case let .directHTTP(_, metadata), let .transcodedHTTP(_, metadata):
            guard
                let duration = metadata.duration,
                duration.isFinite,
                duration > 0,
                metadata.startTime.isFinite,
                metadata.startTime > 0
            else {
                return 0
            }
            return min(max(metadata.startTime / duration, 0), 1)
        }
    }

    var journeyDescription: String {
        switch self {
        case .localFile:
            return "kind=localFile"
        case .cachedFile:
            return "kind=cachedFile"
        case let .directHTTP(_, metadata):
            return "kind=directHTTP seekable=\(metadata.isSeekable) start=\(String(format: "%.2f", metadata.startTime)) ext=\(metadata.cacheFileExtension)"
        case let .transcodedHTTP(_, metadata):
            return "kind=transcodedHTTP seekable=\(metadata.isSeekable) start=\(String(format: "%.2f", metadata.startTime)) ext=\(metadata.cacheFileExtension)"
        }
    }
}
