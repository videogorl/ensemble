import Foundation
import os

public struct SiriMediaIndexCache: Sendable {
    public static let catalog = SiriMediaIndexCache()

    private struct FileVersion: Equatable, Sendable {
        let size: off_t
        let modified: time_t
        let nanoseconds: Int
        let inode: ino_t

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            size = info.st_size
            modified = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
            inode = info.st_ino
        }
    }

    private typealias Entry = (url: URL, version: FileVersion, index: SiriMediaIndex)
    private let entry = OSAllocatedUnfairLock<Entry?>(initialState: nil)

    public init() {}

    public func load(from url: URL) -> SiriMediaIndex? {
        entry.withLock { cached in
            let version = FileVersion(url)
            if let cached, cached.url == url, cached.version == version { return cached.index }
            cached = nil
            guard let version, let data = try? Data(contentsOf: url),
                let index = try? JSONDecoder().decode(SiriMediaIndex.self, from: data)
            else { return nil }
            cached = (url, version, index)
            return index
        }
    }

    public func save(_ index: SiriMediaIndex, to url: URL) throws {
        let staging = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        try JSONEncoder().encode(index).write(to: staging)
        try entry.withLock { cached in
            let version = FileVersion(staging)
            guard rename(staging.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            cached = version.map { (url, $0, index) }
        }
    }
}

/// Shared resolver for SiriKit, App Shortcuts, Spotlight, and system media donations.
public enum SiriMediaIndexResolver {
    public struct RankedItem: Sendable, Equatable {
        public let item: SiriMediaIndexItem
        public let score: Double

        public init(item: SiriMediaIndexItem, score: Double) {
            self.item = item
            self.score = score
        }
    }

    public static let defaultMinimumMatchScore = 0.6
    public static let crossKindMinimumMatchScore = 0.7

    public static func loadIndex(
        appGroupIdentifier: String = SiriSharedConstants.appGroupIdentifier,
        filename: String = SiriSharedConstants.indexFilename,
        fileManager: FileManager = .default
    ) -> SiriMediaIndex? {
        guard let containerURL = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else {
            return nil
        }

        return loadIndex(from: containerURL.appendingPathComponent(filename))
    }

    public static func loadIndex(from url: URL) -> SiriMediaIndex? {
        SiriMediaIndexCache.catalog.load(from: url)
    }

    public static func items(
        in index: SiriMediaIndex?,
        kind: SiriMediaKind
    ) -> [SiriMediaIndexItem] {
        index?.items.filter { $0.kind == kind } ?? []
    }

    public static func findItems(
        in index: SiriMediaIndex?,
        kind: SiriMediaKind,
        matching rawQuery: String,
        limit: Int = 10,
        minimumScore: Double = defaultMinimumMatchScore
    ) -> [SiriMediaIndexItem] {
        let ranked = rankCandidates(
            for: rawQuery,
            requestedKinds: [kind],
            index: index,
            minimumScore: minimumScore
        )
        return Array(deduplicateEquivalentItems(ranked.map(\.item)).prefix(limit))
    }

    public static func rankPlaylistCandidates(
        for rawQuery: String,
        index: SiriMediaIndex?,
        minimumScore: Double = 0
    ) -> [RankedItem] {
        rankCandidates(
            for: rawQuery,
            requestedKinds: [.playlist],
            index: index,
            minimumScore: minimumScore
        )
    }

    public static func rankCandidates(
        for rawQuery: String,
        requestedKinds: Set<SiriMediaKind>?,
        index: SiriMediaIndex?,
        artistHint: String? = nil,
        minimumScore: Double = defaultMinimumMatchScore
    ) -> [RankedItem] {
        let queryVariants = SiriPhraseNormalizer.queryVariants(for: rawQuery)
        guard !queryVariants.isEmpty, let index else { return [] }

        let normalizedArtistHint = artistHint.map { SiriPhraseNormalizer.basic($0) }
        // With no single kind requested, a bare edit-distance resemblance ("firestorm" ~ the album "Forestry")
        // is not enough to substitute one kind for another.
        // The artist boost below is counted first, so a fuzzy title by the named artist can still clear it.
        let acceptanceScore = (requestedKinds?.count ?? 4) > 1 ? max(minimumScore, crossKindMinimumMatchScore) : minimumScore

        return index.items
            .compactMap { item -> RankedItem? in
                if let requestedKinds, !requestedKinds.contains(item.kind) {
                    return nil
                }

                let primaryScore = SiriMatchScorer.scoreMatch(
                    queries: queryVariants,
                    candidate: SiriPhraseNormalizer.basic(item.displayName)
                )
                let secondaryScore = SiriMatchScorer.scoreMatch(
                    queries: queryVariants,
                    candidate: SiriPhraseNormalizer.basic(item.secondaryText ?? "")
                ) * 0.35

                var score = max(primaryScore, secondaryScore)
                guard score >= minimumScore, score > 0 else { return nil }

                if let hint = normalizedArtistHint,
                   let secondary = item.secondaryText,
                   !hint.isEmpty {
                    let artistMatch = SiriMatchScorer.scoreMatch(
                        query: hint,
                        candidate: SiriPhraseNormalizer.basic(secondary)
                    )
                    if artistMatch >= 0.7 {
                        score = min(score + 0.15, 1.0)
                    }
                }

                guard score >= acceptanceScore else { return nil }
                return RankedItem(item: item, score: score)
            }
            .sorted(by: rankSort)
    }

    public static func sourceMatches(
        requestSource: String?,
        candidateSource: String?
    ) -> Bool {
        guard let requestSource else { return true }
        guard let candidateSource else { return false }
        if candidateSource == requestSource { return true }
        if requestSource.split(separator: ":").count == 3 {
            return candidateSource.hasPrefix("\(requestSource):")
        }
        return false
    }

    public static func kindInferred(from rawQuery: String) -> SiriMediaKind? {
        let normalized = SiriPhraseNormalizer.strippingLeadingPlaybackCommandPrefix(
            from: SiriPhraseNormalizer.basic(rawQuery)
        )
        if normalized.hasPrefix("the playlist ") || normalized.hasPrefix("playlist ") {
            return .playlist
        }
        if normalized.hasPrefix("the album ") || normalized.hasPrefix("album ") {
            return .album
        }
        if normalized.hasPrefix("the artist ") || normalized.hasPrefix("artist ") {
            return .artist
        }
        if normalized.hasPrefix("the song ")
            || normalized.hasPrefix("song ")
            || normalized.hasPrefix("the track ")
            || normalized.hasPrefix("track ") {
            return .track
        }
        return nil
    }

    public static func deduplicateEquivalentItems(_ items: [SiriMediaIndexItem]) -> [SiriMediaIndexItem] {
        var seenKeys = Set<String>()
        var results: [SiriMediaIndexItem] = []
        results.reserveCapacity(items.count)

        for item in items {
            let displayKey = SiriPhraseNormalizer.normalized(item.displayName)
            let secondaryKey = SiriPhraseNormalizer.normalized(item.secondaryText ?? "")
            let canonicalKey = "\(item.kind.rawValue)|\(displayKey)|\(secondaryKey)"
            if seenKeys.insert(canonicalKey).inserted {
                results.append(item)
            }
        }

        return results
    }

    private static func rankSort(lhs: RankedItem, rhs: RankedItem) -> Bool {
        if lhs.score != rhs.score {
            return lhs.score > rhs.score
        }
        if lhs.item.lastPlayed != rhs.item.lastPlayed {
            return (lhs.item.lastPlayed ?? .distantPast) > (rhs.item.lastPlayed ?? .distantPast)
        }
        if lhs.item.playCount != rhs.item.playCount {
            return (lhs.item.playCount ?? 0) > (rhs.item.playCount ?? 0)
        }
        if lhs.item.trackCount != rhs.item.trackCount {
            return (lhs.item.trackCount ?? 0) > (rhs.item.trackCount ?? 0)
        }
        let nameCompare = lhs.item.displayName.localizedCaseInsensitiveCompare(rhs.item.displayName)
        if nameCompare != .orderedSame {
            return nameCompare == .orderedAscending
        }
        return lhs.item.id.localizedCaseInsensitiveCompare(rhs.item.id) == .orderedAscending
    }
}
