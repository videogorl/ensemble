import Foundation
import EnsembleDomain

struct PlaybackQueueDownloadRefreshResult: Equatable {
    let changedTrackIds: Set<String>
    let nonCurrentTrackIdsNeedingCacheEviction: Set<String>

    var changed: Bool {
        !changedTrackIds.isEmpty
    }
}

struct PlaybackQueueMoveResult: Equatable {
    let item: QueueItem
    let destinationIndex: Int
}


struct PlaybackFutureAutoplayPruneResult: Equatable {
    let queue: [QueueItem]
    let removedTrackIds: Set<String>
    let removedItemCount: Int
}

final class PlaybackQueueController {
    private let maxHistorySize: Int

    init(maxHistorySize: Int) {
        self.maxHistorySize = maxHistorySize
    }

    private static func normalizedHistoryItem(_ item: QueueItem) -> QueueItem {
        guard item.source == .autoplay || item.source == .upNext else { return item }
        var normalized = item
        normalized.source = .continuePlaying
        return normalized
    }

    func recordToHistory(_ item: QueueItem, playbackHistory: inout [QueueItem]) {
        EnsembleQueuePolicy.recordToHistory(
            item,
            history: &playbackHistory,
            maximumCount: maxHistorySize,
            identity: { $0.track.playbackIdentity },
            normalized: Self.normalizedHistoryItem
        )
    }

    func recordCurrentAndSkippedItems(
        before targetIndex: Int,
        queue: [QueueItem],
        currentQueueIndex: Int,
        playbackHistory: inout [QueueItem]
    ) {
        EnsembleQueuePolicy.recordCurrentAndSkippedItems(
            before: targetIndex,
            queue: queue,
            currentQueueIndex: currentQueueIndex,
            history: &playbackHistory,
            maximumCount: maxHistorySize,
            identity: { $0.track.playbackIdentity },
            normalized: Self.normalizedHistoryItem
        )
    }


    func restorePreviousHistoryItem(
        at historyIndex: Int,
        queue: inout [QueueItem],
        playbackHistory: inout [QueueItem],
        currentQueueIndex: Int
    ) -> Int? {
        guard playbackHistory.indices.contains(historyIndex) else { return nil }

        let historyItem = playbackHistory[historyIndex]
        let trackIdentity = historyItem.track.playbackIdentity
        if let existingIndex = queue.firstIndex(where: { $0.track.playbackIdentity == trackIdentity }) {
            playbackHistory.removeSubrange(historyIndex...)
            return existingIndex
        }

        playbackHistory.remove(at: historyIndex)
        let insertPosition = max(0, currentQueueIndex)
        queue.insert(historyItem, at: insertPosition)
        return insertPosition
    }

    func flattenAutoplayItemsBeforeIndex(
        _ index: Int,
        currentQueueIndex: Int,
        queue: inout [QueueItem]
    ) {
        EnsembleQueuePolicy.promoteAutoplayItemsBeforeInsertion(
            index,
            currentQueueIndex: currentQueueIndex,
            queue: &queue,
            source: { $0.source }
        ) { item in
            item.source = .continuePlaying
        }
    }

    func playNextInsertionIndex(in queue: [QueueItem], currentQueueIndex: Int) -> Int {
        EnsembleQueuePolicy.playNextInsertionIndex(
            in: queue,
            currentQueueIndex: currentQueueIndex,
            source: { $0.source }
        )
    }

    func enableShuffle(
        queue: inout [QueueItem],
        originalQueue: inout [QueueItem],
        currentQueueIndex: inout Int,
        playbackHistory: [QueueItem],
        shuffleCandidates: (inout [QueueItem]) -> Void = { $0.shuffle() }
    ) {
        originalQueue = queue
        let shuffled = EnsembleQueuePolicy.shuffledQueue(
            queue,
            currentQueueIndex: currentQueueIndex,
            history: playbackHistory,
            identity: { $0.track.playbackIdentity },
            source: { $0.source },
            shuffle: shuffleCandidates
        )
        queue = shuffled.items
        currentQueueIndex = shuffled.currentQueueIndex
    }

    func disableShuffle(
        queue: inout [QueueItem],
        originalQueue: [QueueItem],
        currentQueueIndex: inout Int
    ) {
        let currentItem = queue.indices.contains(currentQueueIndex) ? queue[currentQueueIndex] : nil
        queue = originalQueue
        guard let currentItem else { return }

        if let restoredIndex = EnsembleQueuePolicy.restoredIndex(
            in: queue,
            currentIdentity: currentItem.id,
            identity: { $0.id }
        ) {
            currentQueueIndex = restoredIndex
        } else {
            currentQueueIndex = currentItem.source == .autoplay ? queue.count : min(currentQueueIndex, queue.count)
            queue.insert(currentItem, at: currentQueueIndex)
        }
    }

    func insertUpNext(
        _ items: [QueueItem],
        queue: inout [QueueItem],
        originalQueue: inout [QueueItem],
        currentQueueIndex: Int,
        shuffleEnabled: Bool
    ) {
        let insertIndex = playNextInsertionIndex(
            in: queue,
            currentQueueIndex: currentQueueIndex
        )
        queue.insert(contentsOf: items, at: insertIndex)
        flattenAutoplayItemsBeforeIndex(
            insertIndex,
            currentQueueIndex: currentQueueIndex,
            queue: &queue
        )

        guard shuffleEnabled else { return }

        if queue.indices.contains(currentQueueIndex),
           let originalIndex = originalQueue.firstIndex(where: { $0.id == queue[currentQueueIndex].id }) {
            let originalInsertIndex = playNextInsertionIndex(
                in: originalQueue,
                currentQueueIndex: originalIndex
            )
            originalQueue.insert(contentsOf: items, at: originalInsertIndex)
        } else {
            originalQueue.append(contentsOf: items)
        }
    }

    func insertAtEndOfManualQueue(
        _ items: [QueueItem],
        queue: inout [QueueItem],
        originalQueue: inout [QueueItem],
        currentQueueIndex: Int,
        shuffleEnabled: Bool
    ) {
        let insertIndex = EnsembleQueuePolicy.firstFutureAutoplayIndex(
            in: queue,
            currentQueueIndex: currentQueueIndex,
            source: { $0.source }
        )
        queue.insert(contentsOf: items, at: insertIndex)
        flattenAutoplayItemsBeforeIndex(
            insertIndex,
            currentQueueIndex: currentQueueIndex,
            queue: &queue
        )

        guard shuffleEnabled else { return }

        let originalInsertIndex = originalQueue.firstIndex { $0.source == .autoplay }
            ?? originalQueue.count
        originalQueue.insert(contentsOf: items, at: originalInsertIndex)
    }

    @discardableResult
    func removeItem(
        at index: Int,
        queue: inout [QueueItem],
        originalQueue: inout [QueueItem],
        currentQueueIndex: inout Int,
        shuffleEnabled: Bool
    ) -> QueueItem? {
        guard queue.indices.contains(index), index != currentQueueIndex else { return nil }

        let item = queue.remove(at: index)
        if shuffleEnabled {
            originalQueue.removeAll { $0.id == item.id }
        }
        if index < currentQueueIndex {
            currentQueueIndex -= 1
        }
        return item
    }

    /// Clear Queue (G20): drops every item after the current one. The current
    /// item, the items already played before it, and history stay.
    func clearUpcoming(
        queue: inout [QueueItem],
        originalQueue: inout [QueueItem],
        currentQueueIndex: inout Int
    ) {
        let keptCount = queue.indices.contains(currentQueueIndex) ? currentQueueIndex + 1 : 0
        let removedIDs = Set(queue.dropFirst(keptCount).map(\.id))
        queue.removeLast(queue.count - keptCount)
        originalQueue.removeAll { removedIDs.contains($0.id) }
        if keptCount == 0 {
            currentQueueIndex = -1
        }
    }

    @discardableResult
    func moveItem(
        byId sourceId: String,
        from sourceIndex: Int,
        to destinationIndex: Int,
        destinationSource: QueueItemSource? = nil,
        queue: inout [QueueItem],
        currentQueueIndex: inout Int
    ) -> PlaybackQueueMoveResult? {
        guard queue.indices.contains(sourceIndex),
              destinationIndex >= 0,
              destinationIndex <= queue.count,
              sourceIndex != destinationIndex
                || destinationSource.map({ $0 != queue[sourceIndex].source }) == true,
              queue[sourceIndex].id == sourceId else {
            return nil
        }

        let currentItemID = queue.indices.contains(currentQueueIndex) ? queue[currentQueueIndex].id : nil
        var item = queue.remove(at: sourceIndex)
        if let destinationSource {
            item.source = destinationSource
        } else if item.source == .autoplay {
            item.source = .continuePlaying
        }

        let adjustedDestination = destinationIndex > sourceIndex
            ? destinationIndex - 1
            : destinationIndex
        queue.insert(item, at: adjustedDestination)

        if let currentItemID, let index = queue.firstIndex(where: { $0.id == currentItemID }) {
            currentQueueIndex = index
        }

        flattenAutoplayItemsBeforeIndex(
            adjustedDestination,
            currentQueueIndex: currentQueueIndex,
            queue: &queue
        )
        return PlaybackQueueMoveResult(item: item, destinationIndex: adjustedDestination)
    }

    /// Keeps a reorder made while shuffled, including a changed source, when
    /// shuffle is turned off.
    func unshuffledOrder(
        _ originalQueue: [QueueItem],
        carryingMove movedItem: QueueItem,
        in queue: [QueueItem]
    ) -> [QueueItem] {
        var reordered = EnsembleQueuePolicy.unshuffledOrder(
            originalQueue,
            carryingMoveOf: movedItem.id,
            in: queue,
            identity: \.id
        )
        if let index = reordered.firstIndex(where: { $0.id == movedItem.id }) {
            reordered[index] = movedItem
        }
        return reordered
    }

    static func pruneDuplicateFutureAutoplayItems(
        queue: [QueueItem],
        currentQueueIndex: Int
    ) -> PlaybackFutureAutoplayPruneResult {
        guard !queue.isEmpty else {
            return PlaybackFutureAutoplayPruneResult(
                queue: [],
                removedTrackIds: [],
                removedItemCount: 0
            )
        }

        let clampedCurrentIndex = min(max(currentQueueIndex, -1), queue.count - 1)
        let futureStartIndex = max(0, clampedCurrentIndex + 1)
        guard EnsembleQueuePolicy.firstFutureAutoplayIndex(
            in: queue,
            currentQueueIndex: clampedCurrentIndex,
            source: { $0.source }
        ) < queue.count else {
            return PlaybackFutureAutoplayPruneResult(
                queue: queue,
                removedTrackIds: [],
                removedItemCount: 0
            )
        }
        var seenTrackIdentities = Set<String>()
        var seenVisibleIdentities = Set<AutoplayVisibleTrackIdentity>()
        var prunedQueue = [QueueItem]()
        var removedTrackIds = Set<String>()
        var removedItemCount = 0

        func remember(_ item: QueueItem) {
            seenTrackIdentities.insert(item.track.playbackIdentity)
            if let identity = autoplayVisibleTrackIdentity(for: item.track) {
                seenVisibleIdentities.insert(identity)
            }
        }

        if futureStartIndex > 0 {
            for item in queue[..<futureStartIndex] {
                prunedQueue.append(item)
                remember(item)
            }
        }

        if futureStartIndex < queue.count {
            for item in queue[futureStartIndex...] {
                let isDuplicateAutoplay = item.source == .autoplay && (
                    seenTrackIdentities.contains(item.track.playbackIdentity)
                        || autoplayVisibleTrackIdentity(for: item.track).map(seenVisibleIdentities.contains) == true
                )

                if isDuplicateAutoplay {
                    removedTrackIds.insert(item.track.playbackIdentity)
                    removedItemCount += 1
                } else {
                    prunedQueue.append(item)
                    remember(item)
                }
            }
        }

        return PlaybackFutureAutoplayPruneResult(
            queue: prunedQueue,
            removedTrackIds: removedTrackIds,
            removedItemCount: removedItemCount
        )
    }

    func excessFutureAutoplayIndices(
        queue: [QueueItem],
        currentQueueIndex: Int,
        maximumCount: Int
    ) -> [Int] {
        guard !queue.isEmpty else { return [] }

        let clampedCurrentIndex = min(max(currentQueueIndex, -1), queue.count - 1)
        let futureStartIndex = max(0, clampedCurrentIndex + 1)
        let autoplayIndices = queue.indices.dropFirst(futureStartIndex).filter {
            queue[$0].source == .autoplay
        }
        return Array(autoplayIndices.dropFirst(max(0, maximumCount)))
    }

    static func autoplayTracksToAppend(
        from recommendations: [Track],
        queue: [QueueItem],
        currentQueueIndex: Int,
        maximumFutureCount: Int
    ) -> [Track] {
        let futureCount = EnsembleQueuePolicy.autoplayLookaheadCount(
            in: queue,
            currentQueueIndex: currentQueueIndex,
            source: { $0.source }
        )
        let openSlots = max(0, maximumFutureCount - futureCount)
        guard openSlots > 0 else { return [] }

        let existingTrackIDs = Set(queue.map { $0.track.playbackIdentity })
        return Array(recommendations.lazy
            .filter { !existingTrackIDs.contains($0.playbackIdentity) }
            .prefix(openSlots))
    }

    /// Removes matching items and keeps the index on the current item, or on the
    /// first remaining item after it when the current item was removed.
    static func removingItems(
        from queue: [QueueItem],
        currentQueueIndex: Int,
        where shouldRemove: (QueueItem) -> Bool
    ) -> (queue: [QueueItem], currentQueueIndex: Int) {
        let retained = queue.filter { !shouldRemove($0) }
        guard !retained.isEmpty, currentQueueIndex >= 0 else {
            return (retained, retained.isEmpty ? -1 : currentQueueIndex)
        }
        let retainedBeforeCurrent = queue.prefix(currentQueueIndex).filter { !shouldRemove($0) }.count
        return (retained, min(retainedBeforeCurrent, retained.count - 1))
    }

    static func pruneFutureAutoplayItems(
        queue: [QueueItem],
        currentQueueIndex: Int
    ) -> PlaybackFutureAutoplayPruneResult {
        guard !queue.isEmpty else {
            return PlaybackFutureAutoplayPruneResult(
                queue: [],
                removedTrackIds: [],
                removedItemCount: 0
            )
        }

        let futureStartIndex = max(0, min(currentQueueIndex + 1, queue.count))
        var retained = Array(queue.prefix(futureStartIndex))
        var removedTrackIds = Set<String>()
        var removedItemCount = 0

        for item in queue.dropFirst(futureStartIndex) {
            if item.source == .autoplay {
                removedTrackIds.insert(item.track.playbackIdentity)
                removedItemCount += 1
            } else {
                retained.append(item)
            }
        }

        return PlaybackFutureAutoplayPruneResult(
            queue: retained,
            removedTrackIds: removedTrackIds,
            removedItemCount: removedItemCount
        )
    }

    /// Generated future items are rebuilt from the current seed on restore; manually
    /// queued future items remain part of the persisted queue.
    static func queueForPersistence(
        _ queue: [QueueItem],
        currentItemID: String?
    ) -> [QueueItem] {
        EnsembleQueuePolicy.queueForPersistence(
            queue,
            currentQueueIndex: currentItemID.flatMap { itemID in
                queue.firstIndex { $0.id == itemID }
            },
            source: { $0.source }
        )
    }

    private struct AutoplayVisibleTrackIdentity: Hashable {
        let normalizedTitle: String
        let normalizedArtist: String
        let durationBucket: Int
    }

    private static func autoplayVisibleTrackIdentity(for track: Track) -> AutoplayVisibleTrackIdentity? {
        let normalizedTitle = normalizedAutoplayDuplicateComponent(track.title)
        let normalizedArtist = normalizedAutoplayDuplicateComponent(track.artistName ?? track.albumArtistName)
        guard !normalizedTitle.isEmpty, !normalizedArtist.isEmpty else { return nil }

        return AutoplayVisibleTrackIdentity(
            normalizedTitle: normalizedTitle,
            normalizedArtist: normalizedArtist,
            durationBucket: Int((max(track.duration, 0) / 2).rounded())
        )
    }

    private static func normalizedAutoplayDuplicateComponent(_ value: String?) -> String {
        let folded = (value ?? "")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    @discardableResult
    func updateStreamingQuality(
        _ quality: String,
        queue: inout [QueueItem],
        existingLocalFilePaths: Set<String>
    ) -> Bool {
        var changed = false
        for i in queue.indices {
            if let path = queue[i].track.localFilePath,
                existingLocalFilePaths.contains(path)
            {
                continue
            }
            if queue[i].streamingQuality != quality {
                queue[i].streamingQuality = quality
                changed = true
            }
        }
        return changed
    }

    func refreshDownloadState(
        queue: inout [QueueItem],
        currentQueueIndex: Int,
        fallbackStreamingQuality: String,
        localFilePathForTrack: (Track) async -> String?
    ) async -> PlaybackQueueDownloadRefreshResult {
        var changedTrackIds = Set<String>()
        var nonCurrentTrackIdsNeedingCacheEviction = Set<String>()

        for i in queue.indices {
            let track = queue[i].track
            let currentPath = await localFilePathForTrack(track)
            guard track.localFilePath != currentPath else { continue }

            queue[i] = queue[i].withTrack(
                track.withLocalFilePath(currentPath),
                streamingQuality: currentPath == nil ? fallbackStreamingQuality : nil
            )
            changedTrackIds.insert(track.playbackIdentity)

            if i != currentQueueIndex {
                nonCurrentTrackIdsNeedingCacheEviction.insert(track.playbackIdentity)
            }
        }

        return PlaybackQueueDownloadRefreshResult(
            changedTrackIds: changedTrackIds,
            nonCurrentTrackIdsNeedingCacheEviction: nonCurrentTrackIdsNeedingCacheEviction
        )
    }


}
