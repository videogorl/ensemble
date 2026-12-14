import AVFoundation
import EnsembleSupport
import Foundation

enum PlaybackArtifactDelivery: String, Codable, Sendable {
    case direct
    case transcode
}

struct PlaybackArtifactKey: Codable, Equatable, Sendable {
    let trackIdentity: String
    let sourceFingerprint: String
    let requestedQuality: String
    let delivery: PlaybackArtifactDelivery
    let fileExtension: String
    let startTime: TimeInterval

    var isCompleteTrack: Bool { startTime == 0 }

    /// The quality part of a key. A forced transcode is never served as, or cached over, the
    /// original or a transcode PMS chose itself, so the forcing is part of it.
    static func requestedQuality(_ quality: StreamingQuality, forcedTranscode: Bool) -> String {
        forcedTranscode ? "\(quality.rawValue)+forced" : quality.rawValue
    }

    static func sourceFingerprint(for track: Track) -> String {
        let modified = track.dateModified.map { String($0.timeIntervalSince1970) } ?? "unknown"
        return "\(track.streamKey ?? track.key)|\(modified)|\(track.duration)"
    }
}

struct PlaybackArtifactManifest: Codable, Equatable, Sendable {
    let key: PlaybackArtifactKey
    let fileName: String
    let byteCount: Int64
    let expectedDuration: TimeInterval?
    let completedAt: Date
    var lastAccessedAt: Date
    /// A direct original whose media was decoded start to end before it was registered. Entries from
    /// before this check have none, and are not served.
    var mediaVerified: Bool?

    /// An unverified direct original is a miss: it may be damaged, and the next play streams it again
    /// and decodes it before registering it.
    var isServable: Bool { key.delivery != .direct || mediaVerified == true }
}

/// Persistent, purgeable playback artifacts. Download records and files remain
/// owned by OfflineDownloadService and DownloadManager.
final class PlaybackArtifactCache: @unchecked Sendable {
    static let shared = PlaybackArtifactCache()
    static let defaultByteBudget: Int64 = 1_073_741_824
    private static let fileLock = NSLock()
    private static var activePartialURLs: Set<URL> = []
    /// Signals that cached playback artifacts changed. The cache is a
    /// process-wide worker, so its change stream lives on the type.
    @MainActor static let changes = Broadcast<Void>()

    let directory: URL
    let byteBudget: Int64
    private let fileManager: FileManager

    struct Index: Sendable {
        private struct Key: Hashable {
            let identity: String
            let fingerprint: String
            let quality: String
            let direct: Bool
        }

        private var entries: [Key: PlaybackArtifactManifest] = [:]

        mutating func insert(_ manifest: PlaybackArtifactManifest) {
            let key = manifest.key
            guard key.isCompleteTrack, manifest.isServable else { return }
            let lookup = Key(
                identity: key.trackIdentity, fingerprint: key.sourceFingerprint,
                quality: key.requestedQuality, direct: key.delivery == .direct)
            if let previous = entries[lookup], previous.lastAccessedAt > manifest.lastAccessedAt { return }
            entries[lookup] = manifest
        }

        func match(_ identity: String, _ fingerprint: String, _ quality: String, _ requireDirect: Bool)
            -> PlaybackArtifactManifest?
        {
            let direct = entries[Key(identity: identity, fingerprint: fingerprint, quality: quality, direct: true)]
            guard !requireDirect,
                let transcode = entries[
                    Key(identity: identity, fingerprint: fingerprint, quality: quality, direct: false)]
            else { return direct }
            if let direct, direct.lastAccessedAt > transcode.lastAccessedAt { return direct }
            return transcode
        }

        func validatedURL(for track: Track, quality: StreamingQuality, in cache: PlaybackArtifactCache) -> URL? {
            guard !entries.isEmpty else { return nil }
            let identity = track.playbackIdentity
            let fingerprint = PlaybackArtifactKey.sourceFingerprint(for: track)
            let direct = quality == .original
            guard match(identity, fingerprint, quality.rawValue, direct) != nil else { return nil }
            return PlaybackArtifactCache.fileLock.withLock {
                guard let current = cache.validatedMatchLocked(identity, fingerprint, quality.rawValue, direct)
                else { return nil }
                return cache.directory.appendingPathComponent(current.fileName)
            }
        }
    }

    private var index: Index?
    private var cachedManifests: [String: PlaybackArtifactManifest]?

    init(
        directory: URL = PlaybackStreamCacheIdentity.streamCacheDirectory,
        byteBudget: Int64 = PlaybackArtifactCache.defaultByteBudget,
        fileManager: FileManager = .default
    ) {
        self.directory = directory
        self.byteBudget = max(0, byteBudget)
        self.fileManager = fileManager
    }

    func partialURL(for key: PlaybackArtifactKey) throws -> URL {
        Self.fileLock.lock()
        defer { Self.fileLock.unlock() }
        try ensureDirectory()
        let url = directory.appendingPathComponent(
            PlaybackStreamCacheIdentity.fileName(
                for: key.trackIdentity,
                suffix: "partial-\(UUID().uuidString)",
                pathExtension: key.fileExtension
            )
        )
        Self.activePartialURLs.insert(url.standardizedFileURL)
        return url
    }

    /// Cancellation may remove an unfinished writer's file, never a registered artifact.
    static func removePartial(at url: URL) {
        fileLock.lock()
        defer { fileLock.unlock() }
        guard activePartialURLs.remove(url.standardizedFileURL) != nil else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func snapshot() -> Index {
        Self.fileLock.withLock { indexLocked() }
    }

    private func indexLocked() -> Index {
        if let index { return index }
        guard let manifests = loadValidManifestsLocked() else { return Index() }
        var result = Index()
        for manifest in manifests { result.insert(manifest) }
        index = result
        return result
    }

    private func validatedMatchLocked(
        _ identity: String, _ fingerprint: String, _ quality: String, _ requireDirect: Bool
    ) -> PlaybackArtifactManifest? {
        guard let match = indexLocked().match(identity, fingerprint, quality, requireDirect) else { return nil }
        let fileURL = directory.appendingPathComponent(match.fileName)
        guard (try? fileSize(at: fileURL)) == match.byteCount else {
            removeArtifactLocked(fileURL: fileURL)
            return nil
        }
        return match
    }

    func completedArtifact(
        trackIdentity: String,
        sourceFingerprint: String,
        requestedQuality: String,
        requireDirect: Bool
    ) -> URL? {
        Self.fileLock.lock()
        defer { Self.fileLock.unlock() }
        guard var match = validatedMatchLocked(trackIdentity, sourceFingerprint, requestedQuality, requireDirect)
        else { return nil }
        match.lastAccessedAt = Date()
        try? writeManifestLocked(match)
        return directory.appendingPathComponent(match.fileName)
    }

    func hasCompletedArtifact(
        trackIdentity: String,
        sourceFingerprint: String,
        requestedQuality: String,
        requireDirect: Bool
    ) -> Bool {
        Self.fileLock.lock()
        defer { Self.fileLock.unlock() }
        return validatedMatchLocked(trackIdentity, sourceFingerprint, requestedQuality, requireDirect) != nil
    }

    @discardableResult
    func recordCompleted(
        fileURL: URL,
        key: PlaybackArtifactKey,
        expectedDuration: TimeInterval?,
        mediaVerified: Bool = false
    ) throws -> URL {
        guard key.isCompleteTrack else { return fileURL }
        Self.fileLock.lock()
        defer { Self.fileLock.unlock() }
        try ensureDirectory()

        let byteCount = try fileSize(at: fileURL)
        guard byteCount > 0 else {
            throw ProgressiveStreamError.invalidPayload(bytesReceived: byteCount)
        }
        try validateDurationIfPossible(fileURL: fileURL, expectedDuration: expectedDuration)

        let now = Date()
        try writeManifestLocked(PlaybackArtifactManifest(
            key: key,
            fileName: fileURL.lastPathComponent,
            byteCount: byteCount,
            expectedDuration: expectedDuration,
            completedAt: now,
            lastAccessedAt: now,
            mediaVerified: mediaVerified
        ))
        // A verified entry replaces any unverified one of the same key.
        if mediaVerified {
            for stale in loadValidManifestsLocked() ?? []
            where stale.key == key && stale.fileName != fileURL.lastPathComponent && !stale.isServable {
                removeArtifactLocked(fileURL: directory.appendingPathComponent(stale.fileName))
            }
        }
        Self.activePartialURLs.remove(fileURL.standardizedFileURL)
        trimLocked(keepingTrackIdentities: [key.trackIdentity])
        notifyChange()
        return fileURL
    }

    func trim(keepingTrackIdentities: Set<String>) {
        Self.fileLock.lock()
        defer { Self.fileLock.unlock() }
        trimLocked(keepingTrackIdentities: keepingTrackIdentities)
    }

    func removeArtifact(at fileURL: URL) {
        Self.fileLock.lock()
        defer { Self.fileLock.unlock() }
        removeArtifactLocked(fileURL: fileURL)
        notifyChange()
    }

    func size() -> Int64 {
        Self.fileLock.lock()
        defer { Self.fileLock.unlock() }
        return loadValidManifestsLocked()?.reduce(0) { $0 + $1.byteCount } ?? 0
    }

    private func trimLocked(keepingTrackIdentities: Set<String>) {
        guard let manifests = loadValidManifestsLocked() else { return }
        var total = manifests.reduce(Int64(0)) { $0 + $1.byteCount }
        var completeFileNames = Set(manifests.map(\.fileName))
        for manifest in manifests.sorted(by: { $0.lastAccessedAt < $1.lastAccessedAt })
        where total > byteBudget && !keepingTrackIdentities.contains(manifest.key.trackIdentity) {
            removeArtifactLocked(fileURL: directory.appendingPathComponent(manifest.fileName))
            completeFileNames.remove(manifest.fileName)
            total -= manifest.byteCount
        }

        guard let files = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        for fileURL in files {
            guard !Self.activePartialURLs.contains(fileURL.standardizedFileURL),
                  !fileURL.lastPathComponent.hasSuffix(".manifest.json"),
                  !completeFileNames.contains(fileURL.lastPathComponent),
                  !PlaybackStreamCacheIdentity.shouldKeep(
                      fileName: fileURL.lastPathComponent,
                      keepIdentities: keepingTrackIdentities
                  ) else { continue }
            try? fileManager.removeItem(at: fileURL)
        }
    }

    private func loadValidManifestsLocked() -> [PlaybackArtifactManifest]? {
        if let cachedManifests { return Array(cachedManifests.values) }
        guard fileManager.fileExists(atPath: directory.path) else {
            cachedManifests = [:]
            return []
        }
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var manifests: [PlaybackArtifactManifest] = []
        for manifestURL in urls where manifestURL.lastPathComponent.hasSuffix(".manifest.json") {
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(PlaybackArtifactManifest.self, from: data) else {
                try? fileManager.removeItem(at: manifestURL)
                continue
            }
            let fileURL = directory.appendingPathComponent(manifest.fileName)
            guard (try? fileSize(at: fileURL)) == manifest.byteCount else {
                removeArtifactLocked(fileURL: fileURL)
                continue
            }
            manifests.append(manifest)
        }
        cachedManifests = Dictionary(uniqueKeysWithValues: manifests.map { ($0.fileName, $0) })
        return manifests
    }

    private func writeManifestLocked(_ manifest: PlaybackArtifactManifest) throws {
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: manifestURL(forFileName: manifest.fileName), options: .atomic)
        if let previous = cachedManifests?[manifest.fileName],
            previous.key != manifest.key || previous.isServable != manifest.isServable
        {
            index = nil
        }
        cachedManifests?[manifest.fileName] = manifest
        index?.insert(manifest)
    }

    private func manifestURL(forFileName fileName: String) -> URL {
        directory.appendingPathComponent("\(fileName).manifest.json")
    }

    private func removeArtifactLocked(fileURL: URL) {
        try? fileManager.removeItem(at: fileURL)
        try? fileManager.removeItem(at: manifestURL(forFileName: fileURL.lastPathComponent))
        if cachedManifests?.removeValue(forKey: fileURL.lastPathComponent) != nil { index = nil }
    }

    private func ensureDirectory() throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fileSize(at url: URL) throws -> Int64 {
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func validateDurationIfPossible(fileURL: URL, expectedDuration: TimeInterval?) throws {
        guard let expectedDuration, expectedDuration > 10 else { return }
        do {
            let audioFile = try AVAudioFile(forReading: fileURL)
            let sampleRate = audioFile.processingFormat.sampleRate
            guard sampleRate > 0 else { return }
            let actualDuration = Double(audioFile.length) / sampleRate
            guard actualDuration >= expectedDuration * 0.5 || actualDuration >= expectedDuration - 10 else {
                throw ProgressiveStreamError.invalidPayload(bytesReceived: try fileSize(at: fileURL))
            }
        } catch let error as ProgressiveStreamError {
            throw error
        } catch {
            EnsembleLogger.debug(
                "[PlaybackArtifactCache] duration validation unavailable for \(fileURL.lastPathComponent): \(error.localizedDescription)"
            )
        }
    }

    private func notifyChange() {
        Task { @MainActor in Self.changes.send(()) }
    }
}
