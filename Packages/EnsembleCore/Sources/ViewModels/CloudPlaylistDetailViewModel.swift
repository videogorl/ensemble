import EnsembleCloud
import Foundation
import Observation

/// The basic Shared Playlist page: its title and songs, read from the service's saved copy.
@MainActor
@Observable
public final class CloudPlaylistDetailViewModel {
    public struct Song: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let artist: String?
        public let album: String?
    }

    public enum State: Equatable {
        case loading
        case loaded
        /// The playlist isn't saved on this device, or its account is no longer current.
        case failed
    }

    public let playlistID: UUID
    public private(set) var title = ""
    public private(set) var songs: [Song] = []
    public private(set) var state: State = .loading
    /// The account generation these songs were read under; edits pass it back.
    public private(set) var generation: Int?
    public let service: CloudPlaylistService
    private let zone: String
    private var hasRefreshed = false

    public init(playlistID: UUID, service: CloudPlaylistService) {
        self.playlistID = playlistID
        self.service = service
        zone = CloudPlaylistRecord.zoneName(for: playlistID)
    }

    /// Reads the saved copy. Songs come in date-added order. A missing copy shows "couldn't load"
    /// once the opening fetch has finished, or at once if the page already showed songs.
    public func load() async {
        guard let (snapshot, readGeneration) = await service.playlist(zone: zone) else {
            if hasRefreshed || state == .loaded {
                title = ""
                songs = []
                generation = nil
                state = .failed
            }
            return
        }
        generation = readGeneration
        title = snapshot.summary.title ?? "Shared Playlist"
        songs = snapshot.items.map {
            Song(id: $0.recordName, title: $0.value.title, artist: $0.value.artist, album: $0.value.album)
        }
        state = .loaded
    }

    /// The page is visible: fetch once and keep the Mac's periodic fetch running.
    public func appeared() async {
        service.setSurface(.detail, visible: true)
        await load()
        await service.refresh(.playlistOpened)
        hasRefreshed = true
        await load()
    }

    public func disappeared() {
        service.setSurface(.detail, visible: false)
    }
}

extension CloudPlaylistService {
    /// The IDs of the playlists the list shows now.
    public var playlistIDs: Set<UUID> {
        Set(playlists.compactMap { CloudPlaylistRecord.playlistID(ofZone: $0.zoneName) })
    }
}
