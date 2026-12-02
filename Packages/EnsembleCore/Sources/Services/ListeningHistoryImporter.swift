import EnsemblePersistence
import Foundation

/// Reads a source's own play history into the listening log, a page at a time. Imports never
/// delete: a failed, partial or empty read leaves the stored rows and the cursor alone, and the
/// cursor moves only over pages that were stored.
public actor ListeningHistoryImporter {
    /// Syncs can follow each other closely; one history read per source in this span is enough.
    static let minimumInterval: TimeInterval = 300

    private let pageSize: Int
    private let history: ListeningHistoryRepositoryProtocol
    private let cursors: SyncCursorRepositoryProtocol
    private let defaults: UserDefaults
    private let sync: ListeningSyncService?
    private let now: () -> Date
    private var running: Set<String> = []
    private var refreshedThisLaunch: Set<String> = []
    private var lastStart: [String: Date] = [:]

    public init(
        history: ListeningHistoryRepositoryProtocol,
        cursors: SyncCursorRepositoryProtocol,
        defaults: UserDefaults = .standard,
        sync: ListeningSyncService? = nil,
        pageSize: Int = 200,
        now: @escaping () -> Date = Date.init
    ) {
        self.pageSize = pageSize
        self.history = history
        self.cursors = cursors
        self.defaults = defaults
        self.sync = sync
        self.now = now
    }

    /// Carries the library's current names into the source's plays after its library synced, for tracks
    /// that are still there. Only existing rows change; a source that read nothing changes nothing. Rows
    /// this device uploads to iCloud are queued again.
    func refreshNames(source: MusicSourceIdentifier, libraryChanged: Bool) async {
        // The scan reads the whole source's log, so it runs when the library changed, and once per launch.
        guard SettingsManager.isListeningHistoryEnabled(in: defaults),
              libraryChanged || !refreshedThisLaunch.contains(source.compositeKey) else { return }
        let clearedAt = SettingsManager.listeningHistoryClearedAt(in: defaults)
        do {
            let refresh = try await history.refreshNamesFromLibrary(
                sourceCompositeKey: source.compositeKey, ownDeviceID: sync?.deviceID,
                calendar: sync?.calendar ?? ListeningDay.utc,
                // Apple Music's library API does not say who the album artist is, so its plays keep theirs.
                refreshesArtist: source.type != .appleMusic
            )
            // A partial refresh is not counted as the launch's scan, so the next sync tries again.
            if refresh.completed {
                refreshedThisLaunch.insert(source.compositeKey)
            } else {
                EnsembleLogger.error("Listening history names were only partly refreshed")
            }
            // A Clear since the refresh began leaves its days to the Clear; a stale mark is dropped.
            if !refresh.ownDays.isEmpty, SettingsManager.listeningHistoryClearedAt(in: defaults) == clearedAt {
                await sync?.reupload(days: refresh.ownDays)
            }
            if refresh.changed > 0 {
                EnsembleLogger.info("Listening history names refreshed for \(refresh.changed) plays of a \(source.type.rawValue) source")
            }
        } catch {
            EnsembleLogger.error("Listening history names were not refreshed: \(error.localizedDescription)")
        }
    }

    /// Returns how many listens were added.
    @discardableResult
    func importHistory(source: MusicSourceIdentifier, provider: MusicSourceConnector) async -> Int {
        let sourceKey = source.compositeKey
        guard let provider = provider as? MusicSourceListeningHistoryProviding,
              SettingsManager.isListeningHistoryEnabled(in: defaults),
              !running.contains(sourceKey),
              lastStart[sourceKey].map({ now().timeIntervalSince($0) >= Self.minimumInterval }) ?? true else {
            return 0
        }
        running.insert(sourceKey)
        lastStart[sourceKey] = now()
        defer { running.remove(sourceKey) }

        // Once per run; a refused or failed read means plays import without device information.
        var devices: [String: ListeningDevice] = [:]
        if let named = provider as? MusicSourceListeningDevicesProviding {
            do {
                devices = try await named.fetchListeningDevices()
            } catch {
                EnsembleLogger.debug("Listening history device names unavailable: \(error.localizedDescription)")
            }
        }

        var added = 0
        do {
            let stored = try await cursors.fetchCursor(scopeKey: sourceKey, scopeType: .listeningHistory)
            // Plays at or before the last Clear never come back, so nothing older is even asked for.
            let clearedAt = SettingsManager.listeningHistoryClearedAt(in: defaults)
            var since = [stored?.lastIncrementalSyncAt, clearedAt].compactMap { $0 }.max()
            var account = stored?.scopeValue
            var offset = 0
            while true {
                try Task.checkCancellation()
                let page = try await provider.fetchListeningHistory(
                    since: since, offset: offset, limit: pageSize, expectedAccount: account
                )
                // The switch may have been turned off while the page was on its way.
                guard SettingsManager.isListeningHistoryEnabled(in: defaults) else { break }

                if let pageAccount = page.account, let account, pageAccount != account {
                    throw ImportError.otherAccount
                }
                if let pageAccount = page.account, pageAccount != account {
                    try await cursors.recordScopeValue(scopeKey: sourceKey, scopeType: .listeningHistory, value: pageAccount)
                    account = pageAccount
                }
                // The read is inclusive of `since`, so the boundary second's earlier rows are dropped here.
                let cutoff = SettingsManager.listeningHistoryClearedAt(in: defaults)
                let kept = page.entries.filter { entry in cutoff.map { entry.playedAt > $0 } ?? true }
                // The store checks the cutoff again when it writes, so a Clear that lands meanwhile wins.
                let defaults = self.defaults
                added += try await history.importListens(
                    kept.map { Self.record(for: $0, sourceKey: sourceKey, devices: devices) },
                    clearedAt: { SettingsManager.listeningHistoryClearedAt(in: defaults) }
                )
                guard let coveredThrough = page.coveredThrough, let coveredFrom = page.coveredFrom else {
                    // More results with nothing in this page is a failed read, not an end.
                    if page.nextOffset != nil { throw ImportError.emptyPageWithMoreResults }
                    break
                }
                try await cursors.recordIncrementalSync(scopeKey: sourceKey, scopeType: .listeningHistory, at: coveredThrough)
                guard let nextOffset = page.nextOffset else { break }
                // Ask by time, not by position: the list changes between reads and ties share a
                // second. Only a page that is one second wide continues by offset within it.
                if coveredFrom == coveredThrough {
                    offset = nextOffset
                } else {
                    since = coveredThrough
                    offset = 0
                }
            }
        } catch {
            EnsembleLogger.error("Listening history import stopped for a \(source.type.rawValue) source: \(error.localizedDescription)")
        }
        if added > 0 { EnsembleLogger.info("Listening history imported \(added) plays for a \(source.type.rawValue) source") }
        return added
    }

    private enum ImportError: LocalizedError {
        case emptyPageWithMoreResults
        case otherAccount
        var errorDescription: String? {
            switch self {
            case .emptyPageWithMoreResults: "The source reported more history but returned an empty page"
            case .otherAccount: "The history belongs to a different account than earlier pages"
            }
        }
    }

    /// An imported play carries no seconds heard, so it counts as a completed play of the track.
    private static func record(
        for entry: ListeningHistoryEntry,
        sourceKey: String,
        devices: [String: ListeningDevice]
    ) -> ListenRecord {
        let device = entry.deviceID.flatMap { devices[$0] }
        return ListenRecord(
            id: entry.id,
            sourceCompositeKey: sourceKey,
            trackKey: entry.trackKey ?? "unmatched:\(entry.id)",
            title: entry.title,
            artistName: entry.artistName,
            albumName: entry.albumName,
            startedAt: entry.playedAt,
            completed: true,
            deviceName: device?.name,
            devicePlatform: device?.platform,
            origin: entry.origin
        )
    }
}
