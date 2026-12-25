import AVFoundation
import Combine
import CloudKit
import EnsembleAPI
import EnsembleCloud
import EnsembleDomain
import EnsemblePersistence
import EnsemblePlex
import Foundation
import MediaPlayer
import OSLog
#if canImport(UIKit)
import UIKit
#endif

public enum WatchBootstrapState: Equatable, Sendable {
    case idle
    case loading
    case needsLink
    case ready
    case failed(String)
}

public struct WatchLinkState: Equatable, Sendable {
    public let code: String
    public let url: URL

    public init(code: String, url: URL) {
        self.code = code
        self.url = url
    }
}

public struct WatchSourceAccountSection: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let servers: [WatchSourceServerSection]

    public init(id: String, title: String, servers: [WatchSourceServerSection]) {
        self.id = id
        self.title = title
        self.servers = servers
    }
}

public struct WatchSourceServerSection: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let libraries: [WatchSourceLibraryRow]

    public init(id: String, title: String, libraries: [WatchSourceLibraryRow]) {
        self.id = id
        self.title = title
        self.libraries = libraries
    }
}

public struct WatchSourceLibraryRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let accountId: String
    public let serverId: String
    public let libraryKey: String
    public let title: String
    public let isEnabled: Bool

    public init(accountId: String, serverId: String, libraryKey: String, title: String, isEnabled: Bool) {
        self.id = Self.flagKey(accountId: accountId, serverId: serverId, libraryKey: libraryKey)
        self.accountId = accountId
        self.serverId = serverId
        self.libraryKey = libraryKey
        self.title = title
        self.isEnabled = isEnabled
    }

    public static func flagKey(accountId: String, serverId: String, libraryKey: String) -> String {
        "\(accountId):\(serverId):\(libraryKey)"
    }
}

/// The songs under one index letter of the Songs list.
public struct WatchSongSection: Equatable, Sendable {
    public let letter: String
    public var tracks: [EnsembleTrack]

    /// `tracks` arranged in `order` and split into runs of the same index letter.
    public static func sections(_ tracks: [EnsembleTrack], order: EnsembleCompanionCollection.Order) -> [WatchSongSection] {
        var sections: [WatchSongSection] = []
        let arranged = EnsembleCompanionCollection.arranged(
            tracks, order: order, favoritesOnly: false,
            id: \.id, title: \.title, artist: \.artistName, isFavorite: { $0.isFavorite == true }
        )
        for track in arranged {
            let letter = track.title.ensembleIndexingLetter
            if sections.last?.letter == letter {
                sections[sections.count - 1].tracks.append(track)
            } else {
                sections.append(WatchSongSection(letter: letter, tracks: [track]))
            }
        }
        return sections
    }
}

/// A Watch presentation group for same-named regular or smart playlists.
public struct WatchPlaylistGroup: Identifiable, Equatable, Sendable {
    public let playlists: [EnsembleMediaSummary]

    public var id: String {
        isMerged
            ? PlexPlaylistMergeRules.key(title: primaryPlaylist.title, isSmart: isSmart)
            : "\(primaryPlaylist.sourceKey)||\(primaryPlaylist.id)"
    }

    public var title: String { primaryPlaylist.title }
    public var isSmart: Bool { primaryPlaylist.isSmart ?? false }
    public var isMerged: Bool { playlists.count > 1 }
    public var primaryPlaylist: EnsembleMediaSummary { playlists[0] }
    public var subtitle: String? { isMerged ? "\(playlists.count) sources" : primaryPlaylist.subtitle }

    private init(playlists: [EnsembleMediaSummary]) {
        self.playlists = playlists
    }

    /// Groups playlists with the shared iOS identity and stable ordering rules.
    public static func grouped(
        _ playlists: [EnsembleMediaSummary],
        preferences: EnsembleMergingPreferences = .default
    ) -> [WatchPlaylistGroup] {
        guard preferences.isEnabled, preferences.mergePlaylists else {
            return playlists.map { WatchPlaylistGroup(playlists: [$0]) }
        }
        return PlexPlaylistMergeRules.grouped(
            playlists,
            title: \.title,
            isSmart: { $0.isSmart ?? false }
        ).map { group in
            WatchPlaylistGroup(playlists: preferences.ordered(group, sourceKey: \.sourceKey))
        }
    }
}

/// Watch presentation group for exact-source albums, artists, or playlists.
public struct WatchMediaGroup: Identifiable, Equatable, Sendable {
    public let items: [EnsembleMediaSummary]

    public var id: String {
        isMerged ? "merged:\(Self.identity(for: primaryItem) ?? primaryItem.id)" : primaryItem.watchScopedID
    }
    public var primaryItem: EnsembleMediaSummary { items[0] }
    public var isMerged: Bool { items.count > 1 }
    public var title: String { primaryItem.title }

    private init(items: [EnsembleMediaSummary]) {
        self.items = items
    }

    public static func grouped(
        _ items: [EnsembleMediaSummary],
        preferences: EnsembleMergingPreferences = .default
    ) -> [WatchMediaGroup] {
        EnsembleMergeIdentity.grouped(
            items,
            preferences: preferences,
            identity: { item in
                guard preferences.isEnabled else { return nil }
                return identity(for: item, preferences: preferences)
            },
            sourceKey: \.sourceKey
        ).map(WatchMediaGroup.init(items:))
    }

    private static func identity(
        for item: EnsembleMediaSummary,
        preferences: EnsembleMergingPreferences
    ) -> String? {
        switch item.kind {
        case .album where preferences.mergeAlbums:
            guard let identity = EnsembleMergeIdentity.albumFamily(
                title: item.title,
                artist: item.subtitle,
                year: item.year
            ) else { return nil }
            return "album:\(identity)"
        case .artist where preferences.mergeArtists:
            return EnsembleMergeIdentity.normalizedArtist(item.title).map { "artist:\($0)" }
        case .playlist where preferences.mergePlaylists:
            return "playlist:\(PlexPlaylistMergeRules.key(title: item.title, isSmart: item.isSmart ?? false))"
        default:
            return nil
        }
    }

    private static func identity(for item: EnsembleMediaSummary) -> String? {
        switch item.kind {
        case .album:
            return EnsembleMergeIdentity.albumFamily(title: item.title, artist: item.subtitle, year: item.year)
                .map { "album:\($0)" }
        case .artist:
            return EnsembleMergeIdentity.normalizedArtist(item.title).map { "artist:\($0)" }
        case .playlist:
            return "playlist:\(PlexPlaylistMergeRules.key(title: item.title, isSmart: item.isSmart ?? false))"
        case .track:
            return nil
        }
    }
}

private extension EnsembleMediaSummary {
    var watchScopedID: String { "\(sourceKey)||\(id)" }
}


public struct WatchPinnedReference: Codable, Equatable, Sendable {
    public let id: String
    public let sourceCompositeKey: String
    public let type: String
    public let title: String
    public let pinnedDate: Date

    public init(
        id: String,
        sourceCompositeKey: String,
        type: String,
        title: String,
        pinnedDate: Date = Date()
    ) {
        self.id = id
        self.sourceCompositeKey = sourceCompositeKey
        self.type = type
        self.title = title
        self.pinnedDate = pinnedDate
    }
}

/// The watch's synced preferences. Reads come from the `EnsembleSettings` zone's
/// local snapshot, so launch stays synchronous; the key-value store is the
/// fallback for records the zone does not have yet and is still written for one release.
public actor WatchCloudPreferenceStore {
    public nonisolated let settings: SettingsCloudStore
    private let keyValueStore: NSUbiquitousKeyValueStore

    public init(
        settings: SettingsCloudStore = WatchCloudPreferenceStore.defaultSettingsStore(),
        keyValueStore: NSUbiquitousKeyValueStore = .default
    ) {
        self.settings = settings
        self.keyValueStore = keyValueStore
    }

    /// CloudKit only on the watch; the macOS test host lacks the container entitlement.
    public static func defaultSettingsStore() -> SettingsCloudStore {
        #if os(watchOS)
        SettingsCloudStore()
        #else
        SettingsCloudStore(isEnabled: false)
        #endif
    }

    /// Fetches zone changes; the change handler then reports what moved.
    public func refresh() async {
        keyValueStore.synchronize()
        do {
            try await settings.fetchChanges()
        } catch {
            WatchCloudLog.logger.info("Watch settings fetch failed; keeping the local snapshot")
        }
    }

    public func setChangeHandler(_ handler: @escaping @Sendable () async -> Void) async {
        await settings.setChangeHandler { _ in await handler() }
    }

    private func payload(for key: String) async -> Data? {
        if let payload = await settings.settingPayload(for: key) {
            return Data(payload.utf8)
        }
        return keyValueStore.data(forKey: key)
    }

    private func save(_ data: Data, for key: String) async {
        await settings.saveSetting(String(decoding: data, as: UTF8.self), for: key)
        keyValueStore.set(data, forKey: key)
        keyValueStore.synchronize()
    }

    public func selectedLibraryFlagEntries() async -> [String: EnsembleLibraryFlagEntry] {
        guard let data = await payload(for: EnsembleKVSKey.libraryFlags) else { return [:] }
        return EnsembleLibraryFlagPolicy.decodedEntries(from: data) ?? [:]
    }

    public func saveSelectedLibraryFlagEntries(_ entries: [String: EnsembleLibraryFlagEntry]) async {
        let mergedEntries = EnsembleLibraryFlagPolicy.merged(
            local: await selectedLibraryFlagEntries(),
            remote: entries
        )
        let sortedEntries = mergedEntries.values.sorted { $0.key < $1.key }
        guard let data = try? JSONEncoder().encode(sortedEntries) else { return }
        await save(data, for: EnsembleKVSKey.libraryFlags)
    }

    public func pinnedReferences() async -> [WatchPinnedReference]? {
        Self.decodePinnedReferences(await payload(for: EnsembleKVSKey.pins))
    }

    nonisolated static func decodePinnedReferences(_ data: Data?) -> [WatchPinnedReference]? {
        guard let data else { return nil }
        return try? JSONDecoder().decode([WatchPinnedReference].self, from: data)
    }

    /// No pins is written as an explicit empty list, never as a missing record.
    public func savePinnedReferences(_ pins: [WatchPinnedReference]) async {
        guard let data = try? JSONEncoder().encode(pins) else { return }
        await settings.saveSetting(String(decoding: data, as: UTF8.self), for: EnsembleKVSKey.pins)
        if pins.isEmpty {
            keyValueStore.removeObject(forKey: EnsembleKVSKey.pins)
        } else {
            keyValueStore.set(data, forKey: EnsembleKVSKey.pins)
        }
        keyValueStore.synchronize()
    }

    public func accentColorName() async -> String {
        if let name = await settings.settingPayload(for: EnsembleKVSKey.accentColor) {
            return name
        }
        return keyValueStore.string(forKey: EnsembleKVSKey.accentColor) ?? "blue"
    }

    public func mergingPreferences() async -> EnsembleMergingPreferences {
        guard let data = await payload(for: EnsembleKVSKey.mergingPreferences),
              let preferences = try? JSONDecoder().decode(EnsembleMergingPreferences.self, from: data)
        else { return .default }
        return preferences
    }

    public func saveAccentColorName(_ name: String) async {
        await settings.saveSetting(name, for: EnsembleKVSKey.accentColor)
        keyValueStore.set(name, forKey: EnsembleKVSKey.accentColor)
        keyValueStore.synchronize()
    }
}

private enum WatchCloudLog {
    static let logger = Logger(subsystem: "com.videogorl.ensemble", category: "watch.cloud")
}

struct WatchPlaybackQueue {
    static let displayLimit = EnsembleQueuePolicy.displayLimit
    private(set) var items: [WatchQueueItem] = []
    private(set) var originalItems: [WatchQueueItem] = []
    private(set) var history: [WatchQueueItem] = []
    private(set) var tracks: [EnsembleTrack] = []
    private(set) var currentIndex: Int?
    private(set) var currentTime: TimeInterval = 0
    private(set) var isShuffleEnabled = false
    private(set) var repeatMode: WatchQueueRepeatMode = .off
    private(set) var isAutoplayEnabled = false
    private(set) var hasUserQueueEdits = false

    init(snapshot: WatchPlaybackQueueSnapshot? = nil) {
        guard let snapshot else { return }
        items = snapshot.queue
        originalItems = snapshot.originalQueue
        history = snapshot.history
        currentIndex = snapshot.currentIndex
        currentTime = snapshot.currentTime
        isShuffleEnabled = snapshot.isShuffleEnabled
        repeatMode = snapshot.repeatMode
        isAutoplayEnabled = snapshot.isAutoplayEnabled
        hasUserQueueEdits = snapshot.hasUserQueueEdits
        syncTracks()
    }

    var currentTrack: EnsembleTrack? {
        guard let currentIndex, items.indices.contains(currentIndex) else { return nil }
        return items[currentIndex].track
    }

    var currentItem: WatchQueueItem? {
        guard let currentIndex, items.indices.contains(currentIndex) else { return nil }
        return items[currentIndex]
    }

    var autoplayShortfall: Int {
        let upcomingCount = EnsembleQueuePolicy.autoplayLookaheadCount(
            in: items,
            currentQueueIndex: currentIndex ?? -1,
            source: { $0.source }
        )
        return max(0, EnsembleQueuePolicy.autoplayLookaheadLimit - upcomingCount)
    }

    var canAdvance: Bool {
        guard let currentIndex else { return false }
        return items.indices.contains(currentIndex + 1)
    }

    var nextTrack: EnsembleTrack? {
        guard let currentIndex, items.indices.contains(currentIndex + 1) else { return nil }
        return items[currentIndex + 1].track
    }

    var nextTrackForPreload: EnsembleTrack? {
        guard case .item(_, wrapped: false) = advanceDecision(for: .naturalEnd) else { return nil }
        return nextTrack
    }

    func advanceDecision(for trigger: EnsembleQueueAdvanceTrigger) -> EnsembleQueueAdvance {
        guard let currentIndex else { return .endOfQueue }
        return EnsembleQueuePolicy.advance(
            after: currentIndex,
            count: items.count,
            trigger: trigger,
            repeatMode: repeatMode.queueRepeat,
            isAutoplayEnabled: isAutoplayEnabled,
            isPlayable: { _ in true }
        )
    }

    mutating func replace(
        with tracks: [EnsembleTrack],
        startingAt requestedTrack: EnsembleTrack? = nil,
        shuffled: Bool = false
    ) -> EnsembleTrack? {
        guard !tracks.isEmpty else {
            items = []
            originalItems = []
            history = []
            self.tracks = []
            currentIndex = nil
            currentTime = 0
            hasUserQueueEdits = false
            return nil
        }

        let newItems = tracks.map { WatchQueueItem(track: $0) }
        if shuffled {
            items = newItems.shuffled()
            currentIndex = 0
        } else if let requestedTrack,
                  let requestedIndex = tracks.firstIndex(where: { Self.sameTrack($0, requestedTrack) }) {
            items = newItems
            currentIndex = requestedIndex
        } else if let requestedTrack {
            items = [WatchQueueItem(track: requestedTrack)]
            currentIndex = 0
        } else {
            items = newItems
            currentIndex = 0
        }

        originalItems = newItems
        history = []
        currentTime = 0
        isShuffleEnabled = shuffled
        hasUserQueueEdits = false
        syncTracks()
        return currentTrack
    }

    mutating func advance() -> EnsembleTrack? {
        guard canAdvance, let currentIndex else { return nil }
        recordCurrentToHistory()
        self.currentIndex = currentIndex + 1
        currentTime = 0
        syncTracks()
        return currentTrack
    }

    mutating func movePrevious() -> EnsembleTrack? {
        guard let currentIndex, currentIndex > 0 else { return nil }
        if !history.isEmpty { history.removeLast() }
        self.currentIndex = currentIndex - 1
        currentTime = 0
        syncTracks()
        return currentTrack
    }

    mutating func previous() -> EnsembleTrack? {
        if let track = movePrevious() { return track }
        guard let historyItem = history.popLast() else { return nil }
        if let index = items.firstIndex(where: { Self.sameTrack($0.track, historyItem.track) }) {
            currentIndex = index
        } else {
            let insertionIndex = min(max(currentIndex ?? 0, 0), items.count)
            items.insert(historyItem, at: insertionIndex)
            originalItems.insert(historyItem, at: min(insertionIndex, originalItems.count))
            currentIndex = insertionIndex
        }
        currentTime = 0
        syncTracks()
        return currentTrack
    }

    mutating func select(index: Int) -> EnsembleTrack? {
        guard items.indices.contains(index) else { return nil }
        if index > (currentIndex ?? 0) {
            recordCurrentAndSkippedItems(before: index)
        }
        items[index].source = .continuePlaying
        if let originalIndex = originalItems.firstIndex(where: { $0.id == items[index].id }) {
            originalItems[originalIndex].source = .continuePlaying
        }
        currentIndex = index
        currentTime = 0
        syncTracks()
        return currentTrack
    }

    mutating func appendAutoplay(_ tracks: [EnsembleTrack]) {
        var existingIDs = Set(items.map(Self.identity))
        let newItems = tracks.compactMap { track -> WatchQueueItem? in
            let trackIdentity = Self.identity(track)
            guard !existingIDs.contains(trackIdentity) else { return nil }
            existingIDs.insert(trackIdentity)
            return WatchQueueItem(track: track, source: .autoplay)
        }
        let shortfallItems = Array(newItems.prefix(autoplayShortfall))
        guard !shortfallItems.isEmpty else { return }
        items.append(contentsOf: shortfallItems)
        originalItems.append(contentsOf: shortfallItems)
        syncTracks()
    }

    mutating func insert(
        _ tracks: [EnsembleTrack],
        source: EnsembleQueueItemSource,
        playNext: Bool
    ) {
        guard !tracks.isEmpty else { return }
        let newItems = tracks.map { WatchQueueItem(track: $0, source: source) }
        let insertionIndex: Int
        if playNext {
            insertionIndex = EnsembleQueuePolicy.playNextInsertionIndex(
                in: items,
                currentQueueIndex: currentIndex ?? -1,
                source: { $0.source }
            )
        } else {
            insertionIndex = EnsembleQueuePolicy.firstFutureAutoplayIndex(
                in: items,
                currentQueueIndex: currentIndex ?? -1,
                source: { $0.source }
            )
        }
        items.insert(contentsOf: newItems, at: insertionIndex)
        EnsembleQueuePolicy.promoteAutoplayItemsBeforeInsertion(
            insertionIndex,
            currentQueueIndex: currentIndex ?? -1,
            queue: &items,
            source: { $0.source }
        ) { $0.source = .continuePlaying }

        let originalCurrentIndex = currentItem.flatMap { current in
            originalItems.firstIndex { $0.id == current.id }
        } ?? -1
        let originalInsertionIndex: Int
        if playNext {
            originalInsertionIndex = EnsembleQueuePolicy.playNextInsertionIndex(
                in: originalItems,
                currentQueueIndex: originalCurrentIndex,
                source: { $0.source }
            )
        } else {
            originalInsertionIndex = EnsembleQueuePolicy.firstFutureAutoplayIndex(
                in: originalItems,
                currentQueueIndex: originalCurrentIndex,
                source: { $0.source }
            )
        }
        originalItems.insert(contentsOf: newItems, at: originalInsertionIndex)
        hasUserQueueEdits = true
        syncTracks()
    }

    mutating func toggleShuffle() {
        guard let currentItem else { return }
        isShuffleEnabled.toggle()
        if isShuffleEnabled {
            originalItems = items
            let originalIndex = currentIndex ?? 0
            let shuffled = EnsembleQueuePolicy.shuffledQueue(
                originalItems,
                currentQueueIndex: originalIndex,
                history: history,
                identity: Self.identity,
                source: { $0.source }
            )
            items = shuffled.items
            currentIndex = shuffled.currentQueueIndex
        } else {
            items = originalItems
            currentIndex = EnsembleQueuePolicy.restoredIndex(
                in: items,
                currentIdentity: Self.identity(currentItem),
                identity: Self.identity
            ) ?? 0
        }
        syncTracks()
    }

    @discardableResult
    mutating func setShuffleEnabled(_ enabled: Bool) -> Bool {
        guard isShuffleEnabled != enabled else { return false }
        toggleShuffle()
        return true
    }

    @discardableResult
    mutating func setRepeatMode(_ mode: WatchQueueRepeatMode) -> Bool {
        guard repeatMode != mode else { return false }
        repeatMode = mode
        return true
    }

    mutating func toggleAutoplay() {
        isAutoplayEnabled.toggle()
    }

    mutating func setAutoplayEnabled(_ enabled: Bool) {
        isAutoplayEnabled = enabled
    }

    mutating func setCurrentTime(_ time: TimeInterval) {
        currentTime = max(0, time)
    }

    func snapshot() -> WatchPlaybackQueueSnapshot {
        WatchPlaybackQueueSnapshot(
            queue: items,
            originalQueue: originalItems,
            history: history,
            currentIndex: currentIndex,
            currentTime: currentTime,
            isShuffleEnabled: isShuffleEnabled,
            repeatMode: repeatMode,
            isAutoplayEnabled: isAutoplayEnabled,
            hasUserQueueEdits: hasUserQueueEdits
        )
    }

    func snapshotForPersistence() -> WatchPlaybackQueueSnapshot {
        let persistedItems = EnsembleQueuePolicy.queueForPersistence(
            items,
            currentQueueIndex: currentIndex,
            source: { $0.source }
        )
        let originalCurrentIndex = currentItem.flatMap { current in
            originalItems.firstIndex { $0.id == current.id }
        }
        let persistedOriginalItems = EnsembleQueuePolicy.queueForPersistence(
            originalItems,
            currentQueueIndex: originalCurrentIndex,
            source: { $0.source }
        )
        return WatchPlaybackQueueSnapshot(
            queue: persistedItems,
            originalQueue: persistedOriginalItems,
            history: history,
            currentIndex: currentIndex,
            currentTime: currentTime,
            isShuffleEnabled: isShuffleEnabled,
            repeatMode: repeatMode,
            isAutoplayEnabled: isAutoplayEnabled,
            hasUserQueueEdits: hasUserQueueEdits
        )
    }

    static func sameTrack(_ lhs: EnsembleTrack, _ rhs: EnsembleTrack) -> Bool {
        lhs.id == rhs.id && lhs.playlistItemID == rhs.playlistItemID && lhs.sourceKey == rhs.sourceKey
    }

    mutating func setFavorite(_ isFavorite: Bool, for track: EnsembleTrack) -> Bool {
        func update(_ item: WatchQueueItem) -> WatchQueueItem {
            WatchQueueItem(id: item.id, track: item.track.updatingFavorite(isFavorite, for: track), source: item.source)
        }
        let updatedItems = items.map(update)
        let updatedOriginalItems = originalItems.map(update)
        let updatedHistory = history.map(update)
        guard updatedItems != items || updatedOriginalItems != originalItems || updatedHistory != history else {
            return false
        }
        items = updatedItems
        originalItems = updatedOriginalItems
        history = updatedHistory
        syncTracks()
        return true
    }

    private mutating func recordCurrentToHistory() {
        guard let currentItem else { return }
        EnsembleQueuePolicy.recordToHistory(
            currentItem,
            history: &history,
            maximumCount: 100,
            identity: Self.identity,
            normalized: Self.normalizedHistoryItem
        )
    }

    private mutating func recordCurrentAndSkippedItems(before targetIndex: Int) {
        guard let currentIndex else { return }
        EnsembleQueuePolicy.recordCurrentAndSkippedItems(
            before: targetIndex,
            queue: items,
            currentQueueIndex: currentIndex,
            history: &history,
            maximumCount: 100,
            identity: Self.identity,
            normalized: Self.normalizedHistoryItem
        )
    }

    private static func identity(_ item: WatchQueueItem) -> String {
        identity(item.track)
    }

    private static func identity(_ track: EnsembleTrack) -> String {
        "\(track.sourceKey)||\(track.id)||\(track.playlistItemID ?? "")"
    }

    private static func normalizedHistoryItem(_ item: WatchQueueItem) -> WatchQueueItem {
        guard item.source == .autoplay || item.source == .upNext else { return item }
        var normalized = item
        normalized.source = .continuePlaying
        return normalized
    }

    private mutating func syncTracks() {
        tracks = items.map(\.track)
    }
}

public enum WatchQueueReplacementKind: Sendable {
    case play
    case shuffle
    case radio
}

public struct WatchQueueReplacementRequest {
    public let tracks: [EnsembleTrack]
    public let startingTrack: EnsembleTrack?
    public let kind: WatchQueueReplacementKind

    public init(
        tracks: [EnsembleTrack],
        startingTrack: EnsembleTrack? = nil,
        kind: WatchQueueReplacementKind
    ) {
        self.tracks = tracks
        self.startingTrack = startingTrack
        self.kind = kind
    }
}

@MainActor
public final class WatchPlaybackController: ObservableObject {
    @Published public private(set) var status: EnsemblePlaybackStatus = .idle
    @Published public private(set) var currentTrack: EnsembleTrack?
    @Published public private(set) var currentTime: TimeInterval = 0
    @Published public private(set) var errorMessage: String?

    private var player: AVQueuePlayer?
    private weak var timeObserverPlayer: AVPlayer?
    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()
    private var currentItemCancellables = Set<AnyCancellable>()
    private var preloadedItemCancellables = Set<AnyCancellable>()
    private var currentItem: AVPlayerItem?
    private var preloadedItem: AVPlayerItem?
    private var preloadedTrack: EnsembleTrack?
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var queueIndex: Int?
    private var queueCount = 0
    private var isShuffleEnabled = false
    private var repeatMode: WatchQueueRepeatMode = .off
    #if os(watchOS)
    private var audioSessionCancellables = Set<AnyCancellable>()
    private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []
    private var shouldResumeAfterInterruption = false
    #endif
    var playbackEndedHandler: (() -> Void)?
    var playbackAdvancedHandler: ((EnsembleTrack) -> Void)?
    var playNextHandler: (() -> Void)?
    var playPreviousHandler: (() -> Void)?
    var resumeHandler: (() -> Void)?
    var setShuffleEnabledHandler: ((Bool) -> Void)?
    var setRepeatModeHandler: ((WatchQueueRepeatMode) -> Void)?

    public init() {
        #if os(watchOS)
        observeAudioSession()
        configureRemoteCommands()
        #endif
    }

    deinit {
        MainActor.assumeIsolated {
            tearDownPlaybackObservers()
            #if os(watchOS)
            removeRemoteCommands()
            #endif
        }
    }

    public var isPlaying: Bool {
        status == .playing
    }

    public var progress: Double {
        guard let duration = currentTrack?.duration, duration > 0 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    func prepare(track: EnsembleTrack) {
        discardPlayer()
        nowPlayingArtwork = nil
        currentTrack = track
        currentTime = 0
        errorMessage = nil
        status = .loading
        updateNowPlayingInfo()
    }

    func fail(track: EnsembleTrack, error: Error) {
        guard let currentTrack, WatchPlaybackQueue.sameTrack(currentTrack, track) else { return }
        status = .failed
        errorMessage = error.localizedDescription
        updateNowPlayingInfo()
    }

    public func restore(track: EnsembleTrack, time: TimeInterval) {
        discardPlayer()
        nowPlayingArtwork = nil
        currentTrack = track
        currentTime = max(0, min(time, track.duration > 0 ? track.duration : time))
        errorMessage = nil
        status = .paused
        updateNowPlayingInfo()
    }

    public func play(track: EnsembleTrack, url: URL, startTime: TimeInterval = 0) {
        prepare(track: track)

        let item = AVPlayerItem(url: url)
        let player = AVQueuePlayer(items: [item])
        player.actionAtItemEnd = .advance
        self.player = player
        currentItem = item
        observe(player: player, item: item)
        if startTime > 0 {
            currentTime = startTime
            player.seek(to: CMTime(seconds: startTime, preferredTimescale: 600))
        }
        start(player)
    }

    @discardableResult
    func preload(track: EnsembleTrack, url: URL) -> Bool {
        guard let player, let currentItem, player.currentItem === currentItem,
            preloadedItem == nil
        else { return false }

        let item = AVPlayerItem(url: url)
        guard player.canInsert(item, after: currentItem) else { return false }
        preloadedItem = item
        preloadedTrack = track
        preloadedItemCancellables = itemObservers(for: item, player: player)
        player.insert(item, after: currentItem)
        return true
    }

    func reconcilePreload(with track: EnsembleTrack?) -> Bool {
        guard let player, let currentItem, player.currentItem === currentItem else { return false }
        if let preloadedItem {
            if let track, let preloadedTrack, WatchPlaybackQueue.sameTrack(preloadedTrack, track) {
                return false
            }
            self.preloadedItem = nil
            preloadedTrack = nil
            preloadedItemCancellables.removeAll()
            player.remove(preloadedItem)
        }
        return track != nil
    }

    @discardableResult
    func advanceToPreloadedTrack(_ track: EnsembleTrack) -> Bool {
        guard let player, let currentItem, player.currentItem === currentItem,
              let preloadedTrack,
              WatchPlaybackQueue.sameTrack(preloadedTrack, track) else {
            return false
        }

        player.advanceToNextItem()
        handleCurrentItemChange(player.currentItem)
        if self.player === player { player.play() }
        return true
    }

    public func togglePlayPause() {
        guard let player else {
            resumeHandler?()
            return
        }
        if status == .playing {
            player.pause()
            status = .paused
            updateNowPlayingInfo()
        } else {
            player.play()
        }
    }

    public func restart() {
        guard let player else {
            currentTime = 0
            updateNowPlayingInfo()
            resumeHandler?()
            return
        }
        player.seek(to: .zero)
        currentTime = 0
        updateNowPlayingInfo()
        if status != .playing {
            player.play()
        }
    }

    /// End of queue: stay on the current track, paused at the start.
    public func settleAtStart() {
        player?.pause()
        player?.seek(to: .zero)
        currentTime = 0
        if currentTrack != nil { status = .paused }
        updateNowPlayingInfo()
    }

    public func stop() {
        discardPlayer()
        nowPlayingArtwork = nil
        currentTrack = nil
        currentTime = 0
        errorMessage = nil
        status = .idle
        #if os(watchOS)
        updateRemoteCommandAvailability()
        #endif
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func discardPlayer() {
        player?.pause()
        tearDownPlaybackObservers()
        player = nil
        currentItem = nil
        preloadedItem = nil
        preloadedTrack = nil
        currentItemCancellables.removeAll()
        preloadedItemCancellables.removeAll()
    }

    /// Enables system transport handlers while Watch-local playback owns Now Playing.
    public func setSystemRemoteCommandsEnabled(_ isEnabled: Bool) {
        #if os(watchOS)
        if isEnabled {
            configureRemoteCommands()
        } else {
            removeRemoteCommands()
        }
        #endif
    }

    func updateQueue(index: Int?, count: Int) {
        queueIndex = index
        queueCount = count
        updateNowPlayingInfo()
    }

    func updatePlaybackModes(isShuffleEnabled: Bool, repeatMode: WatchQueueRepeatMode) {
        self.isShuffleEnabled = isShuffleEnabled
        self.repeatMode = repeatMode
        updateNowPlayingInfo()
    }

    func updateFavorite(_ isFavorite: Bool, for track: EnsembleTrack) {
        if let currentTrack {
            let updatedTrack = currentTrack.updatingFavorite(isFavorite, for: track)
            if updatedTrack != currentTrack { self.currentTrack = updatedTrack }
        }
        preloadedTrack = preloadedTrack?.updatingFavorite(isFavorite, for: track)
    }

    #if canImport(UIKit)
    public func setNowPlayingArtwork(_ image: UIImage, for track: EnsembleTrack) {
        guard let currentTrack, WatchPlaybackQueue.sameTrack(currentTrack, track) else { return }
        nowPlayingArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        updateNowPlayingInfo()
    }
    #endif

    private func start(_ player: AVQueuePlayer) {
        #if os(watchOS)
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.playback, mode: .default, policy: .longFormAudio)
        } catch {
            status = .failed
            errorMessage = error.localizedDescription
            return
        }

        audioSession.activate(options: []) { [weak self, weak player] activated, error in
            Task { @MainActor in
                guard let self, let player, self.player === player else { return }
                guard activated else {
                    self.status = .failed
                    self.errorMessage = error?.localizedDescription ?? "No audio route is available."
                    return
                }
                player.play()
            }
        }
        #else
        player.play()
        #endif
    }

    private func observe(player: AVQueuePlayer, item: AVPlayerItem) {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 1),
            queue: .main
        ) { [weak self, weak player] _ in
            Task { @MainActor in
                guard let self, let player, self.player === player, let item = player.currentItem,
                    item === self.currentItem
                else { return }
                let seconds = player.currentTime().seconds
                self.currentTime = seconds.isFinite ? seconds : 0
            }
        }
        timeObserverPlayer = player

        player.publisher(for: \.timeControlStatus, options: [.initial, .new])
            .sink { [weak self, weak player] timeControlStatus in
                Task { @MainActor in
                    guard let self, let player, self.player === player else { return }
                    switch timeControlStatus {
                    case .playing:
                        self.status = .playing
                    case .waitingToPlayAtSpecifiedRate:
                        self.status = .loading
                    case .paused:
                        if self.status == .playing {
                            self.status = .paused
                        }
                    @unknown default:
                        break
                    }
                    self.updateNowPlayingInfo()
                }
            }
            .store(in: &cancellables)

        player.publisher(for: \.currentItem, options: [.initial, .new])
            .sink { [weak self, weak player] _ in
                Task { @MainActor in
                    guard let self, let player, self.player === player else { return }
                    self.handleCurrentItemChange(player.currentItem)
                }
            }
            .store(in: &cancellables)

        currentItemCancellables = itemObservers(for: item, player: player)
    }

    private func itemObservers(for item: AVPlayerItem, player: AVQueuePlayer) -> Set<AnyCancellable> {
        var observers = Set<AnyCancellable>()
        item.publisher(for: \.status, options: [.initial, .new])
            .sink { [weak self, weak item, weak player] itemStatus in
                Task { @MainActor in
                    guard let self, let item, let player, self.player === player, itemStatus == .failed else { return }
                    if self.preloadedItem === item, player.currentItem !== item {
                        _ = self.reconcilePreload(with: nil)
                        return
                    }
                    guard player.currentItem === item else { return }
                    self.status = .failed
                    self.errorMessage = item.error?.localizedDescription ?? "Playback failed."
                    self.updateNowPlayingInfo()
                }
            }
            .store(in: &observers)

        NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
            .sink { [weak self, weak player, weak item] notification in
                Task { @MainActor in
                    guard let self, let player, self.player === player, player.currentItem === item else { return }
                    let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                    self.status = .failed
                    self.errorMessage = error?.localizedDescription ?? "Playback failed."
                    self.updateNowPlayingInfo()
                }
            }
            .store(in: &observers)
        return observers
    }

    private func handleCurrentItemChange(_ item: AVPlayerItem?) {
        guard let item else {
            guard currentItem != nil else { return }
            discardPlayer()
            currentTime = 0
            status = .idle
            updateNowPlayingInfo()
            playbackEndedHandler?()
            return
        }

        guard currentItem !== item else { return }
        currentItem = item
        currentTime = 0
        errorMessage = nil

        guard preloadedItem === item, let track = preloadedTrack else { return }
        preloadedItem = nil
        preloadedTrack = nil
        currentItemCancellables = preloadedItemCancellables
        preloadedItemCancellables.removeAll()
        nowPlayingArtwork = nil
        currentTrack = track
        updateNowPlayingInfo()
        playbackAdvancedHandler?(track)
    }

    static func nowPlayingInfo(
        for track: EnsembleTrack,
        status: EnsemblePlaybackStatus,
        elapsedTime: TimeInterval,
        queueIndex: Int?,
        queueCount: Int
    ) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: min(max(elapsedTime, 0), track.duration),
            MPNowPlayingInfoPropertyPlaybackRate: status == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyExternalContentIdentifier: "\(track.sourceKey):\(track.id)"
        ]

        if let artistName = track.artistName { info[MPMediaItemPropertyArtist] = artistName }
        if let albumTitle = track.albumTitle { info[MPMediaItemPropertyAlbumTitle] = albumTitle }
        if let trackNumber = track.trackNumber { info[MPMediaItemPropertyAlbumTrackNumber] = trackNumber }
        if let discNumber = track.discNumber { info[MPMediaItemPropertyDiscNumber] = discNumber }
        if let queueIndex { info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = queueIndex }
        if queueCount > 0 { info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queueCount }
        return info
    }

    private func updateNowPlayingInfo() {
        #if os(watchOS)
        updateRemoteCommandAvailability()
        #endif
        guard let currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info = Self.nowPlayingInfo(
            for: currentTrack,
            status: status,
            elapsedTime: currentTime,
            queueIndex: queueIndex,
            queueCount: queueCount
        )
        if let nowPlayingArtwork { info[MPMediaItemPropertyArtwork] = nowPlayingArtwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    #if os(watchOS)
    private func configureRemoteCommands() {
        guard remoteCommandTargets.isEmpty else { return }
        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.stopCommand.isEnabled = false

        addTarget(to: commandCenter.playCommand) { [weak self] in self?.resume() }
        addTarget(to: commandCenter.pauseCommand) { [weak self] in self?.pause() }
        addTarget(to: commandCenter.togglePlayPauseCommand) { [weak self] in self?.togglePlayPause() }
        addTarget(to: commandCenter.nextTrackCommand) { [weak self] in self?.playNextHandler?() }
        addTarget(to: commandCenter.previousTrackCommand) { [weak self] in self?.playPreviousHandler?() }
        let shuffleTarget = commandCenter.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let isEnabled = Self.isShuffleEnabled(for: event.shuffleType)
            Task { @MainActor in self?.setShuffleEnabledHandler?(isEnabled) }
            return .success
        }
        remoteCommandTargets.append((commandCenter.changeShuffleModeCommand, shuffleTarget))

        let repeatTarget = commandCenter.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode = Self.repeatMode(for: event.repeatType)
            Task { @MainActor in self?.setRepeatModeHandler?(mode) }
            return .success
        }
        remoteCommandTargets.append((commandCenter.changeRepeatModeCommand, repeatTarget))
        updateRemoteCommandAvailability()
    }

    private func removeRemoteCommands() {
        for (command, target) in remoteCommandTargets {
            command.removeTarget(target)
        }
        remoteCommandTargets.removeAll()
    }

    private func updateRemoteCommandAvailability() {
        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.playCommand.isEnabled = currentTrack != nil && status != .playing
        commandCenter.pauseCommand.isEnabled = status == .playing
        commandCenter.togglePlayPauseCommand.isEnabled = currentTrack != nil
        commandCenter.nextTrackCommand.isEnabled =
            currentTrack != nil
            && queueIndex.map {
                $0 + 1 < queueCount || repeatMode != .off
            } == true
        commandCenter.previousTrackCommand.isEnabled = currentTrack != nil
        commandCenter.changeShuffleModeCommand.isEnabled = currentTrack != nil
        commandCenter.changeRepeatModeCommand.isEnabled = currentTrack != nil
        commandCenter.changeShuffleModeCommand.currentShuffleType = isShuffleEnabled ? .items : .off
        commandCenter.changeRepeatModeCommand.currentRepeatType = Self.repeatType(for: repeatMode)
    }

    private func addTarget(to command: MPRemoteCommand, action: @escaping @MainActor () -> Void) {
        let target = command.addTarget { _ in
            Task { @MainActor in action() }
            return .success
        }
        remoteCommandTargets.append((command, target))
    }

    nonisolated static func isShuffleEnabled(for type: MPShuffleType) -> Bool {
        type == .items || type == .collections
    }

    nonisolated static func repeatMode(for type: MPRepeatType) -> WatchQueueRepeatMode {
        switch type {
        case .all: .all
        case .one: .one
        case .off: .off
        @unknown default: .off
        }
    }

    nonisolated static func repeatType(for mode: WatchQueueRepeatMode) -> MPRepeatType {
        switch mode {
        case .all: .all
        case .one: .one
        case .off: .off
        }
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.interruptionNotification)
            .sink { [weak self] notification in
                Task { @MainActor in self?.handleAudioInterruption(notification) }
            }
            .store(in: &audioSessionCancellables)

        center.publisher(for: AVAudioSession.routeChangeNotification)
            .sink { [weak self] notification in
                Task { @MainActor in self?.handleAudioRouteChange(notification) }
            }
            .store(in: &audioSessionCancellables)
    }

    private func handleAudioInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            shouldResumeAfterInterruption = status == .playing
            pause()
        case .ended:
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if shouldResumeAfterInterruption,
               AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume) {
                resume()
            }
            shouldResumeAfterInterruption = false
        @unknown default:
            break
        }
    }

    private func handleAudioRouteChange(_ notification: Notification) {
        guard let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: rawReason) == .oldDeviceUnavailable else { return }
        pause()
    }

    private func pause() {
        guard let player, status != .paused else { return }
        player.pause()
        status = .paused
        updateNowPlayingInfo()
    }

    private func resume() {
        guard status != .playing else { return }
        if let player { player.play() } else { resumeHandler?() }
    }
    #endif

    private func tearDownPlaybackObservers() {
        if let timeObserver {
            timeObserverPlayer?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
            timeObserverPlayer = nil
        }
        cancellables.removeAll()
    }
}

actor WatchHiddenMediaCloudStore {
    private let settings: SettingsCloudStore
    private let cacheURL: URL

    init(
        settings: SettingsCloudStore,
        cacheURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ensemble.watch.hiddenMedia.json")
    ) {
        self.settings = settings
        self.cacheURL = cacheURL
    }

    func cachedIdentities() -> Set<HiddenMediaIdentity> {
        guard let data = try? Data(contentsOf: cacheURL),
              let identities = try? JSONDecoder().decode(Set<HiddenMediaIdentity>.self, from: data) else { return [] }
        return identities
    }

    func save(_ identities: Set<HiddenMediaIdentity>) throws {
        let data = try JSONEncoder().encode(identities)
        try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: cacheURL, options: .atomic)
    }

    /// Throws when iCloud's answer is unknown, so the caller keeps its cache.
    func activeIdentities() async throws -> Set<HiddenMediaIdentity> {
        #if os(watchOS)
        try await settings.fetchChanges()
        // Only a readable zone record replaces the cache. A missing one means the
        // phone has not migrated yet (or the record is gone): keep what was verified.
        guard await settings.hasServerRecord(SettingsCloudRecord.hiddenMediaName),
              case let .hiddenMedia(mutations)? = await settings.value(for: SettingsCloudRecord.hiddenMediaName)
        else { return cachedIdentities() }
        let identities = Set(mutations.filter(\.isHidden).map(\.identity))
        try Task.checkCancellation()
        try save(identities)
        return identities
        #else
        return cachedIdentities()
        #endif
    }
}

@MainActor
public final class WatchExperienceModel: ObservableObject {
    private static let logger = Logger(subsystem: "com.videogorl.ensemble", category: "watch.lifecycle")
    @Published public private(set) var bootstrapState: WatchBootstrapState = .idle
    @Published public private(set) var linkState: WatchLinkState?
    @Published public private(set) var catalogSnapshot: EnsemblePlexCatalogSnapshot? {
        didSet { invalidateBrowseProjections() }
    }
    @Published public private(set) var libraries: [EnsemblePlexLibrary] = []
    @Published public private(set) var sourceAccounts: [WatchSourceAccountSection] = []
    @Published public private(set) var detailTracks: [EnsembleTrack] = []
    @Published public private(set) var pinnedItemIDs: Set<String> = []
    @Published public private(set) var statusMessage = "Loading Ensemble"
    @Published public private(set) var isCatalogRefreshing = false
    @Published public private(set) var detailStatusMessage = "Loading"
    @Published public private(set) var playbackStatusMessage = "Ready"
    @Published public private(set) var playlistTargets: [EnsemblePlexPlaylistTarget] = []
    @Published public private(set) var accentColorName = "blue"
    @Published public private(set) var mergingPreferences = EnsembleMergingPreferences.default {
        didSet { invalidateBrowseProjections() }
    }
    @Published public private(set) var pendingQueueReplacement: WatchQueueReplacementRequest?
    @Published public var playbackTarget: EnsemblePlaybackTarget =
        EnsemblePlaybackTarget(rawValue: UserDefaults.standard.string(forKey: "ensemble.watch.playbackTarget") ?? "") ?? .local {
        didSet {
            UserDefaults.standard.set(playbackTarget.rawValue, forKey: "ensemble.watch.playbackTarget")
        }
    }
    /// Chosen with Control iPhone: the Watch is a remote, and all new playback goes to the iPhone.
    @Published public var controlsPhone = UserDefaults.standard.bool(forKey: "ensemble.watch.controlsPhone") {
        didSet {
            UserDefaults.standard.set(controlsPhone, forKey: "ensemble.watch.controlsPhone")
        }
    }
    @Published public private(set) var queueRevision = 0

    public let playback = WatchPlaybackController()

    private let discovery: EnsemblePlexDiscoveryService
    private let catalog: EnsemblePlexCatalogService
    private let catalogStore: WatchCatalogStore
    private let artworkManager: ArtworkDownloadManagerProtocol
    private let playbackQueueStore: WatchPlaybackQueueStore
    private let cloudPreferences: WatchCloudPreferenceStore
    private let authService: PlexAuthService
    private let hiddenMediaCloud: WatchHiddenMediaCloudStore
    private let detailStore = WatchDetailStore()
    private var hiddenIdentities: Set<HiddenMediaIdentity> = []
    private var allCatalogSnapshot: EnsemblePlexCatalogSnapshot?
    private var libraryTrackCache: [EnsembleTrack]?
    private var songSectionCache: [String: [WatchSongSection]] = [:]
    private var albumGroupCache: [WatchMediaGroup]?
    private var artistGroupCache: [WatchMediaGroup]?
    private var playlistGroupCache: [WatchPlaylistGroup]?
    private var autoplayTask: Task<Void, Never>?
    private var hiddenMediaTask: Task<Void, Never>?

    private var discoveredServers: [EnsemblePlexServer] = []
    private var bootstrapTask: Task<Void, Never>?
    private var bootstrapTaskID: UUID?
    private var linkPollTask: Task<Void, Never>?
    private var playbackStatusCancellable: AnyCancellable?
    private var playbackTimeCancellable: AnyCancellable?
    private var queuePreparationTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var detailRequestID: UUID?
    private var playbackTask: Task<Void, Never>?
    private var playbackPrefetchTask: Task<Void, Never>?
    private var playbackRequestID: UUID?
    private var favoriteUpdates = Set<String>()
    private var hasRestoredPlaybackQueue = false
    private var playbackQueue: WatchPlaybackQueue

    public init(
        discovery: EnsemblePlexDiscoveryService = EnsemblePlexDiscoveryService(),
        catalog: EnsemblePlexCatalogService = EnsemblePlexCatalogService(),
        catalogStore: WatchCatalogStore = WatchCatalogStore(),
        artworkManager: ArtworkDownloadManagerProtocol = ArtworkDownloadManager(
            storageDirectory: FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ArtworkCache", isDirectory: true)
        ),
        playbackQueueStore: WatchPlaybackQueueStore = WatchPlaybackQueueStore(),
        cloudPreferences: WatchCloudPreferenceStore = WatchCloudPreferenceStore(),
        authService: PlexAuthService = PlexAuthService(productName: "Ensemble Watch")
    ) {
        self.discovery = discovery
        self.catalog = catalog
        self.catalogStore = catalogStore
        self.artworkManager = artworkManager
        self.playbackQueueStore = playbackQueueStore
        self.playbackQueue = WatchPlaybackQueue()
        self.cloudPreferences = cloudPreferences
        self.hiddenMediaCloud = WatchHiddenMediaCloudStore(settings: cloudPreferences.settings)
        self.authService = authService
        playback.playbackEndedHandler = { [weak self] in
            self?.performQueueAdvance(.naturalEnd)
        }
        playback.playbackAdvancedHandler = { [weak self] track in
            self?.didAdvancePlayback(to: track)
        }
        playback.playNextHandler = { [weak self] in
            self?.playNext()
        }
        playback.playPreviousHandler = { [weak self] in
            self?.playPrevious()
        }
        playback.resumeHandler = { [weak self] in
            self?.resumeCurrentPlayback()
        }
        playback.setShuffleEnabledHandler = { [weak self] isEnabled in
            self?.setShuffleEnabled(isEnabled)
        }
        playback.setRepeatModeHandler = { [weak self] mode in
            self?.setRepeatMode(mode)
        }
        self.playbackStatusCancellable = playback.$status
            .dropFirst()
            .sink { [weak self] status in
                self?.playbackStatusMessage = Self.playbackStatusMessage(for: status)
            }
        self.playbackTimeCancellable = playback.$currentTime
            .throttle(for: .seconds(5), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] time in
                guard let self else { return }
                guard let item = playbackQueue.currentItem else { return }
                playbackQueue.setCurrentTime(time)
                playbackQueueStore.checkpoint(itemID: item.id, time: time)
            }

    }

    public var isReady: Bool {
        if case .ready = bootstrapState { return true }
        return false
    }

    public var currentQueueItem: WatchQueueItem? { playbackQueue.currentItem }

    public var upcomingQueueItems: [WatchQueueItem] {
        guard let currentIndex = playbackQueue.currentIndex else { return playbackQueue.items }
        return Array(playbackQueue.items.dropFirst(currentIndex + 1))
    }

    public var queueCount: Int { playbackQueue.items.count }
    public var queueIndex: Int? { playbackQueue.currentIndex }
    public var isShuffleEnabled: Bool { playbackQueue.isShuffleEnabled }
    public var repeatMode: WatchQueueRepeatMode { playbackQueue.repeatMode }
    public var isAutoplayEnabled: Bool { playbackQueue.isAutoplayEnabled }
    public var queueDisplayLimit: Int { WatchPlaybackQueue.displayLimit }

    public var shouldConfirmQueueReplacement: Bool {
        playbackQueue.hasUserQueueEdits && !playbackQueue.items.isEmpty
    }

    public func confirmQueueReplacement() {
        guard let request = pendingQueueReplacement else { return }
        pendingQueueReplacement = nil
        performQueueReplacement(request)
    }

    public func cancelQueueReplacement() {
        pendingQueueReplacement = nil
    }

    public func persistPlaybackQueue() {
        guard hasRestoredPlaybackQueue else { return }
        playbackQueue.setCurrentTime(playback.currentTime)
        playbackQueueStore.saveAsync(playbackQueue.snapshotForPersistence())
    }

    private func invalidateBrowseProjections() {
        libraryTrackCache = nil
        songSectionCache = [:]
        albumGroupCache = nil
        artistGroupCache = nil
        playlistGroupCache = nil
    }

    public var playlistGroups: [WatchPlaylistGroup] {
        if let playlistGroupCache { return playlistGroupCache }
        let groups = WatchPlaylistGroup.grouped(catalogSnapshot?.playlists ?? [], preferences: mergingPreferences)
        playlistGroupCache = groups
        return groups
    }

    /// Songs or Favorites by index letter, in the Watch's list order. Sorting every song takes a noticeable
    /// fraction of a second, so it runs once per catalog, order and filter, not on every redraw.
    public func librarySongSections(
        favoritesOnly: Bool,
        order: EnsembleCompanionCollection.Order
    ) -> [WatchSongSection] {
        let key = "\(favoritesOnly)-\(order.rawValue)"
        if let cached = songSectionCache[key] { return cached }
        let sections = WatchSongSection.sections(
            favoritesOnly ? libraryTracks.filter { $0.isFavorite == true } : libraryTracks,
            order: order
        )
        songSectionCache[key] = sections
        return sections
    }

    public var libraryTracks: [EnsembleTrack] {
        if let libraryTrackCache { return libraryTrackCache }
        let tracks = projectedTracks(catalogSnapshot?.tracks ?? [])
        libraryTrackCache = tracks
        return tracks
    }

    private var artistGroups: [WatchMediaGroup] {
        if let artistGroupCache { return artistGroupCache }
        let groups = WatchMediaGroup.grouped(catalogSnapshot?.artists ?? [], preferences: mergingPreferences)
        artistGroupCache = groups
        return groups
    }

    private var albumGroups: [WatchMediaGroup] {
        if let albumGroupCache { return albumGroupCache }
        let groups = WatchMediaGroup.grouped(catalogSnapshot?.albums ?? [], preferences: mergingPreferences)
        albumGroupCache = groups
        return groups
    }

    public var libraryArtists: [EnsembleMediaSummary] { artistGroups.map(\.primaryItem) }
    public var libraryAlbums: [EnsembleMediaSummary] { albumGroups.map(\.primaryItem) }

    public var recentlyAddedAlbums: [EnsembleMediaSummary] {
        let albums = (catalogSnapshot?.recentlyAdded ?? []).filter { $0.kind == .album && !isHidden($0) }
        return WatchMediaGroup.grouped(albums, preferences: mergingPreferences).map(\.primaryItem)
    }

    public var libraryGenres: [EnsembleGenreSummary] {
        catalogSnapshot?.genres ?? []
    }

    public var hiddenItems: [EnsembleMediaSummary] {
        guard let snapshot = allCatalogSnapshot else { return [] }
        let candidates = snapshot.albums + snapshot.artists + snapshot.playlists + snapshot.tracks.map(\.summary)
        return hiddenIdentities.compactMap { identity in
            candidates.first {
                $0.id == identity.itemID
                    && $0.sourceKey == identity.sourceCompositeKey
                    && $0.kind.rawValue == identity.kind.rawValue
            }
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    public func playlistGroup(containing item: EnsembleMediaSummary) -> WatchPlaylistGroup? {
        guard item.kind == .playlist else { return nil }
        return playlistGroups.first { group in
            group.playlists.contains { $0.id == item.id && $0.sourceKey == item.sourceKey }
        }
    }

    public func mediaGroup(containing item: EnsembleMediaSummary) -> WatchMediaGroup? {
        let groups: [WatchMediaGroup]
        switch item.kind {
        case .album: groups = albumGroups
        case .artist: groups = artistGroups
        case .playlist: groups = WatchMediaGroup.grouped(catalogSnapshot?.playlists ?? [], preferences: mergingPreferences)
        case .track: return nil
        }
        return groups.first { group in group.items.contains { $0.id == item.id && $0.sourceKey == item.sourceKey } }
    }

    public func start() {
        guard bootstrapTask == nil else { return }
        startBootstrapTask(forceRefresh: false)
        Task { [weak self, cloudPreferences] in
            await cloudPreferences.setChangeHandler { [weak self] in
                await self?.cloudPreferencesDidChange()
            }
            await cloudPreferences.refresh()
            self?.refreshHiddenMedia()
        }
    }

    /// Fetches settings-zone changes when the watch app comes forward.
    public func refreshCloudPreferences() {
        Task { [cloudPreferences, weak self] in
            await cloudPreferences.refresh()
            self?.refreshHiddenMedia()
        }
    }

    public func refresh() {
        bootstrapTask?.cancel()
        startBootstrapTask(forceRefresh: true)
    }

    /// Applies synced preferences after the settings zone or the key-value store changes.
    public func cloudPreferencesDidChange() {
        Task { [weak self] in
            guard let self else { return }
            mergingPreferences = await cloudPreferences.mergingPreferences()
            if let pins = await cloudPreferences.pinnedReferences() {
                await applyPinnedReferences(pins)
            }
            accentColorName = await cloudPreferences.accentColorName()

            let remoteEntries = await cloudPreferences.selectedLibraryFlagEntries()
            let localEntries = catalogStore.loadLibraryFlagEntries()
            let mergedEntries = EnsembleLibraryFlagPolicy.merged(
                local: localEntries,
                remote: remoteEntries
            )
            if mergedEntries != localEntries {
                catalogStore.saveLibraryFlagEntries(mergedEntries)
            }
            if mergedEntries != remoteEntries {
                await cloudPreferences.saveSelectedLibraryFlagEntries(mergedEntries)
            }
            guard !discoveredServers.isEmpty else { return }
            let flags = mergedEntries.mapValues(\.isEnabled)
            discoveredServers = applyLibraryFlags(flags, to: discoveredServers)
            sourceAccounts = Self.buildSourceAccounts(from: discoveredServers)
            libraries = (try? catalog.selectedLibraries(
                from: discoveredServers,
                fallbackToAllDiscovered: false
            )) ?? []
            pruneMediaToSelectedLibraries()
        }
    }

    public func setAccentColorName(_ name: String) {
        let allowed = ["purple", "blue", "pink", "red", "orange", "yellow", "green"]
        guard allowed.contains(name) else { return }
        accentColorName = name
        Task { await cloudPreferences.saveAccentColorName(name) }
    }

    public func startLinkFlow() {
        linkPollTask?.cancel()
        linkPollTask = Task { [weak self] in
            await self?.requestAndPollLink()
        }
    }

    public func tracks(for item: EnsembleMediaSummary) {
        detailTask?.cancel()
        let requestID = UUID()
        detailRequestID = requestID
        detailStatusMessage = "Loading \(item.title)"
        let items = presentationItems(for: item)
        detailTracks = projectedTracks(items.flatMap(cachedTracks(for:)), albumOrdered: item.kind == .album)
        detailTask = Task { [weak self] in
            guard let self else { return }
            let cached = await cachedDetailTracks(for: items, interleaved: false)
            guard !Task.isCancelled, detailRequestID == requestID else { return }
            if let cached { detailTracks = projectedTracks(cached, albumOrdered: item.kind == .album) }
            let result = await loadTracks(for: items, albumOrdered: item.kind == .album)
            guard !Task.isCancelled, detailRequestID == requestID else { return }
            if result.failureCount == 0 || !result.tracks.isEmpty { detailTracks = result.tracks }
            detailStatusMessage = Self.trackLoadStatus(
                trackCount: detailTracks.count,
                failureCount: result.failureCount
            )
        }
    }

    public func loadTracks(for item: EnsembleMediaSummary) async -> [EnsembleTrack] {
        await loadTracks(for: presentationItems(for: item), albumOrdered: item.kind == .album).tracks
    }

    public func loadTracks(for group: WatchPlaylistGroup) async -> [EnsembleTrack] {
        await mergedTracks(for: group).tracks
    }

    public func loadTracks(for genre: EnsembleGenreSummary) async -> [EnsembleTrack] {
        (try? await genreTracks(for: genre)) ?? []
    }

    private func genreTracks(for genre: EnsembleGenreSummary) async throws -> [EnsembleTrack] {
        let key = WatchDetailStore.key(source: genre.sourceKey, kind: "genre", id: genre.id)
        let cached = await detailStore.load(key: key)
        if let cached, cached.isFresh { return cached.tracks.filter { !isHidden($0) } }
        do {
            guard libraries.contains(where: { $0.sourceKey == genre.sourceKey }) else { throw EnsemblePlexError.noReachableServer }
            let tracks = try await catalog.tracks(for: genre, in: libraries)
            try Task.checkCancellation()
            try? await detailStore.save(tracks, key: key)
            return tracks.filter { !isHidden($0) }
        } catch {
            if let cached, !Task.isCancelled { return cached.tracks.filter { !isHidden($0) } }
            throw error
        }
    }

    private func cachedDetailTracks(for items: [EnsembleMediaSummary], interleaved: Bool) async -> [EnsembleTrack]? {
        var trackSets: [[EnsembleTrack]] = []
        var hasCachedEntry = false
        for item in items {
            let key = WatchDetailStore.key(source: item.sourceKey, kind: item.kind.rawValue, id: item.id)
            let entry = await detailStore.load(key: key)
            hasCachedEntry = hasCachedEntry || entry != nil
            trackSets.append(entry?.tracks ?? cachedTracks(for: item))
        }
        guard hasCachedEntry else { return nil }
        return (interleaved ? PlexPlaylistMergeRules.interleaved(trackSets) : trackSets.flatMap { $0 }).filter { !isHidden($0) }
    }

    public func loadPlaylistTargets() async {
        guard !libraries.isEmpty else { return }
        do {
            let targets = try await catalog.playlistTargets(in: libraries)
            guard !Task.isCancelled else { return }
            playlistTargets = targets
        } catch {
            guard !Task.isCancelled else { return }
            statusMessage = error.localizedDescription
        }
    }

    public func recentPlaylistTarget(for sourceKeys: [String]) -> EnsemblePlexPlaylistTarget? {
        playlistTargets.filter { target in
            !target.isSmart && sourceKeys.contains { EnsembleSourceScope.isCompatible($0, target.sourceKey) }
        }.max {
            ($0.updatedAt ?? 0, $0.id) < ($1.updatedAt ?? 0, $1.id)
        }
    }

    public func playlistServerTitle(for sourceKey: String) -> String {
        discoveredServers.first { $0.sourceKey == sourceKey }?.name ?? "Plex Server"
    }

    @discardableResult
    public func addToPlaylist(_ tracks: [EnsembleTrack], target: EnsemblePlexPlaylistTarget) async -> Int? {
        do {
            let count = try await catalog.addTracks(tracks, to: target, in: libraries)
            statusMessage = count == 0 ? "Already in \(target.title)" : "Added to \(target.title)"
            return count
        } catch {
            statusMessage = error.localizedDescription
            return nil
        }
    }

    public func createPlaylist(title: String, tracks: [EnsembleTrack], sourceKey: String) async -> Bool {
        do {
            let target = try await catalog.createPlaylist(
                title: title,
                tracks: tracks,
                sourceKey: sourceKey,
                in: libraries
            )
            playlistTargets.append(target)
            statusMessage = "Created \(target.title)"
            return true
        } catch {
            statusMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func delete(_ item: EnsembleMediaSummary) async -> Bool {
        do {
            try await catalog.delete(item, in: libraries)
            statusMessage = "Deleted \(item.title)"
            refresh()
            return true
        } catch {
            statusMessage = error.localizedDescription
            return false
        }
    }

    public func isFavorite(_ track: EnsembleTrack) -> Bool {
        let stored =
            detailTracks.first { $0.matchesFavoriteSource(of: track) }
            ?? (allCatalogSnapshot ?? catalogSnapshot)?.tracks.first { $0.matchesFavoriteSource(of: track) }
            ?? playbackQueue.tracks.first { $0.matchesFavoriteSource(of: track) }
        return (stored ?? track).isFavorite == true
    }

    public func toggleFavorite(_ track: EnsembleTrack) {
        let key = "\(track.sourceKey)||\(track.id)"
        guard favoriteUpdates.insert(key).inserted else { return }
        let isFavorite = !self.isFavorite(track)
        Task { [weak self] in
            guard let self else { return }
            defer { favoriteUpdates.remove(key) }
            do {
                try await catalog.rateTrack(track, rating: isFavorite ? 10 : nil, in: libraries)
                applyFavorite(isFavorite, for: track)
                await detailStore.updateFavorite(isFavorite, for: track)
                try? await catalogStore.updateFavorite(isFavorite, for: track)
                statusMessage = isFavorite ? "Favorited \(track.title)" : "Unfavorited \(track.title)"
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func applyFavorite(_ isFavorite: Bool, for track: EnsembleTrack) {
        let updatedDetails = detailTracks.map { $0.updatingFavorite(isFavorite, for: track) }
        if updatedDetails != detailTracks { detailTracks = updatedDetails }
        if let snapshot = allCatalogSnapshot ?? catalogSnapshot,
            let index = snapshot.tracks.firstIndex(where: { $0.matchesFavoriteSource(of: track) })
        {
            var tracks = snapshot.tracks
            tracks[index] = tracks[index].updatingFavorite(isFavorite, for: track)
            allCatalogSnapshot = EnsemblePlexCatalogSnapshot(
                fetchedAt: snapshot.fetchedAt,
                libraries: snapshot.libraries,
                pins: snapshot.pins,
                albums: snapshot.albums,
                artists: snapshot.artists,
                playlists: snapshot.playlists,
                recentlyAdded: snapshot.recentlyAdded,
                tracks: tracks,
                genres: snapshot.genres
            )
            applyHiddenMediaFilter()
        }
        playback.updateFavorite(isFavorite, for: track)
        if playbackQueue.setFavorite(isFavorite, for: track) {
            persistPlaybackQueue()
        }
    }

    public func tracks(for group: WatchPlaylistGroup) {
        detailTask?.cancel()
        let requestID = UUID()
        detailRequestID = requestID
        detailStatusMessage = "Loading \(group.title)"
        detailTracks = []
        detailTask = Task { [weak self] in
            guard let self else { return }
            let cached = await cachedDetailTracks(for: group.playlists, interleaved: true)
            guard !Task.isCancelled, detailRequestID == requestID else { return }
            if let cached { detailTracks = projectedTracks(cached) }
            let result = await mergedTracks(for: group)
            guard !Task.isCancelled, detailRequestID == requestID else { return }
            detailTracks = result.tracks
            detailStatusMessage = Self.trackLoadStatus(trackCount: result.tracks.count, failureCount: result.failureCount)
        }
    }

    public func tracks(for genre: EnsembleGenreSummary) {
        detailTask?.cancel()
        let requestID = UUID()
        detailRequestID = requestID
        detailStatusMessage = "Loading \(genre.title)"
        detailTracks = []
        detailTask = Task { [weak self] in
            guard let self else { return }
            do {
                let key = WatchDetailStore.key(source: genre.sourceKey, kind: "genre", id: genre.id)
                if let cached = await detailStore.load(key: key) {
                    guard !Task.isCancelled, detailRequestID == requestID else { return }
                    detailTracks = cached.tracks.filter { !isHidden($0) }
                }
                let tracks = try await genreTracks(for: genre)
                guard !Task.isCancelled, detailRequestID == requestID else { return }
                let visibleTracks = tracks.filter { !self.isHidden($0) }
                detailTracks = visibleTracks
                detailStatusMessage = visibleTracks.isEmpty ? "No tracks found." : "Ready"
            } catch {
                guard !Task.isCancelled, detailRequestID == requestID else { return }
                detailTracks = []
                detailStatusMessage = error.localizedDescription
            }
        }
    }

    public func play(_ track: EnsembleTrack) {
        let queue = detailTracks.contains(where: { Self.sameTrack($0, track) }) ? detailTracks : [track]
        play(track, in: queue)
    }

    public func play(_ track: EnsembleTrack, in queue: [EnsembleTrack]) {
        guard !isHidden(track) else { return }
        queuePreparationTask?.cancel()
        requestQueueReplacement(
            WatchQueueReplacementRequest(
                tracks: queue.filter { !isHidden($0) },
                startingTrack: track,
                kind: .play
            )
        )
    }

    public func play(_ tracks: [EnsembleTrack], shuffled: Bool = false) {
        queuePreparationTask?.cancel()
        playbackTask?.cancel()
        requestQueueReplacement(
            WatchQueueReplacementRequest(
                tracks: tracks.filter { !isHidden($0) },
                kind: shuffled ? .shuffle : .play
            )
        )
    }

    public func playNext(_ tracks: [EnsembleTrack]) {
        let visibleTracks = tracks.filter { !isHidden($0) }
        guard !visibleTracks.isEmpty else { return }
        guard playbackQueue.currentTrack != nil else {
            play(visibleTracks)
            return
        }
        playbackQueue.insert(visibleTracks, source: .upNext, playNext: true)
        preloadNextTrack()
        markQueueChanged()
    }

    public func playLast(_ tracks: [EnsembleTrack]) {
        let visibleTracks = tracks.filter { !isHidden($0) }
        guard !visibleTracks.isEmpty else { return }
        guard playbackQueue.currentTrack != nil else {
            play(visibleTracks)
            return
        }
        playbackQueue.insert(visibleTracks, source: .continuePlaying, playNext: false)
        preloadNextTrack()
        markQueueChanged()
    }

    public func playQueueItem(id: String) {
        guard let index = playbackQueue.items.firstIndex(where: { $0.id == id }),
              let track = playbackQueue.select(index: index) else { return }
        playbackTarget = .local
        markQueueChanged()
        startPlayback(track)
        refreshAutoplayQueue()
    }

    public func toggleShuffle() {
        setShuffleEnabled(!playbackQueue.isShuffleEnabled)
    }

    public func setShuffleEnabled(_ isEnabled: Bool) {
        guard playbackQueue.setShuffleEnabled(isEnabled) else { return }
        preloadNextTrack()
        markQueueChanged()
        playback.updatePlaybackModes(isShuffleEnabled: isEnabled, repeatMode: playbackQueue.repeatMode)
    }

    public func cycleRepeatMode() {
        let nextRawValue = EnsembleQueuePolicy.nextRepeatRawValue(
            current: playbackQueue.repeatMode.rawValue,
            caseCount: WatchQueueRepeatMode.allCases.count
        )
        setRepeatMode(WatchQueueRepeatMode(rawValue: nextRawValue) ?? .off)
    }

    public func setRepeatMode(_ mode: WatchQueueRepeatMode) {
        guard playbackQueue.setRepeatMode(mode) else { return }
        preloadNextTrack()
        markQueueChanged()
        playback.updatePlaybackModes(isShuffleEnabled: playbackQueue.isShuffleEnabled, repeatMode: mode)
    }

    public func toggleAutoplay() {
        playbackQueue.toggleAutoplay()
        markQueueChanged()
        refreshAutoplayQueue()
    }

    public func playRadio(_ tracks: [EnsembleTrack]) {
        let visibleTracks = tracks.filter { !isHidden($0) }
        guard !visibleTracks.isEmpty else { return }
        requestQueueReplacement(
            WatchQueueReplacementRequest(
                tracks: visibleTracks,
                kind: .radio
            )
        )
    }

    public func play(_ item: EnsembleMediaSummary, shuffled: Bool = false) {
        playbackTarget = .local
        playbackStatusMessage = "Preparing \(item.title)"
        queuePreparationTask?.cancel()
        playbackTask?.cancel()
        queuePreparationTask = Task { [weak self] in
            guard let self else { return }
            let result = await loadTracks(
                for: presentationItems(for: item),
                albumOrdered: item.kind == .album
            )
            guard !Task.isCancelled else { return }
            guard !result.tracks.isEmpty else {
                playbackStatusMessage = Self.trackLoadStatus(trackCount: 0, failureCount: result.failureCount)
                return
            }
            requestQueueReplacement(
                WatchQueueReplacementRequest(
                    tracks: result.tracks,
                    kind: shuffled ? .shuffle : .play
                )
            )
        }
    }

    public func play(_ group: WatchPlaylistGroup, shuffled: Bool = false) {
        playbackTarget = .local
        playbackStatusMessage = "Preparing \(group.title)"
        queuePreparationTask?.cancel()
        playbackTask?.cancel()
        queuePreparationTask = Task { [weak self] in
            guard let self else { return }
            let result = await mergedTracks(for: group)
            guard !Task.isCancelled else { return }
            guard !result.tracks.isEmpty else {
                playbackStatusMessage = Self.trackLoadStatus(trackCount: 0, failureCount: result.failureCount)
                return
            }
            requestQueueReplacement(
                WatchQueueReplacementRequest(
                    tracks: result.tracks,
                    kind: shuffled ? .shuffle : .play
                )
            )
        }
    }

    public var canPlayPrevious: Bool {
        playbackQueue.currentTrack != nil
    }

    public var canPlayNext: Bool {
        if case .item = playbackQueue.advanceDecision(for: .next) { return true }
        return false
    }

    public func playPrevious() {
        guard playbackQueue.currentTrack != nil else { return }
        if playback.currentTime > 3 {
            playback.restart()
            return
        }

        guard let track = playbackQueue.previous() else {
            playback.restart()
            return
        }
        markQueueChanged()
        startPlayback(track)
    }

    public func playNext() {
        if let track = playbackQueue.nextTrack, playback.advanceToPreloadedTrack(track) { return }
        performQueueAdvance(.next)
    }

    private func replacePlaybackQueue(
        with tracks: [EnsembleTrack],
        startingAt track: EnsembleTrack? = nil,
        shuffled: Bool = false
    ) {
        playbackTarget = .local
        guard let track = playbackQueue.replace(
            with: tracks,
            startingAt: track,
            shuffled: shuffled
        ) else {
            playbackStatusMessage = "No tracks found."
            return
        }
        markQueueChanged()
        startPlayback(track)
    }

    private func requestQueueReplacement(_ request: WatchQueueReplacementRequest) {
        guard !request.tracks.isEmpty else { return }
        if shouldConfirmQueueReplacement {
            pendingQueueReplacement = request
            return
        }
        performQueueReplacement(request)
    }

    private func performQueueReplacement(_ request: WatchQueueReplacementRequest) {
        switch request.kind {
        case .play:
            replacePlaybackQueue(
                with: request.tracks,
                startingAt: request.startingTrack
            )
        case .shuffle:
            replacePlaybackQueue(with: request.tracks, shuffled: true)
        case .radio:
            replacePlaybackQueue(with: request.tracks, shuffled: true)
            playbackQueue.setAutoplayEnabled(true)
            markQueueChanged()
            refreshAutoplayQueue()
        }
    }

    private func startPlayback(_ track: EnsembleTrack, restoringTime: TimeInterval? = nil) {
        playbackTask?.cancel()
        playbackPrefetchTask?.cancel()
        let requestID = UUID()
        playbackRequestID = requestID
        playback.updateQueue(index: playbackQueue.currentIndex, count: playbackQueue.tracks.count)
        playback.prepare(track: track)
        playbackStatusMessage = "Preparing stream"

        playbackTask = Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await catalog.streamURL(for: track, in: libraries)
                guard !Task.isCancelled, playbackRequestID == requestID else { return }
                playback.play(track: playback.currentTrack ?? track, url: url, startTime: restoringTime ?? 0)
                playbackStatusMessage = "Playing on Apple Watch"
                preloadNextTrack()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, playbackRequestID == requestID else { return }
                playback.fail(track: track, error: error)
                playbackStatusMessage = error.localizedDescription
            }
        }
    }

    private func preloadNextTrack() {
        playbackPrefetchTask?.cancel()
        let nextTrack = playbackQueue.nextTrackForPreload
        guard playback.reconcilePreload(with: nextTrack), let track = nextTrack else { return }

        playbackPrefetchTask = Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await catalog.streamURL(for: track, in: libraries)
                guard !Task.isCancelled,
                    let nextTrack = playbackQueue.nextTrackForPreload,
                    WatchPlaybackQueue.sameTrack(nextTrack, track)
                else { return }
                playback.preload(track: nextTrack, url: url)
            } catch {
                return
            }
        }
    }

    private func didAdvancePlayback(to track: EnsembleTrack) {
        guard let nextTrack = playbackQueue.nextTrackForPreload, WatchPlaybackQueue.sameTrack(nextTrack, track) else {
            if let currentTrack = playbackQueue.currentTrack {
                playback.restore(track: currentTrack, time: 0)
                performQueueAdvance(.naturalEnd)
            }
            return
        }
        _ = playbackQueue.advance()
        markQueueChanged()
        playbackStatusMessage = "Playing on Apple Watch"
        preloadNextTrack()
        refreshAutoplayQueue()
    }

    /// Applies the shared queue rule that the iPhone player also follows.
    private func performQueueAdvance(_ trigger: EnsembleQueueAdvanceTrigger) {
        guard let currentIndex = playbackQueue.currentIndex else { return }
        switch playbackQueue.advanceDecision(for: trigger) {
        case .repeatCurrent:
            playback.restart()
        case let .item(index, _):
            let track = index == currentIndex + 1 ? playbackQueue.advance() : playbackQueue.select(index: index)
            guard let track else { return }
            markQueueChanged()
            startPlayback(track)
            refreshAutoplayQueue()
        case .continuation:
            refreshAutoplayQueue()
            playback.settleAtStart()
        case .endOfQueue, .unavailable:
            playback.settleAtStart()
        }
    }

    private func refreshAutoplayQueue() {
        autoplayTask?.cancel()
        let items = playbackQueue.items
        guard playbackQueue.isAutoplayEnabled,
            playbackQueue.autoplayShortfall > 0,
              !libraries.isEmpty,
            let seedIndex = EnsembleQueuePolicy.autoplaySeedIndex(in: items, source: { $0.source })
        else { return }
        let seed = items[seedIndex].track
        let catalog = catalog
        let libraries = libraries
        let revision = queueRevision
        autoplayTask = Task { [weak self] in
            guard let self else { return }
            guard let recommendations = try? await catalog.recommendedTracks(
                for: seed,
                in: libraries,
                limit: 10
            ) else { return }
            guard !Task.isCancelled, playbackQueue.isAutoplayEnabled, queueRevision == revision else { return }
            let unique = recommendations.filter { candidate in
                !self.playbackQueue.items.contains {
                    $0.track.id == candidate.id && $0.track.sourceKey == candidate.sourceKey
                }
            }
            guard !unique.isEmpty else { return }
            playbackQueue.appendAutoplay(unique)
            markQueueChanged()
            preloadNextTrack()
        }
    }

    private func resumeCurrentPlayback() {
        guard let track = playbackQueue.currentTrack else { return }
        playbackTarget = .local
        startPlayback(track, restoringTime: playback.currentTime)
    }

    private func markQueueChanged() {
        hasRestoredPlaybackQueue = true
        queueRevision &+= 1
        playback.updateQueue(index: playbackQueue.currentIndex, count: playbackQueue.tracks.count)
        persistPlaybackQueue()
    }

    public func isPinned(_ item: EnsembleMediaSummary) -> Bool {
        Self.containsPinnedItem(presentationItems(for: item), pinnedItemIDs: pinnedItemIDs)
    }

    public func canPin(_ item: EnsembleMediaSummary) -> Bool {
        WatchPinnedReference.pinType(for: item.kind) != nil
    }

    public func togglePin(_ item: EnsembleMediaSummary) {
        togglePins(presentationItems(for: item), title: item.title)
    }

    public func isPinned(_ group: WatchPlaylistGroup) -> Bool {
        Self.containsPinnedItem(group.playlists, pinnedItemIDs: pinnedItemIDs)
    }

    public func canPin(_ group: WatchPlaylistGroup) -> Bool {
        group.playlists.allSatisfy(canPin)
    }

    public func togglePin(_ group: WatchPlaylistGroup) {
        togglePins(group.playlists, title: group.title)
    }

    private func togglePins(_ items: [EnsembleMediaSummary], title: String) {
        guard !items.isEmpty, items.allSatisfy(canPin) else { return }
        Task { [weak self] in
            guard let self else { return }
            var pins = await cloudPreferences.pinnedReferences()
                ?? (allCatalogSnapshot ?? catalogSnapshot)?.pins.compactMap(WatchPinnedReference.init(item:))
                ?? []
            let currentPinnedItemIDs = Set(pins.map {
                Self.pinIdentity(id: $0.id, sourceKey: $0.sourceCompositeKey)
            })
            let shouldUnpin = Self.containsPinnedItem(items, pinnedItemIDs: currentPinnedItemIDs)
            if shouldUnpin {
                pins.removeAll { pin in items.contains { pin.matches($0) } }
            } else {
                pins.append(contentsOf: items.compactMap { item in
                    pins.contains { $0.matches(item) } ? nil : WatchPinnedReference(item: item)
                })
            }

            await cloudPreferences.savePinnedReferences(pins)
            await applyPinnedReferences(pins)
            statusMessage = shouldUnpin ? "Unpinned \(title)" : "Pinned \(title)"
        }
    }

    public func artworkURL(for item: EnsembleMediaSummary, size: Int = 96) async -> URL? {
        let ratingKey = item.kind == .track ? item.albumID ?? item.id : item.id
        let type: ArtworkType = item.kind == .track && item.albumID != nil
            ? .album
            : ArtworkType(rawValue: item.kind.rawValue) ?? .album
        return await cachedArtworkURL(
            remoteURL: catalog.artworkURL(for: item, in: libraries, size: size),
            identity: ArtworkIdentity(
                ratingKey: ratingKey,
                type: type,
                sourcePath: item.artworkPath,
                dateModifiedSeconds: nil,
                requestedPixelDimension: size,
                sourceCompositeKey: item.sourceKey
            ),
            size: size
        )
    }

    public func artworkURL(for track: EnsembleTrack, size: Int = 96) async -> URL? {
        return await cachedArtworkURL(
            remoteURL: catalog.artworkURL(for: track, in: libraries, size: size),
            identity: ArtworkIdentity(
                ratingKey: track.albumID ?? track.id,
                type: track.albumID == nil ? .track : .album,
                sourcePath: track.artworkPath,
                dateModifiedSeconds: nil,
                requestedPixelDimension: size,
                sourceCompositeKey: track.sourceKey
            ),
            size: size
        )
    }

    private func cachedArtworkURL(
        remoteURL: URL?,
        identity: ArtworkIdentity,
        size: Int
    ) async -> URL? {
        if await artworkManager.localArtworkExists(
            ratingKey: identity.ratingKey,
            type: identity.type,
            sourceCompositeKey: identity.sourceCompositeKey,
            sourcePath: identity.sourcePath,
            dateModifiedSeconds: identity.dateModifiedSeconds,
            minimumPixelDimension: size
        ), let path = try? await artworkManager.getLocalArtworkPath(
            ratingKey: identity.ratingKey,
            type: identity.type,
            sourceCompositeKey: identity.sourceCompositeKey,
            sourcePath: identity.sourcePath,
            dateModifiedSeconds: identity.dateModifiedSeconds
        ) {
            return URL(fileURLWithPath: path)
        }
        guard let remoteURL else { return nil }
        do {
            try await artworkManager.downloadAndCacheArtwork(from: remoteURL, identity: identity)
            guard let path = try await artworkManager.getLocalArtworkPath(
                ratingKey: identity.ratingKey,
                type: identity.type,
                sourceCompositeKey: identity.sourceCompositeKey,
                sourcePath: identity.sourcePath,
                dateModifiedSeconds: identity.dateModifiedSeconds
            ) else {
                return remoteURL
            }
            return URL(fileURLWithPath: path)
        } catch {
            return remoteURL
        }
    }

    public func toggleLibrarySelection(_ row: WatchSourceLibraryRow) {
        var entries = catalogStore.loadLibraryFlagEntries()
        entries[row.id] = EnsembleLibraryFlagEntry(
            key: row.id,
            isEnabled: !row.isEnabled,
            updatedAt: Date().timeIntervalSince1970
        )
        catalogStore.saveLibraryFlagEntries(entries)

        Task { [weak self] in
            guard let self else { return }
            await cloudPreferences.saveSelectedLibraryFlagEntries(entries)
        }

        let flags = entries.mapValues(\.isEnabled)
        discoveredServers = applyLibraryFlags(flags, to: discoveredServers)
        sourceAccounts = Self.buildSourceAccounts(from: discoveredServers)
        libraries = (try? catalog.selectedLibraries(from: discoveredServers, fallbackToAllDiscovered: false)) ?? []
        pruneMediaToSelectedLibraries()
        statusMessage = libraries.isEmpty ? "Enable at least one library." : "Selection saved. Refresh to update the library."
    }

    public func refreshSelectedLibraries() {
        guard !isCatalogRefreshing else { return }
        refresh()
    }

    private func mergedTracks(
        for group: WatchPlaylistGroup
    ) async -> (tracks: [EnsembleTrack], failureCount: Int) {
        await loadTracks(for: group.playlists, albumOrdered: false, interleaved: true)
    }

    private func presentationItems(for item: EnsembleMediaSummary) -> [EnsembleMediaSummary] {
        mediaGroup(containing: item)?.items ?? [item]
    }

    private func loadTracks(
        for items: [EnsembleMediaSummary],
        albumOrdered: Bool,
        interleaved: Bool = false
    ) async -> (tracks: [EnsembleTrack], failureCount: Int) {
        let catalog = catalog
        let libraries = libraries
        let store = detailStore
        let fallbackTracks = items.map(cachedTracks(for:))
        return await withTaskGroup(of: (Int, [EnsembleTrack]?, Bool).self) { tasks in
            for (index, item) in items.enumerated() {
                tasks.addTask {
                    let key = WatchDetailStore.key(source: item.sourceKey, kind: item.kind.rawValue, id: item.id)
                    let cached = await store.load(key: key)
                    if let cached, cached.isFresh { return (index, cached.tracks, false) }
                    do {
                        guard libraries.contains(where: { $0.sourceKey == item.sourceKey || $0.server.sourceKey == item.sourceKey }) else {
                            throw EnsemblePlexError.noReachableServer
                        }
                        let tracks = try await catalog.tracks(for: item, in: libraries)
                        try Task.checkCancellation()
                        try? await store.save(tracks, key: key)
                        return (index, tracks, false)
                    } catch {
                        return (index, cached?.tracks ?? fallbackTracks[index], true)
                    }
                }
            }

            var trackSets = Array(repeating: [EnsembleTrack](), count: items.count)
            var failureCount = 0
            for await (index, tracks, failed) in tasks {
                trackSets[index] = tracks ?? []
                failureCount += failed ? 1 : 0
            }
            return (
                projectedTracks(
                    (interleaved ? PlexPlaylistMergeRules.interleaved(trackSets) : trackSets.flatMap { $0 })
                        .filter { !isHidden($0) },
                    albumOrdered: albumOrdered
                ),
                failureCount
            )
        }
    }

    private func projectedTracks(
        _ tracks: [EnsembleTrack],
        albumOrdered: Bool = false
    ) -> [EnsembleTrack] {
        let tracks = albumOrdered
            ? EnsembleMergeIdentity.albumOrdered(
                tracks,
                preferences: mergingPreferences,
                discNumber: \.discNumber,
                trackNumber: \.trackNumber,
                sourceKey: \.sourceKey
            )
            : tracks
        guard mergingPreferences.isEnabled, mergingPreferences.mergeTracks else { return tracks }
        return EnsembleMergeIdentity.collapsed(
            tracks,
            preferences: mergingPreferences,
            identity: {
                EnsembleMergeIdentity.track(
                    title: $0.title,
                    artist: $0.artistName,
                    album: $0.albumTitle,
                    trackNumber: $0.trackNumber,
                    discNumber: $0.discNumber,
                    duration: $0.duration
                )
            },
            sourceKey: \.sourceKey
        )
    }

    private func refreshHiddenMedia() {
        hiddenMediaTask?.cancel()
        hiddenMediaTask = Task { [weak self] in
            guard let self,
                  let identities = try? await hiddenMediaCloud.activeIdentities(),
                  !Task.isCancelled, identities != hiddenIdentities else { return }
            hiddenIdentities = identities
            applyHiddenMediaFilter()
        }
    }

    private func applyHiddenMediaFilter() {
        guard let rawSnapshot = allCatalogSnapshot ?? catalogSnapshot else { return }
        let selected = Self.cachedVisibleSnapshot(rawSnapshot, flags: catalogStore.loadLibraryFlags())
        let visible = EnsemblePlexCatalogSnapshot(
            fetchedAt: selected.fetchedAt,
            libraries: selected.libraries,
            pins: selected.pins.filter { !isHidden($0) },
            albums: selected.albums.filter { !isHidden($0) },
            artists: selected.artists.filter { !isHidden($0) },
            playlists: selected.playlists.filter { !isHidden($0) },
            recentlyAdded: selected.recentlyAdded.filter { !isHidden($0) },
            tracks: selected.tracks.filter { !isHidden($0) },
            genres: selected.genres
        )
        if catalogSnapshot != visible { catalogSnapshot = visible }
        let visibleTracks = detailTracks.filter { !isHidden($0) }
        if detailTracks != visibleTracks { detailTracks = visibleTracks }
    }

    private func isHidden(_ item: EnsembleMediaSummary) -> Bool {
        Self.isHidden(item, hiddenIdentities: hiddenIdentities)
    }

    private func isHidden(_ track: EnsembleTrack) -> Bool {
        Self.isHidden(track, hiddenIdentities: hiddenIdentities)
    }

    nonisolated static func isHidden(
        _ item: EnsembleMediaSummary,
        hiddenIdentities: Set<HiddenMediaIdentity>
    ) -> Bool {
        guard let kind = HiddenMediaKind(rawValue: item.kind.rawValue) else { return false }
        return hiddenIdentities.contains(.init(
            kind: kind,
            itemID: item.id,
            sourceCompositeKey: item.sourceKey
        )) || item.albumID.map { albumID in
            hiddenIdentities.contains(.init(
                kind: .album,
                itemID: albumID,
                sourceCompositeKey: item.sourceKey
            ))
        } == true || item.artistID.map { artistID in
            hiddenIdentities.contains(.init(
                kind: .artist,
                itemID: artistID,
                sourceCompositeKey: item.sourceKey
            ))
        } == true
    }

    nonisolated static func isHidden(
        _ track: EnsembleTrack,
        hiddenIdentities: Set<HiddenMediaIdentity>
    ) -> Bool {
        isHidden(track.summary, hiddenIdentities: hiddenIdentities)
    }

    nonisolated static func trackLoadStatus(trackCount: Int, failureCount: Int) -> String {
        if trackCount > 0 {
            return failureCount > 0 ? "Some sources unavailable." : "Ready"
        }
        return failureCount > 0 ? "Could not load tracks." : "No tracks found."
    }

    private static func sameTrack(_ lhs: EnsembleTrack, _ rhs: EnsembleTrack) -> Bool {
        lhs.id == rhs.id && lhs.playlistItemID == rhs.playlistItemID && lhs.sourceKey == rhs.sourceKey
    }

    private func startBootstrapTask(forceRefresh: Bool) {
        let taskID = UUID()
        let previousTask = bootstrapTask
        bootstrapTaskID = taskID
        bootstrapTask = Task { [weak self] in
            await previousTask?.value
            guard !Task.isCancelled else { return }
            await self?.bootstrap(forceRefresh: forceRefresh)
            self?.clearBootstrapTask(id: taskID)
        }
    }

    private func clearBootstrapTask(id: UUID) {
        guard bootstrapTaskID == id else { return }
        bootstrapTask = nil
        bootstrapTaskID = nil
    }

    private func bootstrap(forceRefresh: Bool = false) async {
        let startTime = ProcessInfo.processInfo.systemUptime
        if !hasRestoredPlaybackQueue {
            let savedQueue = await playbackQueueStore.loadAsync()
            guard !Task.isCancelled else { return }
            if !hasRestoredPlaybackQueue {
                playbackQueue = WatchPlaybackQueue(snapshot: savedQueue)
                hasRestoredPlaybackQueue = true
                playback.updatePlaybackModes(isShuffleEnabled: playbackQueue.isShuffleEnabled, repeatMode: playbackQueue.repeatMode)
                playback.updateQueue(index: playbackQueue.currentIndex, count: playbackQueue.items.count)
                if let track = playbackQueue.currentTrack {
                    playback.restore(track: track, time: playbackQueue.currentTime)
                }
                queueRevision &+= 1
            }
        }
        if catalogSnapshot == nil {
            hiddenIdentities = await hiddenMediaCloud.cachedIdentities()
            let snapshot: EnsemblePlexCatalogSnapshot?
            do {
                snapshot = try await catalogStore.loadSnapshot()
            } catch {
                guard !Task.isCancelled else { return }
                isCatalogRefreshing = false
                bootstrapState = .failed(error.localizedDescription)
                statusMessage = error.localizedDescription
                return
            }
            if let cached = snapshot, !Task.isCancelled {
                allCatalogSnapshot = cached
                applyHiddenMediaFilter()
                pinnedItemIDs = Set(cached.pins.map { Self.pinIdentity(id: $0.id, sourceKey: $0.sourceKey) })
            }
        }
        guard !Task.isCancelled else { return }
        bootstrapState = catalogSnapshot == nil ? .loading : .ready
        Self.logger.info("WATCH_STARTUP cachedAlbums=\(self.catalogSnapshot?.albums.count ?? 0) cachedTracks=\(self.catalogSnapshot?.tracks.count ?? 0) elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - startTime) * 1000))")
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "EnsembleAutomationDisableNetwork") {
            isCatalogRefreshing = false
            statusMessage = "Using cached library (offline simulation)"
            return
        }
        #endif
        isCatalogRefreshing = true
        defer { if !Task.isCancelled { isCatalogRefreshing = false } }
        refreshHiddenMedia()
        statusMessage = "Checking iCloud credentials"

        do {
            accentColorName = await cloudPreferences.accentColorName()
            mergingPreferences = await cloudPreferences.mergingPreferences()
            try Task.checkCancellation()
            if let pins = await cloudPreferences.pinnedReferences() {
                try Task.checkCancellation()
                await applyPinnedReferences(pins)
            }
            let credentials = try await discovery.loadSyncedCredentials()
            try Task.checkCancellation()
            try await finishBootstrap(credentials: credentials, forceRefresh: forceRefresh)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if error as? EnsemblePlexError == .noSyncedCredentials {
                bootstrapState = catalogSnapshot == nil ? .needsLink : .ready
                statusMessage = catalogSnapshot == nil ? "Sign in with Plex Link." : "Using cached library. Sign in to refresh."
            } else {
                bootstrapState = catalogSnapshot == nil ? .failed(error.localizedDescription) : .ready
                statusMessage = error.localizedDescription
            }
        }
    }

    private func finishBootstrap(credentials: [EnsembleAccountCredential], forceRefresh: Bool) async throws {
        statusMessage = "Finding Plex servers"
        let servers = try await discovery.discoverServers(from: credentials)
        try Task.checkCancellation()
        let flaggedServers = await applyStoredLibraryFlags(to: servers)
        try Task.checkCancellation()
        discoveredServers = flaggedServers
        sourceAccounts = Self.buildSourceAccounts(from: flaggedServers)
        libraries = try catalog.selectedLibraries(from: flaggedServers, fallbackToAllDiscovered: false)
        applyHiddenMediaFilter()
        refreshAutoplayQueue()

        let needsRefresh = forceRefresh || allCatalogSnapshot.map { Self.catalogNeedsRefresh($0) } != false
            || !Set(libraries.map(\.sourceKey)).isSubset(of: Self.catalogSourceKeys(allCatalogSnapshot))
        if !needsRefresh {
            statusMessage = "Ready"
            return
        }
        try await refreshSelectedCatalog()
        try Task.checkCancellation()
        bootstrapState = .ready
    }

    private func requestAndPollLink() async {
        guard !Task.isCancelled else { return }
        linkState = nil
        if catalogSnapshot == nil { bootstrapState = .loading }
        statusMessage = "Requesting Plex Link code"

        do {
            let state = try await authService.requestPIN()
            try Task.checkCancellation()
            linkState = WatchLinkState(code: state.pin.code, url: state.linkURL)
            if catalogSnapshot == nil { bootstrapState = .needsLink }
            statusMessage = "Enter the code at plex.tv/link"

            let token = try await authService.waitForAuthorization(
                pin: state.pin,
                pollInterval: 3,
                timeout: 300
            )
            try Task.checkCancellation()
            statusMessage = "Registering account"
            let credential = try await discovery.credential(from: token)
            try Task.checkCancellation()
            try await discovery.saveSyncedCredential(credential)
            try Task.checkCancellation()
            linkState = nil
            refresh()
        } catch {
            guard !Task.isCancelled else { return }
            linkState = nil
            if catalogSnapshot == nil { bootstrapState = .failed(error.localizedDescription) }
            statusMessage = error.localizedDescription
        }
    }

    private func refreshSelectedCatalog() async throws {
        try Task.checkCancellation()
        guard !libraries.isEmpty else {
            applyHiddenMediaFilter()
            statusMessage = "Enable at least one library."
            return
        }

        statusMessage = "Updating library"
        let cachedPins = (allCatalogSnapshot ?? catalogSnapshot)?.pins ?? []
        let pinnedReferences = await cloudPreferences.pinnedReferences()
        let snapshot = try await catalog.refreshSnapshot(
            libraries: libraries,
            previousSnapshot: allCatalogSnapshot ?? catalogSnapshot
        )
        try Task.checkCancellation()
        try await catalogStore.saveSnapshot(snapshot, libraries: libraries)
        try Task.checkCancellation()
        allCatalogSnapshot = snapshot
        if let pinnedReferences {
            await applyPinnedReferences(pinnedReferences)
        } else {
            await replacePins(cachedPins)
        }
        try Task.checkCancellation()
        applyHiddenMediaFilter()
        statusMessage = "Ready"
    }

    private func applyPinnedReferences(_ pins: [WatchPinnedReference]) async {
        pinnedItemIDs = Set(pins.map { Self.pinIdentity(id: $0.id, sourceKey: $0.sourceCompositeKey) })

        guard let snapshot = allCatalogSnapshot ?? catalogSnapshot else { return }
        let pinnedItems = Self.mergedPinnedItems(
            Self.resolvedPinnedItems(pins, in: snapshot),
            preferences: mergingPreferences
        )

        await replacePins(pinnedItems)
    }

    private func replacePins(_ pinnedItems: [EnsembleMediaSummary]) async {
        guard let snapshot = allCatalogSnapshot ?? catalogSnapshot else { return }

        let updatedSnapshot = EnsemblePlexCatalogSnapshot(
            fetchedAt: snapshot.fetchedAt,
            libraries: snapshot.libraries,
            pins: pinnedItems,
            albums: snapshot.albums,
            artists: snapshot.artists,
            playlists: snapshot.playlists,
            recentlyAdded: snapshot.recentlyAdded,
            tracks: snapshot.tracks,
            genres: snapshot.genres
        )

        if updatedSnapshot != snapshot {
            allCatalogSnapshot = updatedSnapshot
            try? await catalogStore.savePins(pinnedItems)
        }
        applyHiddenMediaFilter()
    }

    nonisolated static func resolvedPinnedItems(
        _ pins: [WatchPinnedReference],
        in snapshot: EnsemblePlexCatalogSnapshot
    ) -> [EnsembleMediaSummary] {
        let allItems = snapshot.albums + snapshot.artists + snapshot.playlists + snapshot.recentlyAdded
        return pins.compactMap { pin in
            allItems.first {
                $0.id == pin.id
                    && $0.sourceKey == pin.sourceCompositeKey
                    && $0.kind.rawValue == pin.type
            }
        }
    }

    nonisolated static func mergedPinnedItems(
        _ items: [EnsembleMediaSummary],
        preferences: EnsembleMergingPreferences = .default
    ) -> [EnsembleMediaSummary] {
        WatchMediaGroup.grouped(items, preferences: preferences).map(\.primaryItem)
    }

    nonisolated static func playbackStatusMessage(for status: EnsemblePlaybackStatus) -> String {
        switch status {
        case .idle:
            return "Ready"
        case .loading:
            return "Preparing stream"
        case .playing:
            return "Playing on Apple Watch"
        case .paused:
            return "Paused on Apple Watch"
        case .failed:
            return "Playback failed."
        }
    }

    nonisolated static func catalogNeedsRefresh(
        _ snapshot: EnsemblePlexCatalogSnapshot,
        now: Date = Date()
    ) -> Bool {
        now.timeIntervalSince(snapshot.fetchedAt) >= 10 * 60
    }

    nonisolated static func snapshotDuringRefresh(
        previous: EnsemblePlexCatalogSnapshot?,
        selected: EnsemblePlexCatalogSnapshot
    ) -> EnsemblePlexCatalogSnapshot {
        guard !hasBrowseContent(selected), let previous, hasBrowseContent(previous) else { return selected }
        return previous
    }

    nonisolated static func hasBrowseContent(_ snapshot: EnsemblePlexCatalogSnapshot) -> Bool {
        !snapshot.pins.isEmpty
            || !snapshot.albums.isEmpty
            || !snapshot.artists.isEmpty
            || !snapshot.playlists.isEmpty
            || !snapshot.recentlyAdded.isEmpty
            || !snapshot.tracks.isEmpty
            || !snapshot.genres.isEmpty
    }

    nonisolated static func containsPinnedItem(
        _ items: [EnsembleMediaSummary],
        pinnedItemIDs: Set<String>
    ) -> Bool {
        !items.isEmpty && items.allSatisfy {
            pinnedItemIDs.contains(pinIdentity(id: $0.id, sourceKey: $0.sourceKey))
        }
    }

    private nonisolated static func pinIdentity(id: String, sourceKey: String) -> String {
        "\(sourceKey)||\(id)"
    }

    private func pruneMediaToSelectedLibraries() {
        let selectedSourceKeys = Set(libraries.flatMap { [$0.sourceKey, $0.server.sourceKey] })
        let selectedTracks = detailTracks.filter { selectedSourceKeys.contains($0.sourceKey) }
        if selectedTracks != detailTracks {
            detailTracks = selectedTracks
        }

        applyHiddenMediaFilter()
    }

    private func cachedTracks(for item: EnsembleMediaSummary) -> [EnsembleTrack] {
        let tracks = (allCatalogSnapshot ?? catalogSnapshot)?.tracks ?? []
        return tracks.filter { track in
            guard track.sourceKey == item.sourceKey else { return false }
            switch item.kind {
            case .album: return track.albumID == item.id
            case .artist: return track.artistID == item.id
            case .track: return track.id == item.id
            case .playlist: return false
            }
        }
        .filter { !isHidden($0) }
    }

    private func applyStoredLibraryFlags(to servers: [EnsemblePlexServer]) async -> [EnsemblePlexServer] {
        let remoteEntries = await cloudPreferences.selectedLibraryFlagEntries()
        let localEntries = catalogStore.loadLibraryFlagEntries().mapValues { entry in
            guard entry.updatedAt == nil, remoteEntries[entry.key] == nil else { return entry }
            return EnsembleLibraryFlagEntry(
                key: entry.key,
                isEnabled: entry.isEnabled,
                updatedAt: Date().timeIntervalSince1970
            )
        }
        let mergedEntries = EnsembleLibraryFlagPolicy.merged(
            local: localEntries,
            remote: remoteEntries
        )
        if mergedEntries != catalogStore.loadLibraryFlagEntries() {
            catalogStore.saveLibraryFlagEntries(mergedEntries)
        }
        if mergedEntries != remoteEntries {
            await cloudPreferences.saveSelectedLibraryFlagEntries(mergedEntries)
        }
        return applyLibraryFlags(mergedEntries.mapValues(\.isEnabled), to: servers)
    }

    private func applyLibraryFlags(_ flags: [String: Bool], to servers: [EnsemblePlexServer]) -> [EnsemblePlexServer] {
        guard !flags.isEmpty else { return servers }

        return servers.map { server in
            let libraries = server.libraries.map { library -> EnsembleLibraryReference in
                let key = WatchSourceLibraryRow.flagKey(
                    accountId: server.account.accountId,
                    serverId: server.id,
                    libraryKey: library.key
                )
                guard let enabled = flags[key] else { return library }
                return EnsembleLibraryReference(
                    id: library.id,
                    key: library.key,
                    title: library.title,
                    isEnabled: enabled
                )
            }
            return EnsemblePlexServer(
                account: server.account,
                id: server.id,
                name: server.name,
                token: server.token,
                url: server.url,
                connections: server.connections,
                libraries: libraries
            )
        }
    }

    private static func buildSourceAccounts(from servers: [EnsemblePlexServer]) -> [WatchSourceAccountSection] {
        let grouped = Dictionary(grouping: servers, by: { $0.account.accountId })
        return grouped.keys.sorted().compactMap { accountId in
            guard let accountServers = grouped[accountId],
                  let account = accountServers.first?.account else {
                return nil
            }

            let serverSections = accountServers
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map { server in
                    WatchSourceServerSection(
                        id: "\(account.accountId):\(server.id)",
                        title: server.name,
                        libraries: server.libraries
                            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                            .map { library in
                                WatchSourceLibraryRow(
                                    accountId: account.accountId,
                                    serverId: server.id,
                                    libraryKey: library.key,
                                    title: library.title,
                                    isEnabled: library.isEnabled
                                )
                            }
                    )
                }

            return WatchSourceAccountSection(
                id: account.accountId,
                title: account.displayName,
                servers: serverSections
            )
        }
    }

    private nonisolated static func catalogSourceKeys(_ snapshot: EnsemblePlexCatalogSnapshot?) -> Set<String> {
        guard let snapshot else { return [] }
        return Set((snapshot.pins + snapshot.albums + snapshot.artists + snapshot.playlists + snapshot.recentlyAdded).map(\.sourceKey)
            + snapshot.tracks.map(\.sourceKey) + snapshot.genres.map(\.sourceKey))
    }

    nonisolated static func cachedVisibleSnapshot(
        _ snapshot: EnsemblePlexCatalogSnapshot, flags: [String: Bool]
    ) -> EnsemblePlexCatalogSnapshot {
        let knownKeys = catalogSourceKeys(snapshot).union(flags.keys.map { "plex:" + $0 })
        func isEnabled(_ key: String) -> Bool {
            let parts = key.split(separator: ":")
            guard parts.count == 3 || parts.count == 4, parts.first == "plex" else { return false }
            if parts.count == 4 { return flags[parts.dropFirst().joined(separator: ":")] != false }
            let children = knownKeys.filter { $0.hasPrefix(key + ":") }
            return children.isEmpty || children.contains { flags[String($0.dropFirst(5))] != false }
        }
        let enabledKeys = Set(knownKeys.filter(isEnabled))
        return EnsemblePlexCatalogSnapshot(
            fetchedAt: snapshot.fetchedAt, libraries: snapshot.libraries,
            pins: snapshot.pins.filter { enabledKeys.contains($0.sourceKey) },
            albums: snapshot.albums.filter { enabledKeys.contains($0.sourceKey) },
            artists: snapshot.artists.filter { enabledKeys.contains($0.sourceKey) },
            playlists: snapshot.playlists.filter { enabledKeys.contains($0.sourceKey) },
            recentlyAdded: snapshot.recentlyAdded.filter { enabledKeys.contains($0.sourceKey) },
            tracks: snapshot.tracks.filter { enabledKeys.contains($0.sourceKey) },
            genres: snapshot.genres.filter { enabledKeys.contains($0.sourceKey) }
        )
    }

    nonisolated static func filteredSnapshot(
        _ snapshot: EnsemblePlexCatalogSnapshot,
        for libraries: [EnsemblePlexLibrary]
    ) -> EnsemblePlexCatalogSnapshot {
        let selectedSourceKeys = Set(libraries.flatMap { [$0.sourceKey, $0.server.sourceKey] })
        let libraryRefs = libraries.map {
            EnsembleLibraryReference(id: $0.id, key: $0.key, title: $0.title, isEnabled: true)
        }

        guard !selectedSourceKeys.isEmpty else {
            return EnsemblePlexCatalogSnapshot(
                fetchedAt: snapshot.fetchedAt,
                libraries: [],
                pins: [],
                albums: [],
                artists: [],
                playlists: [],
                recentlyAdded: [],
                tracks: [],
                genres: []
            )
        }

        var playlistServerKeys: [String: String] = [:]
        for library in libraries {
            playlistServerKeys[library.sourceKey] = library.server.sourceKey
            playlistServerKeys[library.server.sourceKey] = library.server.sourceKey
        }
        var seenPlaylists = Set<String>()
        let playlists = snapshot.playlists.compactMap { playlist -> EnsembleMediaSummary? in
            guard let serverKey = playlistServerKeys[playlist.sourceKey],
                  seenPlaylists.insert("\(serverKey)||\(playlist.id)").inserted else {
                return nil
            }
            guard playlist.sourceKey != serverKey else { return playlist }
            return EnsembleMediaSummary(
                id: playlist.id,
                kind: playlist.kind,
                title: playlist.title,
                subtitle: playlist.subtitle,
                artworkPath: playlist.artworkPath,
                sourceKey: serverKey,
                isSmart: playlist.isSmart
            )
        }

        return EnsemblePlexCatalogSnapshot(
            fetchedAt: snapshot.fetchedAt,
            libraries: libraryRefs,
            pins: snapshot.pins.filter { selectedSourceKeys.contains($0.sourceKey) },
            albums: snapshot.albums.filter { selectedSourceKeys.contains($0.sourceKey) },
            artists: snapshot.artists.filter { selectedSourceKeys.contains($0.sourceKey) },
            playlists: playlists,
            recentlyAdded: snapshot.recentlyAdded.filter { selectedSourceKeys.contains($0.sourceKey) },
            tracks: snapshot.tracks.filter { selectedSourceKeys.contains($0.sourceKey) },
            genres: snapshot.genres.filter { selectedSourceKeys.contains($0.sourceKey) }
        )
    }
}

public extension TimeInterval {
    var ensembleWatchClockText: String {
        let totalSeconds = max(0, Int(self))
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }
}

private extension WatchPinnedReference {
    init?(item: EnsembleMediaSummary) {
        guard let type = Self.pinType(for: item.kind) else { return nil }
        self.init(
            id: item.id,
            sourceCompositeKey: item.sourceKey,
            type: type,
            title: item.title
        )
    }

    static func pinType(for kind: EnsembleMediaKind) -> String? {
        switch kind {
        case .album:
            return "album"
        case .artist:
            return "artist"
        case .playlist:
            return "playlist"
        case .track:
            return nil
        }
    }

    func matches(_ item: EnsembleMediaSummary) -> Bool {
        id == item.id && sourceCompositeKey == item.sourceKey
    }
}
