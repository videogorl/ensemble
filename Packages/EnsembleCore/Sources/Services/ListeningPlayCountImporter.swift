import EnsemblePersistence
import Foundation

/// Turns a source's running play counts into listens, for sources that keep no play history (Apple
/// Music). A song whose count rose since the pass that last observed it gets one listen per added
/// play, less the plays Ensemble recorded itself since then, dated at the song's last-played date.
///
/// The importer keeps its own baseline per song: the count it last observed and when. A song with no
/// baseline (the first pass for the source, a song added later, one whose first real count only now
/// arrived) is only baselined, so counts that predate the feature never become plays. A baseline moves
/// only for songs a pass actually read, and only after that song's rows are stored, so a failed
/// import is retried from the same baseline and ids. Nothing is imported for a window that spans a
/// Clear or a period with the switch off: the song is re-baselined. A lower count re-baselines too.
public actor ListeningPlayCountImporter {
    private static let chunkSize = 500

    private struct Baseline: Codable, Equatable {
        var count: Int
        var observedAt: Date
    }

    private let history: ListeningHistoryRepositoryProtocol
    private let directory: URL
    private let defaults: UserDefaults

    public init(history: ListeningHistoryRepositoryProtocol, directory: URL, defaults: UserDefaults = .standard) {
        self.history = history
        self.directory = directory
        self.defaults = defaults
    }

    /// Writes the listens for the counts `batch` carries and moves the baselines of the songs it read.
    func recordChanges(in batch: LibraryBatch, source: MusicSourceIdentifier, provider: MusicSourceConnector) async {
        guard provider is MusicSourcePlayCountReporting else { return }
        let observations = batch.playCountObservations
        guard !observations.isEmpty else { return }
        let sourceKey = source.compositeKey
        let now = batch.queryStartedAt
        let enabled = SettingsManager.isListeningHistoryEnabled(in: defaults)
        // A window that contains one of these moments mixes plays that may and may not be recorded.
        let blockedUntil = [
            SettingsManager.listeningHistoryClearedAt(in: defaults),
            SettingsManager.listeningHistoryDisabledAt(in: defaults)
        ].compactMap { $0 }.max() ?? .distantPast

        var baselines = load(sourceKey)
        defer { save(baselines, sourceKey) }
        var added = 0
        do {
            for start in stride(from: 0, to: observations.count, by: Self.chunkSize) {
                try Task.checkCancellation()
                let chunk = Array(observations[start..<min(start + Self.chunkSize, observations.count)])
                var updates: [String: Baseline] = [:]
                var risen: [(observation: PlayCountObservation, since: Date, added: Int)] = []
                for observation in chunk {
                    updates[observation.trackKey] = Baseline(count: observation.playCount, observedAt: now)
                    guard enabled, let old = baselines[observation.trackKey],
                          observation.playCount > old.count, old.observedAt >= blockedUntil else { continue }
                    risen.append((observation, old.observedAt, observation.playCount - old.count))
                }
                var records: [ListenRecord] = []
                // Songs share a window start in practice, so this is one read per chunk.
                for (since, group) in Dictionary(grouping: risen, by: \.since) {
                    let ensemblePlays = try await history.completedEnsembleListenCounts(
                        sourceCompositeKey: sourceKey, trackKeys: Set(group.map(\.observation.trackKey)), since: since
                    )
                    for item in group {
                        let outside = item.added - (ensemblePlays[item.observation.trackKey] ?? 0)
                        guard outside > 0 else { continue }
                        records += (0..<outside).map { index in
                            Self.record(item.observation, sourceKey: sourceKey, since: since, index: index, fallback: now)
                        }
                    }
                }
                added += try await history.importListens(records)
                baselines.merge(updates) { _, new in new }
            }
        } catch {
            // Songs from the failed chunk on keep their baseline, so the next pass retries them.
            EnsembleLogger.error("Play count changes of a \(source.type.rawValue) source stopped: \(error.localizedDescription)")
        }
        if added > 0 { EnsembleLogger.info("Apple count changes added \(added) plays for a \(source.type.rawValue) source") }
    }

    /// One id per play and window, so a retried window adds nothing twice.
    private static func record(
        _ observation: PlayCountObservation, sourceKey: String, since: Date, index: Int, fallback: Date
    ) -> ListenRecord {
        ListenRecord(
            id: "appleCount:\(sourceKey):\(observation.trackKey):\(Int(since.timeIntervalSince1970)):\(index)",
            sourceCompositeKey: sourceKey,
            trackKey: observation.trackKey,
            title: observation.title,
            artistName: observation.artistName,
            albumName: observation.albumName,
            startedAt: observation.lastPlayedAt ?? fallback,
            completed: true,
            origin: .appleCountDelta
        )
    }

    // MARK: - Baseline file

    private func fileURL(_ sourceKey: String) -> URL {
        let name = sourceKey.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return directory.appendingPathComponent("\(name).json")
    }

    private func load(_ sourceKey: String) -> [String: Baseline] {
        guard let data = try? Data(contentsOf: fileURL(sourceKey)) else { return [:] }
        return (try? JSONDecoder().decode([String: Baseline].self, from: data)) ?? [:]
    }

    private func save(_ baselines: [String: Baseline], _ sourceKey: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(baselines).write(to: fileURL(sourceKey), options: .atomic)
        } catch {
            EnsembleLogger.error("Play count baselines were not stored: \(error.localizedDescription)")
        }
    }
}
