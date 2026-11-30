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

    /// Shuffles `items`: with Smart Shuffle on, into a chain of songs that go together, starting from `lead`,
    /// with the disliked songs left out.
    /// `learned` is what a refinement has found for these songs, by `playbackIdentity`.
    func shuffle(_ items: inout [QueueItem], after lead: QueueItem? = nil, learned: SmartShuffleLearned = .init()) {
        guard isSmartShuffleEnabled else {
            items.shuffle()
            return
        }
        items = SmartShuffle.kept(items) { Self.feedbackFlags(for: $0.track.rating).isDisliked }
        let profiles = smartMixAnalysisService.profiles.all()
        func song(_ item: QueueItem) -> SmartShuffle.Song {
            let track = item.track
            let identity = track.playbackIdentity
            return SmartShuffle.Song(
                id: identity,
                album: track.albumName.map { "\(track.albumArtistName ?? "")|\($0)".lowercased() },
                artist: (track.artistName ?? track.albumArtistName)?.lowercased(),
                genres: Set(track.genres),
                profile: profiles[identity] ?? learned.profiles[identity] ?? SmartShuffleProfile(),
                neighbours: learned.neighbours[identity] ?? [:]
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
        // With the song the chain starts from, which may have neighbours among them.
        let tracks = queue[(range.lowerBound - 1) ..< range.upperBound].map(\.track)
        let twins = await smartShuffleTwins?(tracks) ?? [:]
        guard !Task.isCancelled else { return }

        // A song with no tempo or key of its own takes its best copy's.
        var learned = SmartShuffleLearned()
        let profiles = smartMixAnalysisService.profiles.all()
        for (identity, copies) in twins where profiles[identity] == nil {
            learned.profiles[identity] = copies.lazy
                .compactMap { profiles[sourceScopedIdentity(ratingKey: $0.trackId, sourceCompositeKey: $0.sourceKey)] }
                .first
        }

        // Each song is looked up on its own source, or on its best copy's when its own offers nothing. A source
        // names neighbours by its own track ids, which are mapped back to the queued songs and their copies.
        var providers: [String: MusicSourceSimilarityProviding?] = [:]
        func provider(_ sourceKey: String) -> MusicSourceSimilarityProviding? {
            if let known = providers[sourceKey] { return known }
            let provider = syncCoordinator.makeSimilarityProvider(for: sourceKey)
            providers[sourceKey] = .some(provider)
            return provider
        }
        var lookups: [String: [(trackId: String, song: String)]] = [:]
        var queued: [String: [String: [String]]] = [:]
        for track in tracks {
            let identity = track.playbackIdentity
            var copies = twins[identity] ?? []
            if let sourceKey = track.sourceCompositeKey {
                copies.insert(.init(sourceKey: sourceKey, trackId: track.id, identity: ""), at: 0)
            }
            for copy in copies { queued[copy.sourceKey, default: [:]][copy.trackId, default: []].append(identity) }
            if let copy = copies.first(where: { provider($0.sourceKey) != nil }) {
                lookups[copy.sourceKey, default: []].append((copy.trackId, identity))
            }
        }

        if !lookups.isEmpty { isSmartShuffleRefining = true }
        if !learned.profiles.isEmpty, await !applySmartShuffleRefinement(learned) { return }

        for (sourceKey, lookups) in lookups {
            guard let provider = provider(sourceKey), let queued = queued[sourceKey] else { continue }
            func keep(_ nearest: [String: Double], for song: String) {
                var found: [String: Double] = [:]
                for (trackId, distance) in nearest {
                    for other in queued[trackId] ?? [] where other != song { found[other] = distance }
                }
                if !found.isEmpty { learned.neighbours[song] = found }
            }

            let saved = await smartShuffleNeighbourStore.neighbours(of: lookups.map(\.trackId), sourceKey: sourceKey)
            var missing: [(trackId: String, song: String)] = []
            for lookup in lookups {
                if let nearest = saved[lookup.trackId] { keep(nearest, for: lookup.song) } else { missing.append(lookup) }
            }
            if !saved.isEmpty, await !applySmartShuffleRefinement(learned) { return }

            let isOffline = !networkMonitor.networkState.isConnected || syncCoordinator.isOffline
            guard !missing.isEmpty, !isOffline, isPlexStreamingAllowedOnCurrentNetwork() else {
                EnsembleLogger.playback("SMART_SHUFFLE: neighbours fetched=0 saved=\(saved.count) waiting=\(missing.count)")
                continue
            }
            var fetched = 0
            var failed = 0
            await withTaskGroup(of: (trackId: String, song: String, nearest: [String: Double]?).self) { group in
                var pending = missing.makeIterator()
                func addNext() {
                    guard let lookup = pending.next() else { return }
                    group.addTask {
                        let nearest = try? await provider.nearestTracks(
                            toTrackId: lookup.trackId,
                            limit: Self.smartShuffleNeighbourLimit
                        )
                        return (lookup.trackId, lookup.song, nearest)
                    }
                }
                for _ in 0 ..< 4 { addNext() }
                for await result in group {
                    guard !Task.isCancelled else { break }
                    if let nearest = result.nearest {
                        await smartShuffleNeighbourStore.record(nearest, for: result.trackId, sourceKey: sourceKey)
                        keep(nearest, for: result.song)
                        fetched += 1
                        if fetched.isMultiple(of: Self.smartShuffleRefinementBatch) {
                            guard await applySmartShuffleRefinement(learned) else { break }
                        }
                    } else {
                        failed += 1
                    }
                    addNext()
                }
                group.cancelAll()
            }
            await smartShuffleNeighbourStore.save()
            EnsembleLogger.playback(
                "SMART_SHUFFLE: neighbours fetched=\(fetched) failed=\(failed) saved=\(saved.count) borrowed=\(learned.profiles.count)"
            )
            guard !Task.isCancelled else { return }
            if fetched > 0, await !applySmartShuffleRefinement(learned) { return }
        }
    }

    /// Re-chains the unplayed queue with what is known now. False when the refinement should stop.
    @MainActor
    private func applySmartShuffleRefinement(_ learned: SmartShuffleLearned) async -> Bool {
        // Reordering now would restart an Apple Music item or cut a SmartMix overlap; wait it out.
        while isQueueReorderDeferred {
            do { try await Task.sleep(for: .seconds(2)) } catch { return false }
        }
        guard !Task.isCancelled, isSmartShuffleEnabled, isShuffleEnabled,
              let range = smartShuffleRefinableRange else { return false }
        // Nothing learned about these songs yet: the order stands.
        guard !learned.neighbours.isEmpty || !learned.profiles.isEmpty else { return true }
        var items = Array(queue[range])
        shuffle(&items, after: queue[range.lowerBound - 1], learned: learned)
        queue.replaceSubrange(range, with: items)
        isApplyingSmartShuffleRefinement = true
        commitQueueMutation(refreshAutoplay: false)
        isApplyingSmartShuffleRefinement = false
        return true
    }
}

/// What a refinement has found for the queued songs, by `playbackIdentity`.
struct SmartShuffleLearned {
    /// The queued songs a source calls similar to each song, with its distance to each.
    var neighbours: [String: [String: Double]] = [:]
    /// Tempo and key borrowed from a copy on another source, for songs with none of their own.
    var profiles: [String: SmartShuffleProfile] = [:]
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
