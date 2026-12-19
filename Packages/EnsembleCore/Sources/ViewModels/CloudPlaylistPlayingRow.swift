import Foundation
import Observation

/// Maps this page's records to the queue items built from them. Queue item IDs survive shuffles and reordering.
@MainActor
@Observable
public final class CloudPlaylistPlayingRow {
    public private(set) var rowID: String?
    @ObservationIgnored private var rowByQueueItem: [String: String] = [:]

    public init() {}

    /// Supplies unique queue item IDs in the same order as the records being queued.
    func willStart(rowIDs: [String]) -> [String] {
        let itemIDs = rowIDs.map { _ in UUID().uuidString }
        rowByQueueItem = Dictionary(uniqueKeysWithValues: zip(itemIDs, rowIDs))
        return itemIDs
    }

    public func queueChanged(_ queue: [QueueItem], currentIndex: Int) {
        let current = queue.indices.contains(currentIndex) ? rowByQueueItem[queue[currentIndex].id] : nil
        if current != rowID { rowID = current }
    }
}
