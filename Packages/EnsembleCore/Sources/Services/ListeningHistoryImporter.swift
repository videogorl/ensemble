import EnsemblePersistence
import Foundation

/// Reads a source's own play history into the listening log, a page at a time. Imports never
/// delete: a failed, partial or empty read leaves the stored rows and the cursor alone, and the
/// cursor moves only over pages that were stored.
public actor ListeningHistoryImporter {
    static let pageSize = 200
    /// Syncs can follow each other closely; one history read per source in this span is enough.
    static let minimumInterval: TimeInterval = 300

    private let history: ListeningHistoryRepositoryProtocol
    private let cursors: SyncCursorRepositoryProtocol
    private let defaults: UserDefaults
    private let now: () -> Date
    private var running: Set<String> = []
    private var lastStart: [String: Date] = [:]

    public init(
        history: ListeningHistoryRepositoryProtocol,
        cursors: SyncCursorRepositoryProtocol,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.history = history
        self.cursors = cursors
        self.defaults = defaults
        self.now = now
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

        var added = 0
        do {
            let since = try await cursors.fetchCursor(scopeKey: sourceKey, scopeType: .listeningHistory)?
                .lastIncrementalSyncAt
            var offset = 0
            while SettingsManager.isListeningHistoryEnabled(in: defaults) {
                try Task.checkCancellation()
                let page = try await provider.fetchListeningHistory(since: since, offset: offset, limit: Self.pageSize)
                added += try await history.importListens(page.entries.map { Self.record(for: $0, sourceKey: sourceKey) })
                if let coveredThrough = page.coveredThrough {
                    try await cursors.recordIncrementalSync(
                        scopeKey: sourceKey,
                        scopeType: .listeningHistory,
                        at: coveredThrough
                    )
                }
                guard let nextOffset = page.nextOffset else { break }
                offset = nextOffset
            }
        } catch {
            EnsembleLogger.error("Listening history import stopped for \(sourceKey): \(error.localizedDescription)")
        }
        if added > 0 { EnsembleLogger.info("Listening history imported \(added) plays for \(sourceKey)") }
        return added
    }

    /// An imported play carries no seconds heard, so it counts as a completed play of the track.
    private static func record(for entry: ListeningHistoryEntry, sourceKey: String) -> ListenRecord {
        ListenRecord(
            id: entry.id,
            sourceCompositeKey: sourceKey,
            trackKey: entry.trackKey ?? "unmatched:\(entry.id)",
            title: entry.title,
            artistName: entry.artistName,
            albumName: entry.albumName,
            startedAt: entry.playedAt,
            completed: true,
            origin: entry.origin
        )
    }
}
