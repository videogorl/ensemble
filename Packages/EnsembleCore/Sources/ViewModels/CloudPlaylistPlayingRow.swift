import Foundation
import Observation

/// Which row of a Shared Playlist page is playing. A playlist can hold a song twice, so the song alone can't say.
/// When a tap starts the queue, the rows it was built from are remembered; the queue's items (which keep their IDs
/// through shuffles and reordering) then map back to those rows.
@MainActor
@Observable
public final class CloudPlaylistPlayingRow {
    /// The playing row, or nil when the playing item didn't start from this page: rows then highlight by song.
    public private(set) var rowID: String?
    @ObservationIgnored private var rowByQueueItem: [String: String] = [:]
    @ObservationIgnored private var pending: (identities: [String], rowIDs: [String])?

    public init() {}

    /// Call just before starting playback with `tracks`, the rows `rowIDs` named in the same order.
    public func willStart(tracks: [Track], rowIDs: [String]) {
        pending = (tracks.map(\.sourceScopedID), rowIDs)
    }

    /// Call whenever the queue or its current position changes.
    public func queueChanged(_ queue: [QueueItem], currentIndex: Int) {
        if let pending, let map = Self.map(queue, to: pending) {
            rowByQueueItem = map
            self.pending = nil
        }
        let current = queue.indices.contains(currentIndex) ? rowByQueueItem[queue[currentIndex].id] : nil
        if current != rowID { rowID = current }
    }

    /// Pairs the queue's items with the started rows in order. Rows the queue dropped (hidden songs) are skipped, and
    /// items after the last row (autoplay) stay unmapped. Nil when the queue isn't that start.
    private static func map(_ queue: [QueueItem], to start: (identities: [String], rowIDs: [String])) -> [String: String]? {
        var map: [String: String] = [:]
        var mappedRows = Set<Int>()
        var next = 0
        for item in queue {
            guard next < start.identities.count,
                  let row = start.identities[next...].firstIndex(of: item.track.sourceScopedID) else { break }
            map[item.id] = start.rowIDs[row]
            mappedRows.insert(row)
            next = row + 1
        }
        let queued = Set(queue.map(\.track.sourceScopedID))
        let droppedOnly = start.identities.indices.allSatisfy { mappedRows.contains($0) || !queued.contains(start.identities[$0]) }
        return !map.isEmpty && droppedOnly ? map : nil
    }
}

extension CloudPlaylistDetailViewModel {
    /// The queue a tap on row `rowID` starts: the shown rows that can play, in order, and where that row sits among them.
    public func playbackSelection(rowID: String) -> (tracks: [Track], rowIDs: [String], index: Int)? {
        guard filteredTracks.count == filteredRowIDs.count else { return nil }
        let playable = zip(filteredTracks, filteredRowIDs).filter { $0.0.isLibraryAvailable }
        guard let index = playable.firstIndex(where: { $0.1 == rowID }) else { return nil }
        return (playable.map(\.0), playable.map(\.1), index)
    }
}
