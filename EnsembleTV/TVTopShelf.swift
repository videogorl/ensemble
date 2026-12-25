import CryptoKit
import EnsembleCore
import Foundation
import OSLog
import SwiftUI
import TVServices

/// Keeps the Top Shelf snapshot current: the albums last played, then the Pin to Home albums and playlists.
/// Each change rewrites the snapshot and its artwork files, then asks the system to reload the shelf.
@MainActor
final class TVTopShelfPublisher {
    private static let recentsKey = "topShelfRecentAlbums"
    private static let logger = Logger(subsystem: "com.videogorl.ensemble", category: "topshelf")

    private struct AlbumRef: Codable, Equatable {
        let id: String
        let sourceKey: String
    }

    private let container: DependencyContainer
    private let pinned: PinnedViewModel
    private var recents: [AlbumRef]
    private var publishTask: Task<Void, Never>?
    private var observers: [Task<Void, Never>] = []

    init(container: DependencyContainer, pinned: PinnedViewModel) {
        self.container = container
        self.pinned = pinned
        recents = UserDefaults.standard.data(forKey: Self.recentsKey)
            .flatMap { try? JSONDecoder().decode([AlbumRef].self, from: $0) } ?? []
    }

    func start() {
        guard observers.isEmpty else { return }
        pinned.start()
        observers = [
            Task { [weak self] in
                guard let playback = self?.container.playbackService else { return }
                for await snapshot in playback.snapshots() { self?.noteAlbum(of: snapshot.currentTrack) }
            },
            Task { [weak self] in
                guard let pinned = self?.pinned, let container = self?.container else { return }
                await pinned.loadPinnedItemsIfNeeded()   // publishing before the pins resolve would write an empty shelf
                for await _ in Observations({
                    (
                        pinned.resolvedPins,
                        container.accountManager.sourceConfigurationSnapshot,
                        container.libraryVisibilityStore.snapshot,
                        container.hiddenMediaStore.snapshot
                    )
                }) { self?.schedulePublish() }
            },
            Task { [weak self] in
                guard let pinned = self?.pinned, let changes = self?.container.libraryChanges else { return }
                for await _ in changes.events([.catalogChanged, .metadataChanged, .libraryDataCleared]) {
                    await pinned.loadPinnedItems()
                    self?.schedulePublish()
                }
            }
        ]
    }

    private func noteAlbum(of track: Track?) {
        guard let id = track?.albumRatingKey, let sourceKey = track?.sourceCompositeKey else { return }
        let ref = AlbumRef(id: id, sourceKey: sourceKey)
        guard recents.first != ref else { return }
        recents = Array(([ref] + recents.filter { $0 != ref }).prefix(TVTopShelfSnapshot.sectionLimit))
        UserDefaults.standard.set(try? JSONEncoder().encode(recents), forKey: Self.recentsKey)
        schedulePublish()
    }

    private func schedulePublish() {
        publishTask?.cancel()
        publishTask = Task { [weak self] in await self?.publish() }
    }

    private func publish() async {
        var snapshot = TVTopShelfSnapshot()
        let hidden = container.hiddenMediaStore.snapshot
        let sourceIsVisible = container.libraryVisibilityStore.playlistSourceVisibility(
            in: container.accountManager.sourceConfigurationSnapshot
        )
        for ref in recents where sourceIsVisible(ref.sourceKey) {
            guard let record = try? await container.libraryRepository.fetchAlbum(ratingKey: ref.id, sourceCompositeKey: ref.sourceKey)
            else { continue }
            let album = Album(from: record)
            if !hidden.isHidden(album) { snapshot.recentlyPlayed.append(await item(for: album)) }
        }
        for pin in pinned.resolvedPins where snapshot.pinned.count < TVTopShelfSnapshot.sectionLimit {
            switch pin {
            case .album(let album, _) where sourceIsVisible(album.sourceCompositeKey) && !hidden.isHidden(album):
                snapshot.pinned.append(await item(for: album))
            case .mergedAlbum(let display, _)
            where sourceIsVisible(display.primaryAlbum.sourceCompositeKey) && !hidden.isHidden(display.primaryAlbum):
                snapshot.pinned.append(await item(for: display.primaryAlbum))
            case .playlist(let playlist, _)
            where playlist.cloudPlaylistID == nil
                && sourceIsVisible(playlist.sourceCompositeKey) && !hidden.isHidden(playlist):
                snapshot.pinned.append(await item(for: playlist))
            case .mergedPlaylist(let display, _)
            where sourceIsVisible(display.primaryPlaylist.sourceCompositeKey)
                && !hidden.isHidden(display.primaryPlaylist):
                snapshot.pinned.append(await item(for: display.primaryPlaylist))
            default:
                break
            }
        }
        guard !Task.isCancelled, snapshot != TVTopShelfSnapshot.load() else { return }
        do {
            try snapshot.write()
            removeUnusedArtwork(keeping: Set((snapshot.recentlyPlayed + snapshot.pinned).compactMap(\.artworkFile)))
            TVTopShelfContentProvider.topShelfContentDidChange()
            Self.logger.info("Published \(snapshot.recentlyPlayed.count, privacy: .public) recent and \(snapshot.pinned.count, privacy: .public) pinned")
        } catch {
            Self.logger.error("Writing the snapshot failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func item(for album: Album) async -> TVTopShelfSnapshot.Item {
        let sourceKey = album.sourceCompositeKey ?? ""
        let request = ArtworkRequest(
            path: album.thumbPath, sourceKey: sourceKey, ratingKey: album.id, fallbackPath: nil, fallbackRatingKey: nil,
            identity: ArtworkRequest.Identity(album: album), fallbackIdentity: nil, tier: .standard, priority: .low
        )
        return TVTopShelfSnapshot.Item(
            kind: .album, id: album.id, sourceKey: sourceKey, title: album.title, subtitle: album.artistName,
            artworkFile: await cacheArtwork(request, kind: .album)
        )
    }

    private func item(for playlist: Playlist) async -> TVTopShelfSnapshot.Item {
        let sourceKey = playlist.sourceCompositeKey ?? ""
        let fallbackSourceKey = playlist.fallbackArtworkSourceCompositeKey ?? sourceKey
        let request = ArtworkRequest(
            path: playlist.compositePath, sourceKey: sourceKey, ratingKey: playlist.id,
            fallbackPath: playlist.fallbackArtworkPath, fallbackRatingKey: playlist.fallbackArtworkRatingKey,
            fallbackSourceKey: fallbackSourceKey, identity: ArtworkRequest.Identity(playlist: playlist),
            fallbackIdentity: ArtworkRequest.Identity(
                ratingKey: playlist.fallbackArtworkRatingKey, kind: .album, sourcePath: playlist.fallbackArtworkPath,
                sourceCompositeKey: fallbackSourceKey
            ),
            tier: .standard, priority: .low
        )
        return TVTopShelfSnapshot.Item(
            kind: .playlist, id: playlist.id, sourceKey: sourceKey, title: playlist.title, subtitle: "Playlist",
            artworkFile: await cacheArtwork(request, kind: .playlist)
        )
    }

    /// Copies the artwork into the group container as a JPEG. The extension reads that file, so no Plex URL
    /// or token leaves the app. Returns nil when the item has no artwork.
    private func cacheArtwork(_ request: ArtworkRequest, kind: TVTopShelfSnapshot.Item.Kind) async -> String? {
        let identity = [
            kind.rawValue, request.sourceKey, request.ratingKey, request.path,
            request.identity?.dateModifiedSeconds.map(String.init),
            request.fallbackSourceKey, request.fallbackRatingKey, request.fallbackPath,
            request.fallbackIdentity?.dateModifiedSeconds.map(String.init),
        ]
        guard request.hasArtwork, !Task.isCancelled, let directory = TVTopShelfSnapshot.artworkDirectory,
            let key = try? JSONEncoder().encode(identity)
        else { return nil }
        let file = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined() + ".jpg"
        let url = directory.appendingPathComponent(file)
        if FileManager.default.fileExists(atPath: url.path) { return file }
        guard let image = await container.artworkLoader.resolvedImage(for: request)?.image,
            !Task.isCancelled, let data = image.jpegData(compressionQuality: 0.85)
        else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return file
        } catch {
            Self.logger.error("Caching artwork failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func removeUnusedArtwork(keeping files: Set<String>) {
        guard let directory = TVTopShelfSnapshot.artworkDirectory,
              let existing = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for file in existing where !files.contains(file) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }
}

extension TVShell {
    /// Handles a Top Shelf link: `ensemble://album/<id>` and `ensemble://playlist/<id>` open the item,
    /// and `ensemble://play/album/<id>` and `ensemble://play/playlist/<id>` start it. Each carries `?sourceKey=`.
    func handle(_ url: URL) async {
        guard url.scheme == TVTopShelfSnapshot.scheme, let host = url.host else { return }
        let isPlay = host == "play"
        let parts = ([isPlay ? nil : host] + url.pathComponents.filter { $0 != "/" }).compactMap { $0 }
        let sourceKey = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "sourceKey" }?.value
        guard parts.count == 2, let sourceKey else {
            TVRoot.logger.error("Ignored an unsupported link: \(url.absoluteString, privacy: .public)")
            return
        }
        let (kind, id) = (parts[0], parts[1])
        TVRoot.logger.info("Top Shelf link: \(isPlay ? "play" : "open", privacy: .public) \(kind, privacy: .public)")
        guard !isPlay else {
            // Starting before the launch sync finishes would have it prune the queue as belonging to an unknown source.
            await TVRoot.startUpTask?.value
            switch kind {
            case "album":
                guard let record = try? await dependencies.libraryRepository.fetchAlbum(ratingKey: id, sourceCompositeKey: sourceKey) else { return }
                play(await tracks(of: DisplayAlbum.single(Album(from: record))))
            case "playlist":
                guard let record = try? await dependencies.playlistRepository.fetchPlaylistHeader(ratingKey: id, sourceCompositeKey: sourceKey) else { return }
                play(await tracks(of: DisplayPlaylist.single(Playlist(from: record))))
            default: break
            }
            return
        }
        switch kind {
        case "album": open(.album(id: id, sourceKey: sourceKey))
        case "playlist": open(.playlist(id: id, sourceKey: sourceKey))
        default: break
        }
    }
}
