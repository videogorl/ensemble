import EnsembleDomain
import EnsemblePersistence
import EnsembleSupport
import Foundation

@MainActor
public final class MergedAssetResolver {
    public struct ArtistBackdropResolution: Sendable {
        public let name: String
        public let requests: [ArtworkRequest]

        public init(name: String, requests: [ArtworkRequest]) {
            self.name = name
            self.requests = requests
        }
    }

    private let libraryRepository: LibraryRepositoryProtocol
    private let syncCoordinator: SyncCoordinator
    private let visibleCatalogPool: VisibleCatalogPool
    private let hiddenMediaStore: HiddenMediaStore
    private let settingsManager: SettingsManager

    public init(
        libraryRepository: LibraryRepositoryProtocol,
        syncCoordinator: SyncCoordinator,
        visibleCatalogPool: VisibleCatalogPool? = nil,
        accountManager: AccountManager? = nil,
        visibilityStore: LibraryVisibilityStore? = nil,
        hiddenMediaStore: HiddenMediaStore? = nil,
        settingsManager: SettingsManager? = nil
    ) {
        self.libraryRepository = libraryRepository
        self.syncCoordinator = syncCoordinator
        let resolvedHidden = hiddenMediaStore ?? .shared
        self.hiddenMediaStore = resolvedHidden
        self.visibleCatalogPool =
            visibleCatalogPool
            ?? VisibleCatalogPool(
                libraryRepository: libraryRepository,
                accountManager: accountManager,
                visibilityStore: visibilityStore,
                hiddenMediaStore: resolvedHidden
            )
        self.settingsManager = settingsManager ?? SettingsManager()
    }

    public var poolFingerprint: String {
        let visibility = visibleCatalogPool.snapshot()
        let preferred = settingsManager.mergingPreferences.preferredSourceKeys.joined(separator: ",")
        let enabled = visibility.enabledSourceKeys.sorted().joined(separator: ",")
        let hiddenSources = visibility.effectiveHiddenSourceKeys().sorted().joined(separator: ",")
        let focusVisible = visibility.focusVisibleSourceKeys.map { $0.sorted().joined(separator: ",") } ?? "none"
        let hiddenItems = visibility.hiddenMedia.identities.map(\.id).sorted().joined(separator: ",")
        return "\(preferred)|\(enabled)|\(hiddenSources)|\(focusVisible)|\(hiddenItems)"
    }

    public func observePoolChanges<Target: AnyObject>(
        for target: Target,
        onChange: @escaping @MainActor (Target) -> Void
    ) -> [StreamSubscription] {
        var subscriptions: [StreamSubscription] = [
            settingsManager.snapshots()
                .map(\.mergingPreferences.preferredSourceKeys)
                .removeDuplicates()
                .dropFirst()
                .observe(target) { target, _ in onChange(target) }
        ]
        subscriptions += visibleCatalogPool.observeChanges(for: target, onChange: onChange)
        return subscriptions
    }

    public func resolveVisibleMatchingArtists(
        artistID: String,
        artistName: String?,
        albumArtistName: String? = nil,
        sourceKey: String
    ) async -> [Artist] {
        let exactStored: Artist?
        if !artistID.isEmpty,
            let cached = try? await libraryRepository.fetchArtist(
                ratingKey: artistID,
                sourceCompositeKey: sourceKey
            )
        {
            exactStored = Artist(from: cached)
        } else {
            exactStored = nil
        }

        let primaryName = nonEmptyTrimmed(exactStored?.name) ?? nonEmptyTrimmed(artistName)
        let secondaryName = nonEmptyTrimmed(albumArtistName).flatMap { candidate -> String? in
            let normalizedCandidate = DisplayArtist.normalizedName(candidate)
            guard !normalizedCandidate.isEmpty,
                normalizedCandidate != "various artists",
                normalizedCandidate != primaryName.map(DisplayArtist.normalizedName)
            else { return nil }
            return candidate
        }

        var matched: [Artist] = []
        if let primaryName {
            matched = await visibleArtists(matchingName: primaryName, exactStored: exactStored)
        }
        if matched.isEmpty, let secondaryName {
            matched = await visibleArtists(matchingName: secondaryName, exactStored: nil)
        }

        return orderedArtists(matched, preferredFallbackSourceKey: sourceKey)
    }

    public func resolveArtistBackdrop(
        artistID: String,
        artistName: String?,
        albumArtistName: String? = nil,
        sourceKey: String
    ) async -> ArtistBackdropResolution? {
        let candidates = await resolveVisibleMatchingArtists(
            artistID: artistID,
            artistName: artistName,
            albumArtistName: albumArtistName,
            sourceKey: sourceKey
        )

        var requests: [ArtworkRequest] = []
        var seenKeys = Set<String>()
        var resolvedName: String? = candidates.first?.name

        func appendRequest(path: String?, sourceKey: String, ratingKey: String) {
            guard let path, !path.isEmpty else { return }
            let dedupeKey = "\(sourceKey)|\(path)"
            guard seenKeys.insert(dedupeKey).inserted else { return }
            requests.append(
                ArtworkRequest(
                    path: path,
                    sourceKey: sourceKey,
                    ratingKey: ratingKey,
                    fallbackPath: nil,
                    fallbackRatingKey: nil,
                    identity: nil,
                    fallbackIdentity: nil,
                    tier: .hero,
                    priority: .normal
                )
            )
        }

        for candidate in candidates {
            guard !Task.isCancelled else { return nil }
            guard let candidateSourceKey = candidate.sourceCompositeKey else { continue }
            let countBefore = requests.count
            appendRequest(path: candidate.artPath, sourceKey: candidateSourceKey, ratingKey: candidate.id)
            appendRequest(path: candidate.thumbPath, sourceKey: candidateSourceKey, ratingKey: candidate.id)

            if requests.count == countBefore,
                !syncCoordinator.isOffline,
                let remote = try? await syncCoordinator.getArtistBackdrop(
                    artistId: candidate.id,
                    sourceKey: candidateSourceKey
                )
            {
                if resolvedName == nil || resolvedName?.isEmpty == true {
                    resolvedName = remote.name
                }
                appendRequest(path: remote.path, sourceKey: candidateSourceKey, ratingKey: candidate.id)
            }
        }

        if requests.isEmpty, !Task.isCancelled, !syncCoordinator.isOffline,
            isFallbackSourceAllowed(sourceKey: sourceKey, artistID: artistID)
        {
            if !artistID.isEmpty,
                let remote = try? await syncCoordinator.getArtistBackdrop(
                    artistId: artistID,
                    sourceKey: sourceKey
                )
            {
                resolvedName = resolvedName ?? remote.name
                appendRequest(path: remote.path, sourceKey: sourceKey, ratingKey: artistID)
            } else if let remote = try? await syncCoordinator.getArtist(
                artistId: artistID.isEmpty ? nil : artistID,
                name: artistName ?? albumArtistName,
                sourceKey: sourceKey
            ),
                !hiddenMediaStore.snapshot.isHidden(remote)
            {
                resolvedName = resolvedName ?? remote.name
                appendRequest(path: remote.artPath, sourceKey: sourceKey, ratingKey: remote.id)
                appendRequest(path: remote.thumbPath, sourceKey: sourceKey, ratingKey: remote.id)
            }
        }

        guard !Task.isCancelled, !requests.isEmpty else { return nil }
        let finalName =
            nonEmptyTrimmed(resolvedName)
            ?? nonEmptyTrimmed(artistName)
            ?? nonEmptyTrimmed(albumArtistName)
            ?? ""
        return ArtistBackdropResolution(name: finalName, requests: requests)
    }

    public func resolveArtistSlideshowRequests(
        artistID: String,
        artistName: String?,
        albumArtistName: String? = nil,
        sourceKey: String,
        existingRequests: [ArtworkRequest],
        tier: ArtworkRequest.Tier = .hero,
        limit: Int = 6
    ) async -> [ArtworkRequest] {
        let candidates = await resolveVisibleMatchingArtists(
            artistID: artistID,
            artistName: artistName,
            albumArtistName: albumArtistName,
            sourceKey: sourceKey
        )
        return await resolveArtistSlideshowRequests(
            candidates: candidates,
            artistID: artistID,
            sourceKey: sourceKey,
            existingRequests: existingRequests,
            tier: tier,
            limit: limit
        )
    }

    private func resolveArtistSlideshowRequests(
        candidates: [Artist],
        artistID: String,
        sourceKey: String,
        existingRequests: [ArtworkRequest],
        tier: ArtworkRequest.Tier,
        limit: Int
    ) async -> [ArtworkRequest] {
        var combined: [ArtworkRequest] = []
        var seenKeys = Set<String>()

        func append(_ request: ArtworkRequest) {
            guard combined.count < limit,
                let key = Self.artworkDedupeKey(for: request),
                seenKeys.insert(key).inserted
            else { return }
            combined.append(request)
        }

        for source in artworkSourcePairs(candidates: candidates, artistID: artistID, sourceKey: sourceKey)
        where combined.count < limit {
            guard !Task.isCancelled else { return combined }
            let resolved = await syncCoordinator.artistArtworkCandidates(
                artistId: source.artistID,
                sourceKey: source.sourceKey,
                tier: tier,
                limit: limit
            )
            for request in resolved.requests where combined.count < limit {
                append(request)
            }
        }

        for request in existingRequests where combined.count < limit {
            append(request)
        }

        return combined
    }

    public func resolveLockScreenArtworkCandidates(
        artistID: String?,
        artistName: String?,
        sourceKey: String,
        excludingAlbumId: String?,
        limit: Int = 8
    ) async -> [ArtworkRequest] {
        let resolvedArtistID = artistID ?? ""
        let candidates = await resolveVisibleMatchingArtists(
            artistID: resolvedArtistID,
            artistName: artistName,
            sourceKey: sourceKey
        )

        var requests = await resolveArtistSlideshowRequests(
            candidates: candidates,
            artistID: resolvedArtistID,
            sourceKey: sourceKey,
            existingRequests: [],
            tier: .standard,
            limit: limit
        )
        var seenKeys = Set(requests.compactMap(Self.artworkDedupeKey(for:)))

        let albumSources = artworkSourcePairs(
            candidates: candidates,
            artistID: resolvedArtistID,
            sourceKey: sourceKey
        )

        let hiddenMedia = hiddenMediaStore.snapshot
        for source in albumSources where requests.count < limit {
            guard !Task.isCancelled else { return requests }
            guard
                let cachedAlbums = try? await libraryRepository.fetchAlbums(
                    forArtist: source.artistID,
                    sourceCompositeKey: source.sourceKey
                )
            else { continue }

            for cachedAlbum in cachedAlbums where requests.count < limit {
                let album = Album(from: cachedAlbum)
                if source.sourceKey == sourceKey, album.id == excludingAlbumId { continue }
                if hiddenMedia.isHidden(album) { continue }
                guard let path = album.thumbPath, !path.isEmpty else { continue }
                guard seenKeys.insert("\(source.sourceKey)|\(path)").inserted else { continue }
                requests.append(
                    ArtworkRequest(
                        path: path,
                        sourceKey: source.sourceKey,
                        ratingKey: album.id,
                        fallbackPath: nil,
                        fallbackRatingKey: nil,
                        identity: nil,
                        fallbackIdentity: nil,
                        tier: .standard,
                        priority: .normal
                    )
                )
            }
        }

        return requests
    }

    private func artworkSourcePairs(
        candidates: [Artist],
        artistID: String,
        sourceKey: String
    ) -> [(artistID: String, sourceKey: String)] {
        if !candidates.isEmpty {
            return candidates.compactMap { candidate in
                guard let candidateSourceKey = candidate.sourceCompositeKey else { return nil }
                return (candidate.id, candidateSourceKey)
            }
        }
        guard !artistID.isEmpty, isFallbackSourceAllowed(sourceKey: sourceKey, artistID: artistID) else {
            return []
        }
        return [(artistID, sourceKey)]
    }

    private static func artworkDedupeKey(for request: ArtworkRequest) -> String? {
        guard let path = request.path, !path.isEmpty else { return nil }
        return "\(request.sourceKey ?? "")|\(path)"
    }

    private func visibleArtists(matchingName targetName: String, exactStored: Artist?) async -> [Artist] {
        let normalizedTarget = DisplayArtist.normalizedName(targetName)
        guard !normalizedTarget.isEmpty else { return [] }

        var fetched = ((try? await libraryRepository.findArtistsByName(targetName, sourceCompositeKeys: nil)) ?? [])
            .map(Artist.init(from:))
            .filter { DisplayArtist.normalizedName($0.name) == normalizedTarget }

        if Self.needsNormalizedFallbackScan(targetName) {
            let allMatches = ((try? await libraryRepository.fetchArtists()) ?? [])
                .map(Artist.init(from:))
                .filter { DisplayArtist.normalizedName($0.name) == normalizedTarget }
            fetched.append(contentsOf: allMatches)
        }

        if let exactStored, DisplayArtist.normalizedName(exactStored.name) == normalizedTarget {
            fetched.append(exactStored)
        }

        var seenIDs = Set<String>()
        let deduplicated = fetched.filter { seenIDs.insert($0.sourceScopedID).inserted }
        return filterVisibleArtists(deduplicated)
    }

    private func filterVisibleArtists(_ artists: [Artist]) -> [Artist] {
        visibleCatalogPool.filterArtists(artists)
    }

    func orderedArtists(
        _ artists: [Artist],
        preferredFallbackSourceKey: String?
    ) -> [Artist] {
        let preferences = settingsManager.mergingPreferences
        let ranked = artists.enumerated().map {
            offset, artist -> (offset: Int, artist: Artist, rank: Int, isFallbackSource: Bool) in
            (
                offset,
                artist,
                preferences.rank(for: artist.sourceCompositeKey),
                artist.sourceCompositeKey == preferredFallbackSourceKey
            )
        }
        return ranked.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.isFallbackSource != rhs.isFallbackSource { return lhs.isFallbackSource }
            return lhs.offset < rhs.offset
        }.map(\.artist)
    }

    private func isFallbackSourceAllowed(sourceKey: String, artistID: String) -> Bool {
        if !artistID.isEmpty,
            hiddenMediaStore.snapshot.contains(
                HiddenMediaIdentity(kind: .artist, itemID: artistID, sourceCompositeKey: sourceKey)
            )
        {
            return false
        }
        return visibleCatalogPool.isSourceVisible(sourceKey)
    }

    private func nonEmptyTrimmed(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    private static func needsNormalizedFallbackScan(_ name: String) -> Bool {
        name.unicodeScalars.contains { scalar in
            scalar == "’" || scalar == "‘" || scalar == "'" || scalar == "”" || scalar == "“"
                || scalar == "\"" || scalar == "•" || scalar == "·" || scalar == "-"
        }
    }
}
