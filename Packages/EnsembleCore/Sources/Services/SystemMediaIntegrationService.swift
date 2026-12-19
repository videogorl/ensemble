#if !os(tvOS)
import CoreSpotlight
#endif
import EnsembleCloud
import EnsemblePersistence
import EnsembleSiriShared
import EnsembleSupport
import Foundation
import UniformTypeIdentifiers

#if !os(macOS)
import Intents
#endif

public enum PlaybackStartOrigin: String, Codable, Sendable, Equatable {
    case appUI
    case siri
    case appShortcut
    case remoteCommand
    case autoplay
    case gaplessAdvance
    case queueRestoration
    case backgroundRecovery
}

public enum PlaybackStartSource: String, Codable, Sendable, Equatable {
    case track
    case album
    case artist
    case playlist
    case radio
    case downloads
    case unknown

    init(kind: SiriMediaKind) {
        switch kind {
        case .track:
            self = .track
        case .album:
            self = .album
        case .artist:
            self = .artist
        case .playlist:
            self = .playlist
        }
    }

    var siriMediaKind: SiriMediaKind? {
        switch self {
        case .track:
            return .track
        case .album:
            return .album
        case .artist:
            return .artist
        case .playlist:
            return .playlist
        case .radio, .downloads, .unknown:
            return nil
        }
    }
}

public struct PlaybackStartContext: Sendable, Equatable {
    enum Request: Sendable, Equatable {
        case recorded(revision: UInt64)
        case sharedPlaylist(revision: UInt64, generation: Int, service: CloudPlaylistService)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.recorded(leftRevision), .recorded(rightRevision)):
                return leftRevision == rightRevision
            case let (.sharedPlaylist(leftRevision, leftGeneration, leftService),
                      .sharedPlaylist(rightRevision, rightGeneration, rightService)):
                return leftRevision == rightRevision && leftGeneration == rightGeneration && leftService === rightService
            default:
                return false
            }
        }

        @MainActor
        func isCurrent(playbackRevision: UInt64) -> Bool {
            switch self {
            case let .recorded(revision):
                return revision == playbackRevision
            case let .sharedPlaylist(revision, generation, service):
                // The service also checks the store's generation before its account event is delivered.
                return revision == playbackRevision && generation == service.generation
            }
        }
    }

    /// Set when the UI recorded the request before scheduling playback work.
    var request: Request?

    public let origin: PlaybackStartOrigin
    public let source: PlaybackStartSource
    public let reference: SystemMediaReference?
    /// The playlist entries behind the songs being started, when they came from a playlist.
    public let playlistOrigins: PlaylistQueueOrigins
    public let sharedPlaylist: CloudPlaylistService.PersonalTarget?
    /// When supplied, one queue item ID per input track, assigned before the queue is filtered or shuffled.
    var queueItemIDs: [String]?

    public init(
        origin: PlaybackStartOrigin = .appUI,
        source: PlaybackStartSource = .unknown,
        reference: SystemMediaReference? = nil,
        playlistOrigins: PlaylistQueueOrigins = PlaylistQueueOrigins(),
        sharedPlaylist: CloudPlaylistService.PersonalTarget? = nil
    ) {
        self.origin = origin
        self.source = source
        self.reference = reference
        self.playlistOrigins = playlistOrigins
        self.sharedPlaylist = sharedPlaylist
    }

    public static let userInitiated = PlaybackStartContext(origin: .appUI)

    public static func media(
        origin: PlaybackStartOrigin = .appUI,
        source: PlaybackStartSource,
        id: String,
        sourceCompositeKey: String?,
        displayName: String,
        secondaryText: String? = nil,
        playlistOrigins: PlaylistQueueOrigins = PlaylistQueueOrigins()
    ) -> PlaybackStartContext {
        PlaybackStartContext(
            origin: origin,
            source: source,
            reference: source.siriMediaKind.map {
                SystemMediaReference(
                    kind: $0,
                    id: id,
                    sourceCompositeKey: sourceCompositeKey,
                    displayName: displayName,
                    secondaryText: secondaryText
                )
            },
            playlistOrigins: playlistOrigins
        )
    }

    public var isDonationEligible: Bool {
        origin == .appUI && reference != nil
    }
}

#if !os(tvOS)
protocol SystemSpotlightIndexing: AnyObject {
    var isIndexingAvailable: Bool { get }
    func indexSearchableItems(_ items: [CSSearchableItem]) async throws
    func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws
}

final class CoreSpotlightSystemIndex: SystemSpotlightIndexing {
    private let index: CSSearchableIndex

    init(index: CSSearchableIndex = CSSearchableIndex(name: "SystemMedia", protectionClass: FileProtectionType.completeUntilFirstUserAuthentication)) {
        self.index = index
    }

    var isIndexingAvailable: Bool {
        CSSearchableIndex.isIndexingAvailable()
    }

    func indexSearchableItems(_ items: [CSSearchableItem]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            index.indexSearchableItems(items) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws {
        guard !identifiers.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            index.deleteSearchableItems(withIdentifiers: identifiers) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

}

#if !os(macOS)
protocol SystemMediaIntentDonating: AnyObject {
    func donate(_ interaction: INInteraction) async throws
    func deleteInteractions(withIdentifiers identifiers: [String]) async throws
}

protocol SystemMediaArtworkProviding: AnyObject {
    func artworkData(for reference: SystemMediaReference) async -> Data?
}

protocol SystemMediaVocabularyRegistering: AnyObject {
    func setVocabularyStrings(_ vocabulary: NSOrderedSet, of type: INVocabularyStringType)
}

final class LiveSystemMediaIntentDonor: SystemMediaIntentDonating {
    func donate(_ interaction: INInteraction) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            interaction.donate { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func deleteInteractions(withIdentifiers identifiers: [String]) async throws {
        guard !identifiers.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            INInteraction.delete(with: identifiers) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}

final class LocalSystemMediaArtworkProvider: SystemMediaArtworkProviding {
    func artworkData(for reference: SystemMediaReference) async -> Data? {
        await Task.detached(priority: .utility) {
            SystemMediaIntegrationService.localArtworkData(for: reference)
        }.value
    }
}

final class LiveSystemMediaArtworkProvider: SystemMediaArtworkProviding {
    private static let remoteArtworkTimeout: TimeInterval = 8

    private let artworkLoader: ArtworkLoaderProtocol
    private let session: URLSession

    init(
        artworkLoader: ArtworkLoaderProtocol,
        session: URLSession = .shared
    ) {
        self.artworkLoader = artworkLoader
        self.session = session
    }

    func artworkData(for reference: SystemMediaReference) async -> Data? {
        if let localData = await localArtworkData(for: reference) {
            return localData
        }

        guard let artworkPath = reference.artworkPath, !artworkPath.isEmpty else {
            return nil
        }

        let request = ArtworkRequest(
            path: artworkPath,
            sourceKey: reference.sourceCompositeKey,
            ratingKey: reference.artworkCacheKey ?? reference.id,
            fallbackPath: nil,
            fallbackRatingKey: nil,
            identity: nil,
            fallbackIdentity: nil,
            tier: .standard,
            priority: .low
        )
        guard case .resolved(let artwork) = await artworkLoader.resolve(request) else {
            return nil
        }
        let artworkURL = artwork.url

        if artworkURL.isFileURL {
            return await Task.detached(priority: .utility) {
                SystemMediaIntegrationService.artworkData(at: artworkURL)
            }.value
        }

        do {
            let request = URLRequest(
                url: artworkURL,
                cachePolicy: .returnCacheDataElseLoad,
                timeoutInterval: Self.remoteArtworkTimeout
            )
            let (data, response) = try await session.data(for: request)
            guard Self.isSuccessfulArtworkResponse(response),
                  SystemMediaIntegrationService.isValidSystemArtworkData(data) else {
                return nil
            }
            return data
        } catch {
            EnsembleLogger.debug("[SystemMedia] Failed to fetch suggestion artwork: \(error.localizedDescription)")
            return nil
        }
    }

    private func localArtworkData(for reference: SystemMediaReference) async -> Data? {
        await Task.detached(priority: .utility) {
            SystemMediaIntegrationService.localArtworkData(for: reference)
        }.value
    }

    private static func isSuccessfulArtworkResponse(_ response: URLResponse) -> Bool {
        guard let httpResponse = response as? HTTPURLResponse else {
            return true
        }
        return (200...299).contains(httpResponse.statusCode)
    }
}

final class LiveSystemMediaVocabularyRegistrar: SystemMediaVocabularyRegistering {
    func setVocabularyStrings(_ vocabulary: NSOrderedSet, of type: INVocabularyStringType) {
        INVocabulary.shared().setVocabularyStrings(vocabulary, of: type)
    }
}
#endif

@MainActor
public final class SystemMediaIntegrationService {
    private static let spotlightChunkSize = 200
    private static let spotlightFullRefreshInterval: TimeInterval = 24 * 60 * 60
    private static let spotlightLastFullRefreshKey = "SystemMediaIntegrationService.lastSpotlightFullRefresh"
    /// Bumped when what Spotlight holds for a kind of item changes shape. A device below it is reconciled once: items
    /// an earlier build indexed that the current projection no longer presents are deleted, whatever the stored
    /// baseline says, and every presented playlist is indexed again whatever the baseline says it already holds.
    /// 1: playlists are indexed as the playlist screen shows them. 2: also re-adds presented playlists a baseline
    /// wrongly recorded as indexed (a pass that deleted an item and stopped before indexing its replacement).
    private static let spotlightProjectionVersionKey = "SystemMediaIntegrationService.spotlightProjectionVersion"
    private static let spotlightProjectionVersion = 2
    /// A Spotlight refresh that was skipped or paused because the app was not active; it runs on the next activation.
    private var spotlightRefreshDeferred = false
    private static let siriVocabularyLimit = 750
    nonisolated static let maximumSystemArtworkBytes = 5 * 1024 * 1024

    private let siriMediaIndexStore: SiriMediaIndexStore
    private let mediaUserContextManager: SiriMediaUserContextManager
    private let spotlightIndex: SystemSpotlightIndexing
    private weak var foregroundWorkScheduler: ForegroundWorkScheduling?
    private var catalogSubscription: StreamSubscription?
    private weak var libraryChanges: LibraryChanges?
    private var indexedRevision: UInt64?
    private var indexedHiddenMedia: HiddenMediaSnapshot?
    /// How the playlist screen presents playlists; Spotlight indexes the same rows, and each completed catalog
    /// refresh publishes it for the Siri extension together with the index it was computed for.
    var playlistPresentationPublisher: SiriPlaylistPresentationPublisher?
    /// A merge or visibility change that arrives while Spotlight is indexing runs one more pass afterwards.
    private lazy var spotlightRefresher = TrailingRefreshRunner { [weak self] in
        await self?.performSpotlightIndexRefresh()
        return true
    }
    private lazy var siriCatalogRefresher = TrailingRefreshRunner { [weak self] in
        await self?.performSiriCatalogRefresh() ?? false
    }
    private var registeredSiriVocabulary: ([String], [String])?

    #if !os(macOS)
    private let intentDonor: SystemMediaIntentDonating
    private let artworkProvider: SystemMediaArtworkProviding
    private let vocabularyRegistrar: SystemMediaVocabularyRegistering
    #endif

    public convenience init(
        siriMediaIndexStore: SiriMediaIndexStore,
        mediaUserContextManager: SiriMediaUserContextManager,
        artworkLoader: ArtworkLoaderProtocol? = nil,
        libraryChanges: LibraryChanges? = nil,
        foregroundWorkScheduler: ForegroundWorkScheduling? = nil
    ) {
        #if os(macOS)
        self.init(
            siriMediaIndexStore: siriMediaIndexStore,
            mediaUserContextManager: mediaUserContextManager,
            spotlightIndex: CoreSpotlightSystemIndex(),
            libraryChanges: libraryChanges,
            foregroundWorkScheduler: foregroundWorkScheduler
        )
        #else
        self.init(
            siriMediaIndexStore: siriMediaIndexStore,
            mediaUserContextManager: mediaUserContextManager,
            spotlightIndex: CoreSpotlightSystemIndex(),
            intentDonor: LiveSystemMediaIntentDonor(),
            artworkProvider: artworkLoader.map { LiveSystemMediaArtworkProvider(artworkLoader: $0) }
                ?? LocalSystemMediaArtworkProvider(),
            vocabularyRegistrar: LiveSystemMediaVocabularyRegistrar(),
            libraryChanges: libraryChanges,
            foregroundWorkScheduler: foregroundWorkScheduler
        )
        #endif
    }

    #if os(macOS)
    init(
        siriMediaIndexStore: SiriMediaIndexStore,
        mediaUserContextManager: SiriMediaUserContextManager,
        spotlightIndex: SystemSpotlightIndexing,
        libraryChanges: LibraryChanges? = nil,
        foregroundWorkScheduler: ForegroundWorkScheduling? = nil
    ) {
        self.siriMediaIndexStore = siriMediaIndexStore
        self.mediaUserContextManager = mediaUserContextManager
        self.spotlightIndex = spotlightIndex
        self.foregroundWorkScheduler = foregroundWorkScheduler
        observeCatalogChanges(libraryChanges)
    }
    #else
    init(
        siriMediaIndexStore: SiriMediaIndexStore,
        mediaUserContextManager: SiriMediaUserContextManager,
        spotlightIndex: SystemSpotlightIndexing,
        intentDonor: SystemMediaIntentDonating,
        artworkProvider: SystemMediaArtworkProviding,
        vocabularyRegistrar: SystemMediaVocabularyRegistering,
        libraryChanges: LibraryChanges? = nil,
        foregroundWorkScheduler: ForegroundWorkScheduling? = nil
    ) {
        self.siriMediaIndexStore = siriMediaIndexStore
        self.mediaUserContextManager = mediaUserContextManager
        self.spotlightIndex = spotlightIndex
        self.intentDonor = intentDonor
        self.artworkProvider = artworkProvider
        self.vocabularyRegistrar = vocabularyRegistrar
        self.foregroundWorkScheduler = foregroundWorkScheduler
        observeCatalogChanges(libraryChanges)
    }
    #endif

    /// Rebuilds the Spotlight index and Siri's media context when the shown catalog changes.
    private func observeCatalogChanges(_ libraryChanges: LibraryChanges?) {
        self.libraryChanges = libraryChanges
        catalogSubscription = libraryChanges?.events([.catalogChanged]).observe(self) { service, _ in
            Task {
                await service.mediaUserContextManager.updateMediaUserContext()
                await service.refreshSpotlightIndex()
            }
        }
    }

    public func donatePlaybackStart(
        reference: SystemMediaReference,
        shuffle: Bool,
        origin: PlaybackStartOrigin
    ) async {
        guard origin == .appUI else {
            EnsembleLogger.debug("[SystemMedia] Skipping playback donation for origin=\(origin.rawValue)")
            return
        }

        #if os(macOS)
        EnsembleLogger.debug("[SystemMedia] Playback donation skipped on macOS")
        #else
        let artworkData = await artworkProvider.artworkData(for: reference)
        let intent = Self.makePlayMediaIntent(
            reference: reference,
            shuffle: shuffle,
            artworkData: artworkData
        )
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.identifier = Self.donationIdentifier(reference: reference, shuffle: shuffle)
        interaction.groupIdentifier = Self.donationGroupIdentifier(for: reference)
        interaction.direction = .outgoing

        do {
            try await intentDonor.donate(interaction)
            EnsembleLogger.debug("[SystemMedia] Donated PlayMedia start kind=\(reference.kind.rawValue) id=\(reference.id) source=\(reference.sourceCompositeKey ?? "nil") shuffle=\(shuffle)")
        } catch {
            EnsembleLogger.debug("[SystemMedia] Failed PlayMedia donation kind=\(reference.kind.rawValue) id=\(reference.id): \(error.localizedDescription)")
        }
        #endif
    }

    public func refreshSpotlightIndex() async {
        _ = await spotlightRefresher.run()
    }

    /// Notes that a Spotlight refresh could not run now (the app was not active).
    public func deferSpotlightRefresh() {
        spotlightRefreshDeferred = true
    }

    /// Runs the Spotlight refresh that was deferred while the app was not active, if there was one.
    public func resumeDeferredSpotlightRefresh() async {
        guard spotlightRefreshDeferred else { return }
        await refreshSpotlightIndex()
    }

    /// Refreshes the shared local catalog used by Siri and App Shortcuts.
    /// This does not invoke Core Spotlight and is safe in a background refresh.
    @discardableResult
    public func refreshSiriCatalog() async -> Bool {
        await siriCatalogRefresher.run()
    }

    private func performSiriCatalogRefresh() async -> Bool {
        do {
            try RefreshExecution.checkCancellation()
            let hadSpotlightBaseline = await siriMediaIndexStore.hasSpotlightAppliedIndex()
            if !hadSpotlightBaseline {
                UserDefaults.standard.removeObject(forKey: Self.spotlightLastFullRefreshKey)
            }

            let previousIndex = await siriMediaIndexStore.loadIndexUnbounded()
            try RefreshExecution.checkCancellation()
            let revision = libraryChanges?.catalogIndexRevision
            let hiddenMedia = HiddenMediaStore.shared.snapshot
            let refreshedIndex: SiriMediaIndex
            if let revision, revision == indexedRevision, hiddenMedia == indexedHiddenMedia, let previousIndex {
                refreshedIndex = previousIndex
            } else {
                guard let rebuilt = await siriMediaIndexStore.rebuildIndex(previousIndex: previousIndex) else {
                    return false
                }
                try RefreshExecution.checkCancellation()
                refreshedIndex = rebuilt
                indexedRevision = revision
                indexedHiddenMedia = hiddenMedia
            }
            await playlistPresentationPublisher?.publish(for: refreshedIndex)
            // Siri's playlist vocabulary is what the playlist screen shows (one owner; Spotlight's pass no longer
            // overwrites it with a different set), so a hidden source's playlists are never registered.
            refreshSiriVocabulary(from: Self.spotlightIndex(
                from: refreshedIndex,
                presentation: playlistPresentationPublisher?.presentation(for: refreshedIndex) ?? SiriPlaylistPresentation()
            ))
            return true
        } catch {
            return false
        }
    }

    private func performSpotlightIndexRefresh() async {
        if let foregroundWorkScheduler {
            guard await foregroundWorkScheduler.waitUntilAllowed(.systemMediaIndexing, policy: .idleOnly) else {
                EnsembleLogger.debug("[SystemMedia] Spotlight refresh skipped; foreground work is not available")
                spotlightRefreshDeferred = true
                // Spotlight waits for the foreground; the shared catalog Shortcuts and Siri read does not.
                _ = await refreshSiriCatalog()
                return
            }
        }

        spotlightRefreshDeferred = false
        let hadSpotlightBaseline = await siriMediaIndexStore.hasSpotlightAppliedIndex()
        _ = await refreshSiriCatalog()
        guard let fullIndex = await siriMediaIndexStore.loadIndexUnbounded() else {
            EnsembleLogger.debug("[SystemMedia] Spotlight refresh skipped; no media index")
            return
        }
        // Spotlight lists playlists as the app does, so its applied baseline is the presented index and the diff
        // below removes per-source items a merge or visibility change makes redundant.
        let index = Self.spotlightIndex(
            from: fullIndex,
            presentation: playlistPresentationPublisher?.presentation(for: fullIndex) ?? SiriPlaylistPresentation()
        )

        let appliedIndex = await siriMediaIndexStore.loadSpotlightAppliedIndex()
        var staleReferences = Self.staleSystemMediaReferences(previous: appliedIndex, current: index)
        let needsProjectionReconcile = UserDefaults.standard.integer(forKey: Self.spotlightProjectionVersionKey) < Self.spotlightProjectionVersion
        if needsProjectionReconcile {
            // An earlier build may have indexed every source's playlist under a baseline that did not record it.
            let shown = Set(index.items.map { Self.spotlightIdentifier(for: $0.reference) })
            staleReferences += fullIndex.items
                .filter { $0.kind == .playlist && !shown.contains(Self.spotlightIdentifier(for: $0.reference)) }
                .map(\.reference)
        }
        do {
            try RefreshExecution.checkCancellation()
        } catch {
            return
        }
        let deletionsSucceeded = await deleteUnavailableSystemMediaAndReport(staleReferences)

        guard spotlightIndex.isIndexingAvailable else {
            EnsembleLogger.debug("[SystemMedia] Spotlight indexing unavailable")
            return
        }

        let lastFullRefresh = UserDefaults.standard.object(forKey: Self.spotlightLastFullRefreshKey) as? Date
        let refreshDue =
            lastFullRefresh.map {
                Date().timeIntervalSince($0) >= Self.spotlightFullRefreshInterval
            } ?? true
        let requiresFullRefresh = !hadSpotlightBaseline || appliedIndex == nil || refreshDue
        var indexItems = Self.spotlightItemsToIndex(
            previous: appliedIndex,
            current: index,
            requiresFullRefresh: requiresFullRefresh
        )
        if needsProjectionReconcile {
            let queued = Set(indexItems.map(\.reference.sourceScopedIdentifier))
            indexItems += index.items.filter { $0.kind == .playlist && !queued.contains($0.reference.sourceScopedIdentifier) }
        }
        guard !indexItems.isEmpty || !staleReferences.isEmpty || requiresFullRefresh else {
            EnsembleLogger.debug("[SystemMedia] Spotlight index unchanged; skipped update")
            // Nothing stale was found, so the reconcile is done.
            UserDefaults.standard.set(Self.spotlightProjectionVersion, forKey: Self.spotlightProjectionVersionKey)
            return
        }

        // Deletions are applied now, so the baseline must stop claiming those items before anything can interrupt this
        // pass: otherwise a later pass that wants one of them back finds it "already indexed" and never adds it.
        if deletionsSucceeded, !staleReferences.isEmpty, let appliedIndex {
            try? await siriMediaIndexStore.saveSpotlightAppliedIndex(Self.baseline(removing: staleReferences, from: appliedIndex))
        }

        let availableArtworkFilenames = Self.cachedArtworkFilenames()
        var indexedCount = 0
        do {
            for chunk in indexItems.chunked(into: Self.spotlightChunkSize) {
                try RefreshExecution.checkCancellation()
                if let foregroundWorkScheduler,
                   !foregroundWorkScheduler.isIdleForNonessentialWork {
                    EnsembleLogger.debug("[SystemMedia] Spotlight refresh paused after \(indexedCount)/\(indexItems.count) media items; foreground work became active")
                    spotlightRefreshDeferred = true
                    return
                }

                let items = Self.makeSpotlightItems(
                    from: chunk,
                    availableArtworkFilenames: availableArtworkFilenames
                )
                try await spotlightIndex.indexSearchableItems(items)
                indexedCount += items.count
                await Task.yield()
            }
            try RefreshExecution.checkCancellation()
            guard deletionsSucceeded else {
                EnsembleLogger.debug("[SystemMedia] Spotlight refresh left unacknowledged because deletions did not complete")
                return
            }
            try await siriMediaIndexStore.saveSpotlightAppliedIndex(index)
            if needsProjectionReconcile {
                UserDefaults.standard.set(Self.spotlightProjectionVersion, forKey: Self.spotlightProjectionVersionKey)
            }
            if requiresFullRefresh {
                UserDefaults.standard.set(Date(), forKey: Self.spotlightLastFullRefreshKey)
            }
            EnsembleLogger.debug("[SystemMedia] Spotlight indexed \(indexedCount) \(requiresFullRefresh ? "full" : "changed") media items")
        } catch is CancellationError {
            EnsembleLogger.debug("[SystemMedia] Spotlight refresh cancelled before acknowledgment")
        } catch {
            EnsembleLogger.debug("[SystemMedia] Spotlight indexing failed: \(error.localizedDescription)")
        }
    }

    private func deleteUnavailableSystemMediaAndReport(_ references: [SystemMediaReference]) async -> Bool {
        guard !references.isEmpty else { return true }

        let identifiers = Array(Set(references.map(Self.spotlightIdentifier(for:)))).sorted()
        var succeeded = true
        if spotlightIndex.isIndexingAvailable {
            do {
                try await spotlightIndex.deleteSearchableItems(withIdentifiers: identifiers)
                EnsembleLogger.debug("[SystemMedia] Spotlight deleted \(identifiers.count) unavailable media items")
            } catch {
                EnsembleLogger.debug("[SystemMedia] Spotlight item deletion failed: \(error.localizedDescription)")
                succeeded = false
            }
        } else {
            succeeded = false
        }

        #if !os(macOS)
        let donationIdentifiers = Array(Set(references.flatMap(Self.donationIdentifiers(for:)))).sorted()
        do {
            try await intentDonor.deleteInteractions(withIdentifiers: donationIdentifiers)
            EnsembleLogger.debug("[SystemMedia] Deleted \(donationIdentifiers.count) unavailable Siri media donations")
        } catch {
            EnsembleLogger.debug("[SystemMedia] Siri media donation deletion failed: \(error.localizedDescription)")
            succeeded = false
        }
        #endif

        return succeeded
    }

    public func updateMediaUserContext() async {
        await mediaUserContextManager.updateMediaUserContext()
    }

    private func refreshSiriVocabulary(from index: SiriMediaIndex) {
        #if os(iOS)
        let playlistTitles = Self.siriVocabularyStrings(
            from: index.items,
            kind: .playlist,
            limit: Self.siriVocabularyLimit
        )
        let artistNames = Self.siriVocabularyStrings(
            from: index.items,
            kind: .artist,
            limit: Self.siriVocabularyLimit
        )
        guard registeredSiriVocabulary?.0 != playlistTitles
                || registeredSiriVocabulary?.1 != artistNames else {
            EnsembleLogger.debug("[SystemMedia] Siri vocabulary unchanged; skipped registration")
            return
        }
        registeredSiriVocabulary = (playlistTitles, artistNames)

        vocabularyRegistrar.setVocabularyStrings(
            NSOrderedSet(array: playlistTitles),
            of: .mediaPlaylistTitle
        )
        vocabularyRegistrar.setVocabularyStrings(
            NSOrderedSet(array: artistNames),
            of: .mediaMusicArtistName
        )

        EnsembleLogger.debug("[SystemMedia] Registered Siri vocabulary playlists=\(playlistTitles.count) artists=\(artistNames.count)")
        #endif
    }

    /// The index as Spotlight should hold it: playlists per `SiriPlaylistRows`, every other kind exactly as indexed.
    static func spotlightIndex(from index: SiriMediaIndex, presentation: SiriPlaylistPresentation) -> SiriMediaIndex {
        let playlists = index.items.filter { $0.kind == .playlist }
        let presented = Dictionary(
            SiriPlaylistRows.deduplicated(SiriPlaylistRows.presented(
                playlists,
                among: playlists,
                preferences: presentation.preferences,
                isSourceVisible: presentation.isSourceVisible
            )).map { ($0.reference.sourceScopedIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // A merged group's one result carries the group's total length, as the playlist screen shows it.
        var totals: [String: Double] = [:]
        if presentation.preferences.isEnabled, presentation.preferences.mergePlaylists {
            for playlist in playlists where presentation.isSourceVisible(playlist.sourceCompositeKey) {
                totals[PlexPlaylistMergeRules.key(title: playlist.displayName, isSmart: playlist.isSmartPlaylist ?? false), default: 0] += playlist.duration ?? 0
            }
        }
        let items = index.items.compactMap { item -> SiriMediaIndexItem? in
            guard item.kind == .playlist else { return item }
            guard var shown = presented[item.reference.sourceScopedIdentifier] else { return nil }
            if let total = totals[PlexPlaylistMergeRules.key(title: shown.displayName, isSmart: shown.isSmartPlaylist ?? false)], total > 0 {
                shown.duration = total
            }
            return shown
        }
        return SiriMediaIndex(schemaVersion: index.schemaVersion, generatedAt: index.generatedAt, items: items)
    }

    static func makeSpotlightItems(
        from indexItems: [SiriMediaIndexItem],
        availableArtworkFilenames: Set<String>? = nil
    ) -> [CSSearchableItem] {
        let artworkFilenames = availableArtworkFilenames ?? cachedArtworkFilenames()
        return indexItems.map { item in
            let reference = item.reference
            let attributeSet = makeSpotlightAttributeSet(
                for: item,
                availableArtworkFilenames: artworkFilenames
            )
            let searchableItem = CSSearchableItem(
                uniqueIdentifier: spotlightIdentifier(for: reference),
                domainIdentifier: spotlightDomainIdentifier(for: reference),
                attributeSet: attributeSet
            )
            searchableItem.expirationDate = Date.distantFuture
            return searchableItem
        }
    }

    static func makeSpotlightAttributeSet(
        for item: SiriMediaIndexItem,
        availableArtworkFilenames: Set<String>? = nil
    ) -> CSSearchableItemAttributeSet {
        let attributeSet = CSSearchableItemAttributeSet(contentType: .audio)
        attributeSet.title = item.displayName
        attributeSet.displayName = item.displayName
        attributeSet.contentDescription = item.secondaryText
        attributeSet.artist = item.artistName ?? item.secondaryText
        attributeSet.album = item.albumTitle
        attributeSet.duration = item.duration.map(NSNumber.init(value:))
        attributeSet.keywords = spotlightKeywords(for: item)
        attributeSet.domainIdentifier = spotlightDomainIdentifier(for: item.reference)
        attributeSet.thumbnailURL = localArtworkURL(
            for: item,
            availableArtworkFilenames: availableArtworkFilenames
        )
        return attributeSet
    }

    static func spotlightIdentifier(for reference: SystemMediaReference) -> String {
        SystemMediaSpotlightIdentity.spotlightIdentifier(for: reference)
    }

    static func spotlightDomainIdentifier(for reference: SystemMediaReference) -> String {
        let source = sanitizeDomainComponent(reference.sourceCompositeKey ?? "local")
        return "ensemble.\(source).\(reference.kind.rawValue)"
    }

    static func donationIdentifier(reference: SystemMediaReference, shuffle: Bool) -> String {
        "ensemble.play.\(reference.sourceScopedIdentifier).shuffle.\(shuffle ? "1" : "0")"
    }

    static func donationIdentifiers(for reference: SystemMediaReference) -> [String] {
        [
            donationIdentifier(reference: reference, shuffle: false),
            donationIdentifier(reference: reference, shuffle: true)
        ]
    }

    static func donationGroupIdentifier(for reference: SystemMediaReference) -> String {
        "ensemble.play.\(reference.kind.rawValue)"
    }

    static func staleSystemMediaReferences(previous: SiriMediaIndex?, current: SiriMediaIndex) -> [SystemMediaReference] {
        guard let previous else { return [] }
        let currentIdentifiers = Set(current.items.map { spotlightIdentifier(for: $0.reference) })

        return previous.items.compactMap { item in
            let reference = item.reference
            guard !currentIdentifiers.contains(spotlightIdentifier(for: reference)) else {
                return nil
            }
            return reference
        }
    }

    /// `baseline` without the items whose Spotlight entries were just deleted.
    static func baseline(removing references: [SystemMediaReference], from baseline: SiriMediaIndex) -> SiriMediaIndex {
        let removed = Set(references.map(\.sourceScopedIdentifier))
        return SiriMediaIndex(
            schemaVersion: baseline.schemaVersion,
            generatedAt: baseline.generatedAt,
            items: baseline.items.filter { !removed.contains($0.reference.sourceScopedIdentifier) }
        )
    }

    static func spotlightItemsToIndex(
        previous: SiriMediaIndex?,
        current: SiriMediaIndex,
        requiresFullRefresh: Bool
    ) -> [SiriMediaIndexItem] {
        guard !requiresFullRefresh,
              let previous,
              previous.schemaVersion == current.schemaVersion else {
            return current.items
        }

        let previousItems = Dictionary(
            previous.items.map { ($0.reference.sourceScopedIdentifier, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        return current.items.filter {
            previousItems[$0.reference.sourceScopedIdentifier] != $0
        }
    }

    #if !os(macOS)
    static func makePlayMediaIntent(
        reference: SystemMediaReference,
        shuffle: Bool,
        artworkData: Data? = nil
    ) -> INPlayMediaIntent {
        let item = makeMediaItem(reference: reference, artworkData: artworkData)
        let mediaItems = reference.kind == .track ? [item] : nil
        let mediaContainer = reference.kind == .track ? nil : item

        return INPlayMediaIntent(
            mediaItems: mediaItems,
            mediaContainer: mediaContainer,
            playShuffled: shuffle,
            playbackRepeatMode: .unknown,
            resumePlayback: nil,
            playbackQueueLocation: .unknown,
            playbackSpeed: nil,
            mediaSearch: makeMediaSearch(reference: reference)
        )
    }

    private static func makeMediaSearch(reference: SystemMediaReference) -> INMediaSearch {
        let mediaName: String?
        let artistName: String?
        switch reference.kind {
        case .artist:
            mediaName = nil
            artistName = reference.displayName
        case .track:
            mediaName = reference.displayName
            artistName = reference.artistName ?? reference.secondaryText
        case .album, .playlist:
            mediaName = reference.displayName
            artistName = reference.artistName
        }

        return INMediaSearch(
            mediaType: mediaSearchType(for: reference.kind),
            sortOrder: .unknown,
            mediaName: mediaName,
            artistName: artistName,
            albumName: reference.kind == .album ? reference.displayName : nil,
            genreNames: nil,
            moodNames: nil,
            releaseDate: nil,
            reference: .unknown,
            mediaIdentifier: reference.sourceScopedIdentifier
        )
    }

    private static func makeMediaItem(
        reference: SystemMediaReference,
        artworkData: Data?
    ) -> INMediaItem {
        let artwork: INImage?
        if let artworkData {
            artwork = INImage(imageData: artworkData)
        } else if let artworkURL = localArtworkURL(for: reference) {
            artwork = INImage(url: artworkURL)
        } else {
            artwork = nil
        }

        return INMediaItem(
            identifier: reference.sourceScopedIdentifier,
            title: reference.displayName,
            type: mediaItemType(for: reference.kind),
            artwork: artwork,
            artist: reference.artistName ?? reference.secondaryText
        )
    }

    private static func mediaItemType(for kind: SiriMediaKind) -> INMediaItemType {
        switch kind {
        case .track:
            return .song
        case .album:
            return .album
        case .artist:
            return .artist
        case .playlist:
            return .playlist
        }
    }

    private static func mediaSearchType(for kind: SiriMediaKind) -> INMediaItemType {
        switch kind {
        case .track:
            return .song
        case .album:
            return .album
        case .artist:
            return .music
        case .playlist:
            return .playlist
        }
    }
    #endif

    static func siriVocabularyStrings(
        from indexItems: [SiriMediaIndexItem],
        kind: SiriMediaKind,
        limit: Int
    ) -> [String] {
        guard limit > 0 else { return [] }

        let rankedItems = indexItems
            .filter { $0.kind == kind }
            .sorted(by: vocabularyPrioritySort)

        var seen = Set<String>()
        var strings: [String] = []
        strings.reserveCapacity(Swift.min(limit, rankedItems.count))

        let variantGroups = rankedItems.map {
            siriVocabularyVariants(for: $0.displayName, kind: kind)
        }

        for variants in variantGroups {
            guard let primary = variants.first else { continue }
            appendVocabularyString(primary, seen: &seen, strings: &strings)
            if strings.count >= limit {
                return strings
            }
        }

        for variants in variantGroups {
            for variant in variants.dropFirst() {
                appendVocabularyString(variant, seen: &seen, strings: &strings)
                if strings.count >= limit {
                    return strings
                }
            }
        }

        return strings
    }

    private static func appendVocabularyString(
        _ variant: String,
        seen: inout Set<String>,
        strings: inout [String]
    ) {
        let key = SiriPhraseNormalizer.basic(variant)
        guard !key.isEmpty, seen.insert(key).inserted else { return }
        strings.append(variant)
    }

    static func siriVocabularyVariants(
        for displayName: String,
        kind: SiriMediaKind? = nil
    ) -> [String] {
        let trimmed = displayName
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !trimmed.isEmpty else { return [] }

        var variants = [trimmed]

        if trimmed.range(of: "\\bvideo\\b", options: [.regularExpression, .caseInsensitive]) != nil {
            variants.append(replacingWord("video", with: "videos", in: trimmed))
        }

        let words = trimmed.split(separator: " ").map(String.init)
        if let first = words.first,
           first.caseInsensitiveCompare("music") == .orderedSame,
           words.count > 1 {
            let withoutLeadingMusic = words.dropFirst().joined(separator: " ")
            variants.append(withoutLeadingMusic)
            if withoutLeadingMusic.range(of: "\\bvideo\\b", options: [.regularExpression, .caseInsensitive]) != nil {
                variants.append(replacingWord("video", with: "videos", in: withoutLeadingMusic))
            }
        }

        if kind == .playlist {
            let baseVariants = variants
            for variant in baseVariants {
                variants.append("\(variant) playlist")
                variants.append("playlist \(variant)")
                variants.append("the playlist \(variant)")
            }
        }

        var seen = Set<String>()
        return variants.filter { variant in
            let key = SiriPhraseNormalizer.basic(variant)
            return !key.isEmpty && seen.insert(key).inserted
        }
    }

    private static func spotlightKeywords(for item: SiriMediaIndexItem) -> [String] {
        [
            item.kind.rawValue,
            item.displayName,
            item.secondaryText,
            item.albumTitle,
            item.artistName,
            item.genre
        ]
        .compactMap { $0 }
        .flatMap { value in
            value
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
    }

    nonisolated static func localArtworkURL(
        for item: SiriMediaIndexItem,
        artworkDirectory: URL = ArtworkDownloadManager.artworkDirectory,
        fileManager: FileManager = .default,
        availableArtworkFilenames: Set<String>? = nil
    ) -> URL? {
        localArtworkURL(
            cacheKey: item.artworkCacheKey,
            cacheType: item.artworkCacheType,
            sourceCompositeKey: item.sourceCompositeKey,
            artworkPath: item.artworkPath,
            fallbackKey: item.id,
            fallbackType: defaultArtworkCacheType(for: item.kind),
            artworkDirectory: artworkDirectory,
            fileManager: fileManager,
            availableArtworkFilenames: availableArtworkFilenames
        )
    }

    nonisolated static func localArtworkURL(
        for reference: SystemMediaReference,
        artworkDirectory: URL = ArtworkDownloadManager.artworkDirectory,
        fileManager: FileManager = .default,
        availableArtworkFilenames: Set<String>? = nil
    ) -> URL? {
        localArtworkURL(
            cacheKey: reference.artworkCacheKey,
            cacheType: reference.artworkCacheType,
            sourceCompositeKey: reference.sourceCompositeKey,
            artworkPath: reference.artworkPath,
            fallbackKey: reference.id,
            fallbackType: defaultArtworkCacheType(for: reference.kind),
            artworkDirectory: artworkDirectory,
            fileManager: fileManager,
            availableArtworkFilenames: availableArtworkFilenames
        )
    }

    nonisolated static func localArtworkData(
        for reference: SystemMediaReference,
        artworkDirectory: URL = ArtworkDownloadManager.artworkDirectory,
        fileManager: FileManager = .default,
        availableArtworkFilenames: Set<String>? = nil
    ) -> Data? {
        guard let url = localArtworkURL(
            for: reference,
            artworkDirectory: artworkDirectory,
            fileManager: fileManager,
            availableArtworkFilenames: availableArtworkFilenames
        ) else {
            return nil
        }
        return artworkData(at: url, fileManager: fileManager)
    }

    nonisolated static func artworkData(
        at url: URL,
        fileManager: FileManager = .default
    ) -> Data? {
        if url.isFileURL,
           let attributes = try? fileManager.attributesOfItem(atPath: url.path),
           let fileSize = attributes[.size] as? NSNumber,
           fileSize.intValue > maximumSystemArtworkBytes {
            return nil
        }

        guard let data = try? Data(contentsOf: url),
              isValidSystemArtworkData(data) else {
            return nil
        }
        return data
    }

    nonisolated static func isValidSystemArtworkData(_ data: Data) -> Bool {
        !data.isEmpty && data.count <= maximumSystemArtworkBytes
    }

    nonisolated private static func localArtworkURL(
        cacheKey: String?,
        cacheType: SiriMediaArtworkCacheType?,
        sourceCompositeKey: String?,
        artworkPath: String?,
        fallbackKey: String,
        fallbackType: SiriMediaArtworkCacheType?,
        artworkDirectory: URL,
        fileManager: FileManager,
        availableArtworkFilenames: Set<String>?
    ) -> URL? {
        var candidates: [(String, SiriMediaArtworkCacheType)] = []
        if let cacheKey, let cacheType {
            candidates.append((cacheKey, cacheType))
        }

        if let pathKey = ratingKey(fromArtworkPath: artworkPath) {
            let pathType = cacheType ?? fallbackType ?? .album
            candidates.append((pathKey, pathType))
        }

        if let fallbackType {
            candidates.append((fallbackKey, fallbackType))
        }

        if let cacheKey {
            candidates.append(contentsOf: artworkFallbackTypes.map { (cacheKey, $0) })
        }

        if let pathKey = ratingKey(fromArtworkPath: artworkPath) {
            candidates.append(contentsOf: artworkFallbackTypes.map { (pathKey, $0) })
        }

        candidates.append(contentsOf: artworkFallbackTypes.map { (fallbackKey, $0) })

        var seen = Set<String>()
        for (key, type) in candidates {
            guard let artworkType = ArtworkType(rawValue: type.rawValue) else { continue }
            // A source-less legacy filename is ambiguous once provider identity is known.
            // Scoped callers wait for the cache manager's validated migration/refetch path.
            let filename = ArtworkDownloadManager.cacheFilename(
                ratingKey: key,
                type: artworkType,
                sourceCompositeKey: sourceCompositeKey
            )
            guard seen.insert(filename).inserted else { continue }
            let url = artworkDirectory.appendingPathComponent(filename)
            if availableArtworkFilenames?.contains(filename) == true
                || (availableArtworkFilenames == nil && fileManager.fileExists(atPath: url.path)) {
                return url
            }
        }

        return nil
    }

    nonisolated private static let artworkFallbackTypes: [SiriMediaArtworkCacheType] = [
        .album,
        .artist,
        .playlist,
        .track
    ]

    nonisolated private static func defaultArtworkCacheType(for kind: SiriMediaKind) -> SiriMediaArtworkCacheType? {
        switch kind {
        case .track:
            return .album
        case .album:
            return .album
        case .artist:
            return .artist
        case .playlist:
            return .playlist
        }
    }

    nonisolated private static func ratingKey(fromArtworkPath path: String?) -> String? {
        guard let path else { return nil }
        let components = path.split(separator: "/")
        guard components.count >= 3,
              components[0] == "library",
              components[1] == "metadata" else {
            return nil
        }
        return String(components[2])
    }

    nonisolated private static func cachedArtworkFilenames(
        artworkDirectory: URL = ArtworkDownloadManager.artworkDirectory,
        fileManager: FileManager = .default
    ) -> Set<String> {
        guard let filenames = try? fileManager.contentsOfDirectory(atPath: artworkDirectory.path) else {
            return []
        }
        return Set(filenames)
    }

    private static func sanitizeDomainComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = value.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "_"
        }
        let sanitized = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return sanitized.isEmpty ? "local" : sanitized
    }

    private static func vocabularyPrioritySort(lhs: SiriMediaIndexItem, rhs: SiriMediaIndexItem) -> Bool {
        switch (lhs.lastPlayed, rhs.lastPlayed) {
        case let (lhsDate?, rhsDate?) where lhsDate != rhsDate:
            return lhsDate > rhsDate
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            break
        }

        let lhsPlayCount = lhs.playCount ?? 0
        let rhsPlayCount = rhs.playCount ?? 0
        if lhsPlayCount != rhsPlayCount {
            return lhsPlayCount > rhsPlayCount
        }

        let lhsTrackCount = lhs.trackCount ?? 0
        let rhsTrackCount = rhs.trackCount ?? 0
        if lhsTrackCount != rhsTrackCount {
            return lhsTrackCount > rhsTrackCount
        }

        return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
    }

    private static func replacingWord(_ target: String, with replacement: String, in value: String) -> String {
        value.split(separator: " ").map { word in
            guard word.caseInsensitiveCompare(target) == .orderedSame else {
                return String(word)
            }
            return word.first?.isUppercase == true ? replacement.capitalized : replacement
        }
        .joined(separator: " ")
    }
}

#else

/// Core Spotlight and Siri donation are unavailable on tvOS, so every operation is a no-op.
@MainActor
public final class SystemMediaIntegrationService {
    var playlistPresentationPublisher: SiriPlaylistPresentationPublisher?

    public init(
        siriMediaIndexStore: SiriMediaIndexStore,
        mediaUserContextManager: SiriMediaUserContextManager,
        artworkLoader: ArtworkLoaderProtocol? = nil,
        libraryChanges: LibraryChanges? = nil,
        foregroundWorkScheduler: ForegroundWorkScheduling? = nil
    ) {}

    public func donatePlaybackStart(reference: SystemMediaReference, shuffle: Bool, origin: PlaybackStartOrigin) async {}
    public func refreshSpotlightIndex() async {}
    public func deferSpotlightRefresh() {}
    public func resumeDeferredSpotlightRefresh() async {}
    public func updateMediaUserContext() async {}

    @discardableResult
    public func refreshSiriCatalog() async -> Bool { false }
}
#endif

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}

/// Runs one refresh at a time. A request that arrives while a pass is running joins it, and the pass runs once more
/// afterwards, because a change made mid-pass may not be in what that pass read.
@MainActor
final class TrailingRefreshRunner {
    private let work: @MainActor () async -> Bool
    private var task: Task<Bool, Never>?
    private var needsRerun = false

    init(work: @escaping @MainActor () async -> Bool) {
        self.work = work
    }

    func run() async -> Bool {
        if let task {
            EnsembleLogger.debug("[SystemMedia] Siri catalog refresh coalesced with active refresh")
            needsRerun = true
            let result = await task.value
            // The pass has cleared itself. A request still pending means the caller driving it was cancelled
            // before it could run it again, so this live caller does.
            if needsRerun, self.task == nil, !Task.isCancelled { return await run() }
            return result
        }
        var result = false
        repeat {
            needsRerun = false
            let pass = Task { @MainActor [work] in
                let result = await work()
                self.task = nil
                return result
            }
            task = pass
            result = await withTaskCancellationHandler { await pass.value } onCancel: { pass.cancel() }
            // A caller that resumed first may already have started the next pass, which then owns the pending request.
        } while needsRerun && !Task.isCancelled && task == nil
        return result
    }
}
