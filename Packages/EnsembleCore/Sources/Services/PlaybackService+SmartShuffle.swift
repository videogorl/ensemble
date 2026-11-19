import Foundation

// Smart Shuffle: the order a shuffle takes, and the background pass that improves it with each source's own
// similar songs once playback has started.
extension PlaybackService {
    /// Similar songs asked of a source for each queued song.
    static let smartShuffleNeighbourLimit = 50
    /// The unplayed queue is re-chained each time this many more songs have their similar songs.
    static let smartShuffleRefinementBatch = 400

    /// Applies from the next shuffle; the queue as it stands keeps its order.
    public func setSmartShuffleEnabled(_ enabled: Bool) {
        guard isSmartShuffleEnabled != enabled else { return }
        isSmartShuffleEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: PlaybackPreferenceKey.smartShuffleEnabled)
        if !enabled { cancelSmartShuffleRefinement() }
        EnsembleLogger.playback("SMART_SHUFFLE: \(enabled ? "enabled" : "disabled")")
    }

    /// Shuffles `items`: with Smart Shuffle on, into a chain of songs that go together, starting from `lead`.
    func shuffle(
        _ items: inout [QueueItem],
        after lead: QueueItem? = nil,
        neighbours: [String: [String: Double]] = [:]
    ) {
        guard isSmartShuffleEnabled else {
            items.shuffle()
            return
        }
        let profiles = smartMixAnalysisService.profiles.all()
        func song(_ item: QueueItem) -> SmartShuffle.Song {
            let track = item.track
            let identity = track.playbackIdentity
            return SmartShuffle.Song(
                id: identity,
                album: track.albumName.map { "\(track.albumArtistName ?? "")|\($0)".lowercased() },
                artist: (track.artistName ?? track.albumArtistName)?.lowercased(),
                genres: Set(track.genres),
                profile: profiles[identity] ?? SmartShuffleProfile(),
                neighbours: neighbours[identity] ?? [:]
            )
        }
        var generator = SystemRandomNumberGenerator()
        items = SmartShuffle.order(items, after: lead.map(song), song: song, using: &generator)
    }

    func cancelSmartShuffleRefinement() {
        smartShuffleRefinement?.cancel()
        smartShuffleRefinement = nil
        isSmartShuffleRefining = false
    }

    /// Call after a shuffle has ordered the queue. Playback is not held up: the similar songs arrive in the
    /// background, from the saved copy first and then from each source where streaming is allowed.
    func refineSmartShuffle() {
        cancelSmartShuffleRefinement()
        guard isSmartShuffleEnabled, isShuffleEnabled else { return }
        smartShuffleRefinement = Task { @MainActor [weak self] in
            await self?.runSmartShuffleRefinement()
            guard !Task.isCancelled else { return }
            self?.isSmartShuffleRefining = false
        }
    }

    /// The queued songs a refinement may reorder: Continue Playing items after the next song, up to Autoplay.
    /// The current song and the one after it stay, so what is loaded or mixing is never changed.
    @MainActor
    private var smartShuffleRefinableRange: Range<Int>? {
        guard queue.indices.contains(currentQueueIndex) else { return nil }
        guard let start = queue.indices.dropFirst(currentQueueIndex + 2).first(where: { queue[$0].source == .continuePlaying })
        else { return nil }
        let end = queue.indices.dropFirst(start).first { queue[$0].source != .continuePlaying } ?? queue.count
        return end - start >= 2 ? start ..< end : nil
    }

    @MainActor
    private func runSmartShuffleRefinement() async {
        guard let range = smartShuffleRefinableRange else { return }
        // Songs by source, with the song the chain starts from, which may have neighbours among them.
        let tracks = queue[(range.lowerBound - 1) ..< range.upperBound].map(\.track)
        var sources: [String: [Track]] = [:]
        for track in tracks {
            guard let sourceKey = track.sourceCompositeKey else { continue }
            sources[sourceKey, default: []].append(track)
        }

        var neighbours: [String: [String: Double]] = [:]
        for (sourceKey, tracks) in sources {
            guard let provider = syncCoordinator.makeSimilarityProvider(for: sourceKey) else { continue }
            isSmartShuffleRefining = true
            // A source names its neighbours by its own track id; only those in this queue matter.
            let identities = Dictionary(tracks.map { ($0.id, $0.playbackIdentity) }) { first, _ in first }
            func keep(_ nearest: [String: Double], for track: Track) {
                let queued = nearest.reduce(into: [String: Double]()) { result, entry in
                    if let identity = identities[entry.key] { result[identity] = entry.value }
                }
                if !queued.isEmpty { neighbours[track.playbackIdentity] = queued }
            }

            let saved = await smartShuffleNeighbourStore.neighbours(of: Array(identities.keys), sourceKey: sourceKey)
            var missing: [Track] = []
            for track in tracks {
                if let nearest = saved[track.id] { keep(nearest, for: track) } else { missing.append(track) }
            }
            if !saved.isEmpty, await !applySmartShuffleRefinement(neighbours) { return }

            let isOffline = !networkMonitor.networkState.isConnected || syncCoordinator.isOffline
            guard !missing.isEmpty, !isOffline, isPlexStreamingAllowedOnCurrentNetwork() else { continue }
            var fetched = 0
            var failed = 0
            await withTaskGroup(of: (Track, [String: Double]?).self) { group in
                var pending = missing.makeIterator()
                func addNext() {
                    guard let track = pending.next() else { return }
                    group.addTask {
                        (track, try? await provider.nearestTracks(to: track, limit: Self.smartShuffleNeighbourLimit))
                    }
                }
                for _ in 0 ..< 4 { addNext() }
                for await (track, nearest) in group {
                    guard !Task.isCancelled else { break }
                    if let nearest {
                        await smartShuffleNeighbourStore.record(nearest, for: track.id, sourceKey: sourceKey)
                        keep(nearest, for: track)
                        fetched += 1
                        if fetched.isMultiple(of: Self.smartShuffleRefinementBatch) {
                            guard await applySmartShuffleRefinement(neighbours) else { break }
                        }
                    } else {
                        failed += 1
                    }
                    addNext()
                }
                group.cancelAll()
            }
            await smartShuffleNeighbourStore.save()
            EnsembleLogger.playback("SMART_SHUFFLE: neighbours fetched=\(fetched) failed=\(failed) saved=\(saved.count)")
            guard !Task.isCancelled else { return }
            if fetched > 0, await !applySmartShuffleRefinement(neighbours) { return }
        }
    }

    /// Re-chains the unplayed queue with what is known now. False when the refinement should stop.
    @MainActor
    private func applySmartShuffleRefinement(_ neighbours: [String: [String: Double]]) async -> Bool {
        // Reordering now would restart an Apple Music item or cut a SmartMix overlap; wait it out.
        while isQueueReorderDeferred {
            do { try await Task.sleep(for: .seconds(2)) } catch { return false }
        }
        guard !Task.isCancelled, isSmartShuffleEnabled, isShuffleEnabled,
              let range = smartShuffleRefinableRange else { return false }
        // Nothing learned about these songs yet: the order stands.
        guard !neighbours.isEmpty else { return true }
        var items = Array(queue[range])
        shuffle(&items, after: queue[range.lowerBound - 1], neighbours: neighbours)
        queue.replaceSubrange(range, with: items)
        isApplyingSmartShuffleRefinement = true
        commitQueueMutation(refreshAutoplay: false)
        isApplyingSmartShuffleRefinement = false
        return true
    }
}

/// The similar songs each source has reported, by source and track, in one file per source in Caches.
/// A source is read when first asked for and held until `save`, so a whole library's worth is in memory only
/// while a shuffle is being refined.
actor SmartShuffleNeighbourStore {
    /// Above this a source's file is started again rather than grown without bound.
    static let maximumTracksPerSource = 50_000

    private let directory: URL
    private var loaded: [String: [String: [String: Double]]] = [:]
    private var changed: Set<String> = []

    init(
        directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SmartShuffleNeighbours", isDirectory: true)
    ) {
        self.directory = directory
    }

    /// What is saved for each of `trackIds`; a track never asked about is absent, one with no neighbours is empty.
    func neighbours(of trackIds: [String], sourceKey: String) -> [String: [String: Double]] {
        let source = source(sourceKey)
        return trackIds.reduce(into: [:]) { result, id in result[id] = source[id] }
    }

    func record(_ neighbours: [String: Double], for trackId: String, sourceKey: String) {
        var source = source(sourceKey)
        if source.count >= Self.maximumTracksPerSource { source.removeAll() }
        source[trackId] = neighbours
        loaded[sourceKey] = source
        changed.insert(sourceKey)
    }

    /// Writes what changed and lets go of everything held.
    func save() {
        for sourceKey in changed {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: loaded[sourceKey] ?? [:])
                    .write(to: fileURL(sourceKey), options: .atomic)
            } catch {
                EnsembleLogger.debug("[SmartShuffle] Neighbours not saved: \(type(of: error)) \((error as NSError).code)")
            }
        }
        changed.removeAll()
        loaded.removeAll()
    }

    /// A missing or unreadable file reads as nothing saved.
    private func source(_ sourceKey: String) -> [String: [String: Double]] {
        if let source = loaded[sourceKey] { return source }
        let source = (try? Data(contentsOf: fileURL(sourceKey)))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: Double]] } ?? [:]
        loaded[sourceKey] = source
        return source
    }

    private func fileURL(_ sourceKey: String) -> URL {
        let name = sourceKey.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return directory.appendingPathComponent(name).appendingPathExtension("json")
    }
}
