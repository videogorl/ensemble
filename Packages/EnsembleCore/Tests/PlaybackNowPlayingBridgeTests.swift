import EnsemblePersistence
import MediaPlayer
import Nuke
import XCTest
@testable import EnsembleCore

@MainActor
final class PlaybackNowPlayingBridgeTests: XCTestCase {
    func testMetadataBuilderIncludesSourceScopedIdentityAndQueueFields() {
        let track = makeTrack()
        let state = makeState(
            track: track,
            playbackState: .playing,
            currentTime: 42,
            duration: 180,
            queueIndex: 2,
            queueCount: 7
        )

        let info = PlaybackNowPlayingBridge.makeNowPlayingInfo(state: state, artwork: nil)

        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Track Name")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "Track Artist")
        XCTAssertEqual(info[MPMediaItemPropertyAlbumTitle] as? String, "Album Name")
        XCTAssertEqual(info[MPMediaItemPropertyAlbumTrackNumber] as? Int, 4)
        XCTAssertEqual(info[MPMediaItemPropertyDiscNumber] as? Int, 1)
        XCTAssertEqual(info[MPMediaItemPropertyGenre] as? String, "Electronic")
        XCTAssertEqual(info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval, 180)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval, 42)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1.0)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int, 2)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int, 7)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String, "track||track-1||plex://server/library")
        XCTAssertEqual(info[MPNowPlayingInfoCollectionIdentifier] as? String, "album||album-1||plex://server/library")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyExternalUserProfileIdentifier] as? String, "plex://server/library")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyServiceIdentifier] as? String, "Ensemble")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyMediaType] as? UInt, MPNowPlayingInfoMediaType.audio.rawValue)
        XCTAssertNil(info[MPNowPlayingInfoPropertyPlaybackProgress])
    }

    func testBridgeUpdatesCenterAndCommandState() async {
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let commandCenter = FakeRemoteCommandCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: MockArtworkLoader(),
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: commandCenter
        )

        bridge.updateNowPlayingInfo(
            makeState(
                track: makeTrack(thumbPath: nil, fallbackThumbPath: nil, fallbackRatingKey: nil),
                playbackState: .paused,
                queueIndex: 0,
                queueCount: 1,
                isShuffleEnabled: true,
                repeatMode: .one,
                isLiked: true,
                canPlay: true,
                canPause: false,
                canSkipForward: false,
                canSkipBackward: true
            )
        )

        XCTAssertEqual(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Track Name")
        XCTAssertEqual(nowPlayingCenter.playbackState, .paused)
        XCTAssertTrue(commandCenter.play.isEnabled)
        XCTAssertFalse(commandCenter.pause.isEnabled)
        XCTAssertTrue(commandCenter.previousTrack.isEnabled)
        XCTAssertFalse(commandCenter.nextTrack.isEnabled)
        XCTAssertFalse(commandCenter.seekForward.isEnabled)
        XCTAssertFalse(commandCenter.seekBackward.isEnabled)
        XCTAssertTrue(commandCenter.like.isActive)
        XCTAssertFalse(commandCenter.dislike.isActive)
        XCTAssertEqual(commandCenter.changeShuffle.currentShuffleType, .items)
        XCTAssertEqual(commandCenter.changeRepeat.currentRepeatType, .one)
        XCTAssertNil(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork])
        await waitUntil("generated cover after paused metadata") {
            nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork
        }
    }

    func testAppleMusicPublishesEnsembleSystemState() {
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let commandCenter = FakeRemoteCommandCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: MockArtworkLoader(),
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: commandCenter
        )
        let appleState = makeState(track: makeTrack(
            id: "apple-track",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        ))

        bridge.updateNowPlayingInfo(appleState)

        XCTAssertEqual(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Track Name")
        XCTAssertEqual(nowPlayingCenter.playbackState, .playing)
        XCTAssertFalse(commandCenter.play.isEnabled)
        XCTAssertTrue(commandCenter.pause.isEnabled)
        XCTAssertTrue(commandCenter.togglePlayPause.isEnabled)
        XCTAssertTrue(commandCenter.nextTrack.isEnabled)
        XCTAssertTrue(commandCenter.previousTrack.isEnabled)
        XCTAssertTrue(commandCenter.changePlaybackPosition.isEnabled)
        XCTAssertTrue(commandCenter.seekForward.isEnabled)
        XCTAssertTrue(commandCenter.seekBackward.isEnabled)
    }

    func testLoadingAndBufferingStopSystemClockAndSuppressDuplicates() {
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: MockArtworkLoader(),
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )
        let track = makeTrack()
        for state: PlaybackState in [.playing, .loading, .buffering, .paused, .playing] {
            let snapshot = makeState(track: track, playbackState: state)
            bridge.updateNowPlayingInfo(snapshot)
            bridge.updateNowPlayingInfo(snapshot)
            XCTAssertEqual(nowPlayingCenter.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double,
                           state == .playing ? 1 : 0)
        }
        XCTAssertEqual(nowPlayingCenter.publishedPlaybackRates, [1, 0, 0, 0, 1])
    }

    func testRepeatReanchorsIdenticalTrackAndPosition() {
        let center = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: MockArtworkLoader(), nowPlayingCenter: center,
            commandCenter: FakeRemoteCommandCenter()
        )
        var state = makeState(track: makeTrack(), currentTime: 0)
        bridge.updateNowPlayingInfo(state)
        // iOS has advanced its clock while the published snapshot still says zero.
        state.timelineRevision += 1
        bridge.updateNowPlayingInfo(state)
        XCTAssertEqual(center.publishedPlaybackRates, [1, 1])
        XCTAssertEqual(center.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 0)
    }

    #if os(iOS)
    func testAppleMusicUpdateRejectsStalePlexArtworkCompletion() async throws {
        let artworkURL = try makeTemporaryPNG()
        defer { try? FileManager.default.removeItem(at: artworkURL.deletingLastPathComponent()) }
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: MockArtworkLoader(
                artworkURL: artworkURL,
                responseDelayNanoseconds: 200_000_000
            ),
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )

        bridge.updateNowPlayingInfo(makeState(track: makeTrack()))
        bridge.updateNowPlayingInfo(makeState(track: makeTrack(
            id: "apple-track",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )))
        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertEqual(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Track Name")
        XCTAssertEqual(nowPlayingCenter.playbackState, .playing)
    }
    #endif

    func testBridgeReplacesExistingArtworkWhenArtworkIdentityChanges() async throws {
        let artworkURL = try makeTemporaryPNG()
        defer { try? FileManager.default.removeItem(at: artworkURL.deletingLastPathComponent()) }

        let artworkLoader = MockArtworkLoader(artworkURL: artworkURL)
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: artworkLoader,
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                id: "track-1",
                title: "Track One",
                albumRatingKey: "album-1",
                thumbPath: nil,
                fallbackThumbPath: "/thumb/album-1",
                fallbackRatingKey: "album-1"
            )
        ))

        await waitUntil("first artwork load") {
            nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork
        }
        let firstArtwork = try XCTUnwrap(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)

        artworkLoader.artworkURL = nil
        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                id: "track-2",
                title: "Track Two",
                albumRatingKey: "album-2",
                thumbPath: nil,
                fallbackThumbPath: "/thumb/album-2",
                fallbackRatingKey: "album-2"
            )
        ))

        XCTAssertEqual(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Track Two")
        XCTAssertNil(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork])

        await waitUntil("fallback artwork load") {
            guard let artwork = nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork else {
                return false
            }
            return !(firstArtwork === artwork)
        }
    }

    func testBridgeDoesNotPublishPreviousArtworkWhileNewArtworkLoads() async throws {
        let firstArtworkURL = try makeTemporaryPNG()
        let secondArtworkURL = try makeTemporaryPNG()
        defer {
            try? FileManager.default.removeItem(at: firstArtworkURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: secondArtworkURL.deletingLastPathComponent())
        }

        let artworkLoader = MockArtworkLoader(artworkURL: firstArtworkURL)
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: artworkLoader,
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                id: "track-1",
                title: "Track One",
                albumRatingKey: "album-1",
                thumbPath: nil,
                fallbackThumbPath: "/thumb/album-1",
                fallbackRatingKey: "album-1"
            )
        ))

        await waitUntil("first artwork load") {
            nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork
        }
        let firstArtwork = try XCTUnwrap(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)

        artworkLoader.artworkURL = secondArtworkURL
        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                id: "track-2",
                title: "Track Two",
                albumRatingKey: "album-2",
                thumbPath: nil,
                fallbackThumbPath: "/thumb/album-2",
                fallbackRatingKey: "album-2"
            )
        ))

        XCTAssertEqual(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Track Two")
        XCTAssertNil(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork])

        await waitUntil("second artwork load") {
            guard let artwork = nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork else {
                return false
            }
            return !(firstArtwork === artwork)
        }
    }

    func testBridgePublishesSynchronouslyCachedArtworkWithNewTrackMetadata() throws {
        let track = makeTrack(
            id: "track-2",
            title: "Track Two",
            albumRatingKey: "album-2",
            thumbPath: nil,
            fallbackThumbPath: "/thumb/album-2",
            fallbackRatingKey: "album-2"
        )
        let request = ArtworkRequest(track: track, tier: .hero, priority: .high)
        let image = makePlatformImage()
        let artworkLoader = MockArtworkLoader(synchronouslyCachedImage: ArtworkResolvedImage(
            url: URL(fileURLWithPath: "/tmp/artwork.png"),
            image: image,
            blurCacheKey: request.stableBlurCacheKey,
            identityKey: try XCTUnwrap(request.candidateIdentityKeys.first)
        ))
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: artworkLoader,
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )

        bridge.updateNowPlayingInfo(makeState(track: track))

        XCTAssertEqual(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Track Two")
        XCTAssertTrue(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork)
        XCTAssertEqual(artworkLoader.requestCount, 0)
    }

    func testPendingArtworkDoesNotRepublishPreviousCoverWithNewPlaybackTime() async {
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: MockArtworkLoader(),
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )
        let first = makeTrack(id: "first", title: "First", thumbPath: nil, fallbackThumbPath: nil)
        let second = makeTrack(id: "second", title: "Second", thumbPath: "/thumb/second")

        bridge.updateNowPlayingInfo(makeState(track: first))
        let firstArtwork = nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork
        XCTAssertNotNil(firstArtwork)

        bridge.updateNowPlayingInfo(makeState(track: second))
        bridge.updateNowPlayingInfo(makeState(track: second, currentTime: 5))
        XCTAssertNil(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork])
        XCTAssertEqual(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Second")

        await waitUntil("fallback artwork") {
            guard let artwork = nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork
            else {
                return false
            }
            return artwork !== firstArtwork
        }
    }

    func testArtworkCompletionDoesNotRestoreStalePlaybackState() async throws {
        let artworkURL = try makeTemporaryPNG()
        defer { try? FileManager.default.removeItem(at: artworkURL.deletingLastPathComponent()) }

        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: MockArtworkLoader(
                artworkURL: artworkURL,
                responseDelayNanoseconds: 200_000_000
            ),
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )
        let track = makeTrack(thumbPath: "/thumb/track")

        bridge.updateNowPlayingInfo(makeState(track: track, playbackState: .playing))
        bridge.currentState = { self.makeState(track: track, playbackState: .paused, currentTime: 12) }

        await waitUntil("artwork load") {
            nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork
        }
        XCTAssertEqual(nowPlayingCenter.playbackState, .paused)
        XCTAssertEqual(nowPlayingCenter.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 12)
    }

    func testBridgeReusesFallbackArtworkWhenPrimaryThumbPathIsEmpty() async throws {
        let artworkURL = try makeTemporaryPNG()
        defer { try? FileManager.default.removeItem(at: artworkURL.deletingLastPathComponent()) }

        let artworkLoader = MockArtworkLoader(artworkURL: artworkURL)
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: artworkLoader,
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                id: "track-1",
                title: "Track One",
                albumRatingKey: "album-1",
                thumbPath: "",
                fallbackThumbPath: "/thumb/album-1",
                fallbackRatingKey: "album-1"
            )
        ))

        await waitUntil("first artwork load") {
            nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork
        }

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                id: "track-2",
                title: "Track Two",
                albumRatingKey: "album-1",
                thumbPath: "",
                fallbackThumbPath: "/thumb/album-1",
                fallbackRatingKey: "album-1"
            )
        ))

        XCTAssertEqual(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Track Two")
        XCTAssertTrue(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork)
        XCTAssertEqual(artworkLoader.requestCount, 1)
    }

    func testBridgeReloadsTrackOwnedArtworkEvenWhenPathsMatch() async throws {
        let artworkURL = try makeTemporaryPNG()
        defer { try? FileManager.default.removeItem(at: artworkURL.deletingLastPathComponent()) }

        let artworkLoader = MockArtworkLoader(artworkURL: artworkURL)
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: artworkLoader,
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                id: "track-1",
                title: "Track One",
                thumbPath: "/thumb/album-1",
                fallbackThumbPath: nil,
                fallbackRatingKey: nil
            )
        ))

        await waitUntil("first artwork load") {
            nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork
        }

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                id: "track-2",
                title: "Track Two",
                thumbPath: "/thumb/album-1",
                fallbackThumbPath: nil,
                fallbackRatingKey: nil
            )
        ))

        XCTAssertEqual(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Track Two")
        XCTAssertNil(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork])
        await waitUntil("second track-owned artwork load") { artworkLoader.requestCount == 2 }
    }

    func testBridgeReloadsArtworkWhenSharedPrimaryHasDifferentFallback() async throws {
        let artworkURL = try makeTemporaryPNG()
        defer { try? FileManager.default.removeItem(at: artworkURL.deletingLastPathComponent()) }

        let artworkLoader = MockArtworkLoader(artworkURL: artworkURL)
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: artworkLoader,
            nowPlayingCenter: FakeNowPlayingInfoCenter(),
            commandCenter: FakeRemoteCommandCenter()
        )

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                id: "track-1",
                title: "Track One",
                thumbPath: "/thumb/shared",
                fallbackThumbPath: "/thumb/album-1"
            )
        ))
        await waitUntil("first artwork load") { artworkLoader.requestCount == 1 }

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                id: "track-2",
                title: "Track Two",
                thumbPath: "/thumb/shared",
                fallbackThumbPath: "/thumb/album-2"
            )
        ))

        await waitUntil("second artwork load") { artworkLoader.requestCount == 2 }
    }

    func testBridgeUsesFallbackArtworkWhenTrackHasNoArtworkPath() {
        let artworkLoader = MockArtworkLoader()
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: artworkLoader,
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                thumbPath: nil,
                fallbackThumbPath: nil,
                fallbackRatingKey: nil
            )
        ))

        XCTAssertTrue(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork)
        XCTAssertEqual(artworkLoader.requestCount, 0)
    }

    func testBridgeDoesNotPublishGeneratedFallbackBeforeRealArtworkLoadWhenArtworkPathExists() {
        let artworkLoader = MockArtworkLoader(responseDelayNanoseconds: 200_000_000)
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: artworkLoader,
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                thumbPath: nil,
                fallbackThumbPath: "/thumb/album",
                fallbackRatingKey: "album-1"
            )
        ))

        XCTAssertNil(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork])
    }

    func testBridgeUsesCachedFallbackAlbumArtworkBeforeNetworkArtwork() async throws {
        let artworkURL = try makeTemporaryPNG()
        defer { try? FileManager.default.removeItem(at: artworkURL.deletingLastPathComponent()) }

        let artworkLoader = MockArtworkLoader(localArtworkURL: artworkURL)
        let nowPlayingCenter = FakeNowPlayingInfoCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: artworkLoader,
            nowPlayingCenter: nowPlayingCenter,
            commandCenter: FakeRemoteCommandCenter()
        )

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(
                id: "track-1",
                title: "Cut My Lip",
                albumRatingKey: "album-1",
                thumbPath: nil,
                fallbackThumbPath: "/thumb/album-1",
                fallbackRatingKey: "album-1"
            )
        ))

        XCTAssertNil(nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork])

        await waitUntil("cached fallback artwork load") {
            nowPlayingCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork
        }

        XCTAssertEqual(artworkLoader.localRequestCount, 1)
        XCTAssertEqual(artworkLoader.requestCount, 0)
    }

    func testInstallingRemoteCommandsRemovesPreviousHandlers() {
        let commandCenter = FakeRemoteCommandCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: MockArtworkLoader(),
            nowPlayingCenter: FakeNowPlayingInfoCenter(),
            commandCenter: commandCenter
        )

        bridge.installRemoteCommands(handlers: makeHandlers())
        XCTAssertEqual(commandCenter.play.handlerCount, 1)
        XCTAssertEqual(commandCenter.changeRepeat.handlerCount, 1)
        XCTAssertEqual(commandCenter.like.handlerCount, 1)

        bridge.installRemoteCommands(handlers: makeHandlers())

        XCTAssertEqual(commandCenter.play.handlerCount, 1)
        XCTAssertEqual(commandCenter.changeRepeat.handlerCount, 1)
        XCTAssertEqual(commandCenter.like.handlerCount, 1)
        XCTAssertEqual(commandCenter.play.removedTargetCount, 1)
        XCTAssertEqual(commandCenter.changeRepeat.removedTargetCount, 1)
        XCTAssertEqual(commandCenter.like.removedTargetCount, 1)
    }

    func testFeedbackCommandsRespectProviderCapabilities() {
        let commandCenter = FakeRemoteCommandCenter()
        let bridge = PlaybackNowPlayingBridge(
            artworkLoader: MockArtworkLoader(),
            nowPlayingCenter: FakeNowPlayingInfoCenter(),
            commandCenter: commandCenter
        )

        bridge.updateNowPlayingInfo(makeState(
            track: makeTrack(),
            canLike: true,
            canDislike: false
        ))

        XCTAssertTrue(commandCenter.like.isEnabled)
        XCTAssertFalse(commandCenter.dislike.isEnabled)
    }

    func testShuffleAndRepeatMappingUsesExactMediaPlayerModes() {
        XCTAssertEqual(PlaybackNowPlayingBridge.shuffleType(for: false), .off)
        XCTAssertEqual(PlaybackNowPlayingBridge.shuffleType(for: true), .items)
        XCTAssertFalse(PlaybackNowPlayingBridge.isShuffleEnabled(for: .off))
        XCTAssertTrue(PlaybackNowPlayingBridge.isShuffleEnabled(for: .items))
        XCTAssertTrue(PlaybackNowPlayingBridge.isShuffleEnabled(for: .collections))

        XCTAssertEqual(PlaybackNowPlayingBridge.repeatType(for: .off), .off)
        XCTAssertEqual(PlaybackNowPlayingBridge.repeatType(for: .all), .all)
        XCTAssertEqual(PlaybackNowPlayingBridge.repeatType(for: .one), .one)
        XCTAssertEqual(PlaybackNowPlayingBridge.repeatMode(for: .off), .off)
        XCTAssertEqual(PlaybackNowPlayingBridge.repeatMode(for: .all), .all)
        XCTAssertEqual(PlaybackNowPlayingBridge.repeatMode(for: .one), .one)
    }

    func testRemoteSeekRejectsPreviousTrackEventsAtAnyTrackAge() {
        for trackAge: TimeInterval in [2.3, 131] {
            XCTAssertFalse(PlaybackNowPlayingBridge.shouldRejectRemoteSeekAsStale(
                trackAge: trackAge, eventTimestamp: 299.9, nowTimestamp: 300
            ))
            XCTAssertTrue(PlaybackNowPlayingBridge.shouldRejectRemoteSeekAsStale(
                trackAge: trackAge, eventTimestamp: 300 - trackAge - 1, nowTimestamp: 300
            ))
        }
    }

    private func makeTrack(
        id: String = "track-1",
        title: String = "Track Name",
        albumRatingKey: String? = "album-1",
        thumbPath: String? = "/thumb/track",
        fallbackThumbPath: String? = "/thumb/album",
        fallbackRatingKey: String? = "album-1",
        sourceCompositeKey: String = "plex://server/library"
    ) -> Track {
        Track(
            id: id,
            key: "/library/metadata/\(id)",
            title: title,
            artistName: "Track Artist",
            albumArtistName: "Album Artist",
            albumName: "Album Name",
            albumRatingKey: albumRatingKey,
            artistRatingKey: "artist-1",
            trackNumber: 4,
            discNumber: 1,
            duration: 180,
            thumbPath: thumbPath,
            fallbackThumbPath: fallbackThumbPath,
            fallbackRatingKey: fallbackRatingKey,
            genres: ["Electronic"],
            sourceCompositeKey: sourceCompositeKey
        )
    }

    private func makeState(
        track: Track?,
        playbackState: PlaybackState = .playing,
        currentTime: TimeInterval = 0,
        duration: TimeInterval = 180,
        queueIndex: Int = 0,
        queueCount: Int = 1,
        isShuffleEnabled: Bool = false,
        repeatMode: RepeatMode = .off,
        isLiked: Bool = false,
        isDisliked: Bool = false,
        canLike: Bool = true,
        canDislike: Bool = true,
        canPlay: Bool = false,
        canPause: Bool = true,
        canSkipForward: Bool = true,
        canSkipBackward: Bool = true,
        canSeek: Bool = true,
        canToggleShuffle: Bool = true,
        canCycleRepeatMode: Bool = true
    ) -> PlaybackNowPlayingState {
        PlaybackNowPlayingState(
            track: track,
            playbackState: playbackState,
            currentTime: currentTime,
            duration: duration,
            queueIndex: queueIndex,
            queueCount: queueCount,
            isShuffleEnabled: isShuffleEnabled,
            repeatMode: repeatMode,
            isLiked: isLiked,
            isDisliked: isDisliked,
            canLike: canLike,
            canDislike: canDislike,
            canPlay: canPlay,
            canPause: canPause,
            canSkipForward: canSkipForward,
            canSkipBackward: canSkipBackward,
            canSeek: canSeek,
            canToggleShuffle: canToggleShuffle,
            canCycleRepeatMode: canCycleRepeatMode,
            canScan: canSeek && playbackState == .playing
        )
    }

    private func makeHandlers() -> PlaybackNowPlayingCommandHandlers {
        PlaybackNowPlayingCommandHandlers(
            play: {},
            pause: {},
            toggle: {},
            next: {},
            previous: {},
            seek: { _ in },
            beginScanning: { _ in },
            endScanning: {},
            setRepeatMode: { _ in },
            setShuffleEnabled: { _ in },
            rateLike: { .success },
            rateDislike: { .success },
            currentTime: { 0 },
            trackAge: { 0 },
            shouldAcceptSkip: { true }
        )
    }

    private func makeTemporaryPNG() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("artwork.png")
        let data = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/p9sAAAAASUVORK5CYII=")!
        try data.write(to: url)
        return url
    }

    private func makePlatformImage() -> PlatformImage {
        #if canImport(UIKit)
        return UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        #elseif canImport(AppKit)
        return NSImage(size: NSSize(width: 8, height: 8))
        #endif
    }

    private func waitUntil(
        _ description: String,
        timeout: TimeInterval = 2,
        condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Timed out waiting for \(description)")
    }
}

private final class MockArtworkLoader: ArtworkLoaderProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _artworkURL: URL?
    private var _localArtworkURL: URL?
    private let _synchronouslyCachedImage: ArtworkResolvedImage?
    private let responseDelayNanoseconds: UInt64
    private var _requestCount = 0
    private var _localRequestCount = 0

    init(
        artworkURL: URL? = nil,
        localArtworkURL: URL? = nil,
        synchronouslyCachedImage: ArtworkResolvedImage? = nil,
        responseDelayNanoseconds: UInt64 = 0
    ) {
        self._artworkURL = artworkURL
        self._localArtworkURL = localArtworkURL
        self._synchronouslyCachedImage = synchronouslyCachedImage
        self.responseDelayNanoseconds = responseDelayNanoseconds
    }

    var artworkURL: URL? {
        get { locked { _artworkURL } }
        set { locked { _artworkURL = newValue } }
    }

    var requestCount: Int {
        locked { _requestCount }
    }

    var localRequestCount: Int {
        locked { _localRequestCount }
    }

    func synchronouslyCachedImage(for request: ArtworkRequest) -> ArtworkResolvedImage? {
        _synchronouslyCachedImage
    }

    func resolve(
        _ request: ArtworkRequest,
        policy: ArtworkResolutionPolicy
    ) async -> ArtworkImageResolutionOutcome {
        if responseDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: responseDelayNanoseconds)
        }
        let url = locked { () -> URL? in
            if policy == .cachedOnly {
                _localRequestCount += 1
                return _localArtworkURL
            }
            _requestCount += 1
            return _artworkURL
        }
        guard let url else { return .unavailable(.noArtworkURL) }
        let imageRequest = ArtworkImageRequest.resized(
            url: url,
            size: request.tier.rawValue,
            priority: request.priority.nukePriority
        )
        guard let image = try? await ImagePipeline.shared.image(for: imageRequest) else {
            return .unavailable(.imageLoadFailed(url))
        }
        return .resolved(ArtworkResolvedImage(
            url: url,
            image: image,
            blurCacheKey: request.stableBlurCacheKey,
            identityKey: request.stableIdentityKey
        ))
    }

    func invalidateURLCache() async {}

    @MainActor
    func clearCaches() async throws {}

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class FakeNowPlayingInfoCenter: PlaybackNowPlayingInfoCenter {
    var nowPlayingInfo: [String: Any]? {
        didSet {
            guard let rate = nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double else { return }
            publishedPlaybackRates.append(rate)
        }
    }
    var playbackState: MPNowPlayingPlaybackState = .unknown
    private(set) var publishedPlaybackRates: [Double] = []
}

private class FakeRemoteCommand: PlaybackRemoteCommand {
    var isEnabled = false
    private var nextToken = 0
    private var handlers: [Int: (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus] = [:]
    private(set) var removedTargetCount = 0

    var handlerCount: Int {
        handlers.count
    }

    @discardableResult
    func addTarget(handler: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) -> Any {
        nextToken += 1
        handlers[nextToken] = handler
        return nextToken
    }

    func removeTarget(_ target: Any) {
        guard let token = target as? Int else { return }
        if handlers.removeValue(forKey: token) != nil {
            removedTargetCount += 1
        }
    }
}

private final class FakeFeedbackCommand: FakeRemoteCommand, PlaybackFeedbackCommand {
    var isActive = false
}

private final class FakeChangeShuffleModeCommand: FakeRemoteCommand, PlaybackChangeShuffleModeCommand {
    var currentShuffleType: MPShuffleType = .off
}

private final class FakeChangeRepeatModeCommand: FakeRemoteCommand, PlaybackChangeRepeatModeCommand {
    var currentRepeatType: MPRepeatType = .off
}

private final class FakeRemoteCommandCenter: PlaybackRemoteCommandCenter {
    let play = FakeRemoteCommand()
    let pause = FakeRemoteCommand()
    let togglePlayPause = FakeRemoteCommand()
    let nextTrack = FakeRemoteCommand()
    let previousTrack = FakeRemoteCommand()
    let changePlaybackPosition = FakeRemoteCommand()
    let seekForward = FakeRemoteCommand()
    let seekBackward = FakeRemoteCommand()
    let changeRepeat = FakeChangeRepeatModeCommand()
    let changeShuffle = FakeChangeShuffleModeCommand()
    let like = FakeFeedbackCommand()
    let dislike = FakeFeedbackCommand()

    var playCommand: PlaybackRemoteCommand { play }
    var pauseCommand: PlaybackRemoteCommand { pause }
    var togglePlayPauseCommand: PlaybackRemoteCommand { togglePlayPause }
    var nextTrackCommand: PlaybackRemoteCommand { nextTrack }
    var previousTrackCommand: PlaybackRemoteCommand { previousTrack }
    var changePlaybackPositionCommand: PlaybackRemoteCommand { changePlaybackPosition }
    var seekForwardCommand: PlaybackRemoteCommand { seekForward }
    var seekBackwardCommand: PlaybackRemoteCommand { seekBackward }
    var changeRepeatModeCommand: PlaybackChangeRepeatModeCommand { changeRepeat }
    var changeShuffleModeCommand: PlaybackChangeShuffleModeCommand { changeShuffle }
    var likeCommand: PlaybackFeedbackCommand { like }
    var dislikeCommand: PlaybackFeedbackCommand { dislike }
}
