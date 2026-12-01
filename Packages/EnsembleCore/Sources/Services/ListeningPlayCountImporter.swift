import EnsemblePersistence
import Foundation

/// Turns a source's running play counts into listens, for sources that keep no play history (Apple
/// Music). A song whose count rose since the previous library pass gets one listen per added play,
/// less the plays Ensemble recorded itself in that span, dated at the song's last-played date.
///
/// The stored track row is the baseline: it holds the previous count until `LibraryWriter` applies the
/// pass, so changes are read before the apply. The span's start is the source's `.listeningHistory`
/// cursor, which `commitBaseline` moves only after the apply. A source with no cursor yet is only
/// baselined: counts that predate the feature are never turned into plays, and neither are songs first
/// seen later. A lower count, a song the pass did not read, or a switch turned off writes nothing.
public actor ListeningPlayCountImporter {
    private static let chunkSize = 500

    private let history: ListeningHistoryRepositoryProtocol
    private let library: LibraryRepositoryProtocol
    private let cursors: SyncCursorRepositoryProtocol
    private let defaults: UserDefaults

    public init(
        history: ListeningHistoryRepositoryProtocol,
        library: LibraryRepositoryProtocol,
        cursors: SyncCursorRepositoryProtocol,
        defaults: UserDefaults = .standard
    ) {
        self.history = history
        self.library = library
        self.cursors = cursors
        self.defaults = defaults
    }

    /// Writes the listens for the counts `batch` carries, before the batch is applied. Returns the date
    /// to pass to `commitBaseline` once it was applied, or nil when the batch carried no counts.
    func recordChanges(
        in batch: LibraryBatch,
        source: MusicSourceIdentifier,
        provider: MusicSourceConnector
    ) async -> Date? {
        guard provider is MusicSourcePlayCountReporting else { return nil }
        let observations = batch.playCountObservations
        guard !observations.isEmpty else { return nil }
        let sourceKey = source.compositeKey
        do {
            guard let since = try await cursors.fetchCursor(scopeKey: sourceKey, scopeType: .listeningHistory)?
                .lastIncrementalSyncAt else {
                EnsembleLogger.info("Play counts of a \(source.type.rawValue) source baselined without listens")
                return batch.queryStartedAt
            }
            guard SettingsManager.isListeningHistoryEnabled(in: defaults) else { return batch.queryStartedAt }

            var added = 0
            for start in stride(from: 0, to: observations.count, by: Self.chunkSize) {
                try Task.checkCancellation()
                let chunk = observations[start..<min(start + Self.chunkSize, observations.count)]
                let stored = try await library.fetchTrackSyncMetadata(forSource: sourceKey, ratingKeys: Set(chunk.map(\.trackKey)))
                let risen = chunk.filter { observation in
                    stored[observation.trackKey].map { observation.playCount > $0.playCount } ?? false
                }
                guard !risen.isEmpty else { continue }
                let ensemblePlays = try await history.completedEnsembleListenCounts(
                    sourceCompositeKey: sourceKey, trackKeys: Set(risen.map(\.trackKey)), since: since
                )
                let clearedAt = SettingsManager.listeningHistoryClearedAt(in: defaults)
                // One id per play and span, so a pass repeated over the same baseline adds nothing.
                let spanID = Int(since.timeIntervalSince1970)
                var records: [ListenRecord] = []
                for observation in risen {
                    guard let track = stored[observation.trackKey] else { continue }
                    let outside = observation.playCount - track.playCount - (ensemblePlays[observation.trackKey] ?? 0)
                    let playedAt = observation.lastPlayedAt ?? batch.queryStartedAt
                    guard outside > 0, clearedAt.map({ playedAt > $0 }) ?? true else { continue }
                    records += (0..<outside).map { index in
                        ListenRecord(
                            id: "appleCount:\(sourceKey):\(observation.trackKey):\(spanID):\(index)",
                            sourceCompositeKey: sourceKey,
                            trackKey: observation.trackKey,
                            title: track.title,
                            artistName: track.artistName,
                            albumName: track.albumName,
                            startedAt: playedAt,
                            completed: true,
                            origin: .appleCountDelta
                        )
                    }
                }
                // The switch may have been turned off while the chunk was being read.
                guard SettingsManager.isListeningHistoryEnabled(in: defaults) else { break }
                added += try await history.importListens(records)
            }
            if added > 0 { EnsembleLogger.info("Apple count changes added \(added) plays for a \(source.type.rawValue) source") }
        } catch {
            // The counts are about to be overwritten, so these plays are lost; nothing is guessed later.
            EnsembleLogger.error("Play count changes of a \(source.type.rawValue) source were not recorded: \(error.localizedDescription)")
        }
        return batch.queryStartedAt
    }

    /// Moves the baseline once the pass that carried these counts was applied.
    func commitBaseline(for source: MusicSourceIdentifier, at date: Date) async {
        do {
            try await cursors.recordIncrementalSync(scopeKey: source.compositeKey, scopeType: .listeningHistory, at: date)
        } catch {
            EnsembleLogger.error("Play count baseline of a \(source.type.rawValue) source was not stored: \(error.localizedDescription)")
        }
    }
}
