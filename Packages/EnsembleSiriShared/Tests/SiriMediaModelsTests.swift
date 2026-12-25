import XCTest
@testable import EnsembleSiriShared

final class SiriMediaModelsTests: XCTestCase {
    func testPlaybackPayloadRoundTripEncodingDecoding() throws {
        let payload = SiriPlaybackRequestPayload(
            kind: .artist,
            entityID: "12345",
            sourceCompositeKey: "plex:account:server:library",
            displayName: "Billie Eilish"
        )

        let encoded = try SiriPlaybackActivityCodec.encode(payload)
        let decoded = try SiriPlaybackActivityCodec.decode(from: encoded)

        XCTAssertEqual(decoded, payload)
        XCTAssertEqual(decoded.schemaVersion, SiriPlaybackRequestPayload.currentSchemaVersion)
    }

    func testPlaybackPayloadUpdatingShufflePreservesIdentityAndSchema() {
        let payload = SiriPlaybackRequestPayload(
            schemaVersion: 0,
            kind: .album,
            entityID: "album-1",
            sourceCompositeKey: "plex:account:server:library",
            displayName: "Album",
            artistHint: "Artist",
            shuffle: false
        )

        let updated = payload.updatingShuffle(true)

        XCTAssertEqual(updated.schemaVersion, 0)
        XCTAssertEqual(updated.kind, payload.kind)
        XCTAssertEqual(updated.entityID, payload.entityID)
        XCTAssertEqual(updated.sourceCompositeKey, payload.sourceCompositeKey)
        XCTAssertEqual(updated.displayName, payload.displayName)
        XCTAssertEqual(updated.artistHint, payload.artistHint)
        XCTAssertEqual(updated.shuffle, true)
    }

    func testPlaybackUserInfoRoundTrip() throws {
        let payload = SiriPlaybackRequestPayload(
            kind: .playlist,
            entityID: "abc",
            sourceCompositeKey: "plex:account:server",
            displayName: "Music to get high to"
        )

        let userInfo = try SiriPlaybackActivityCodec.makeUserInfo(payload)
        let decoded = SiriPlaybackActivityCodec.payload(from: userInfo)

        XCTAssertEqual(decoded, payload)
    }

    func testInvalidPlaybackUserInfoReturnsNil() {
        let userInfo: [AnyHashable: Any] = [SiriPlaybackActivityCodec.payloadUserInfoKey: "invalid"]
        XCTAssertNil(SiriPlaybackActivityCodec.payload(from: userInfo))
    }

    func testPlaybackIntentFieldsExtractIdentifierAndQueryInFallbackOrder() {
        let titleFields = SiriPlaybackIntentFields(
            mediaItemTitle: "  Song Title  ",
            mediaItemIdentifier: "  payload-id  ",
            searchMediaName: "Search Title"
        )

        XCTAssertEqual(titleFields.normalizedIdentifier, "payload-id")
        XCTAssertEqual(titleFields.queryText, "Song Title")

        let genreFields = SiriPlaybackIntentFields(searchGenreName: "  Dream Pop  ")
        XCTAssertEqual(genreFields.queryText, "Dream Pop")

        let moodFields = SiriPlaybackIntentFields(searchMoodName: "  Focus  ")
        XCTAssertEqual(moodFields.queryText, "Focus")

        let albumFields = SiriPlaybackIntentFields(searchArtistName: "Björk", searchAlbumName: "Vespertine")
        XCTAssertEqual(albumFields.queryText, "Vespertine")
        XCTAssertEqual(albumFields.primaryKind(), .album)
        XCTAssertEqual(albumFields.artistHint, "Björk")
    }

    func testPlaybackIntentFieldsInferPrimaryKindFromHintsAndQuery() {
        XCTAssertEqual(
            SiriPlaybackIntentFields(searchKind: .album).primaryKind(fallbackQuery: "anything"),
            .album
        )
        XCTAssertEqual(
            SiriPlaybackIntentFields(searchArtistName: "Björk").primaryKind(),
            .artist
        )
        XCTAssertEqual(
            SiriPlaybackIntentFields(searchAlbumName: "Vespertine").primaryKind(),
            .album
        )
        XCTAssertEqual(
            SiriPlaybackIntentFields(searchMediaName: "Hunter", searchArtistName: "Björk").primaryKind(),
            .track
        )
        XCTAssertEqual(
            SiriPlaybackIntentFields().primaryKind(fallbackQuery: "shuffle the playlist Road Trip"),
            .playlist
        )
    }

    func testV1MediaIndexDecodesWithoutV2Fields() throws {
        let json = """
        {
          "schemaVersion": 1,
          "generatedAt": 0,
          "items": [
            {
              "kind": "album",
              "id": "42",
              "displayName": "Faedom",
              "sourceCompositeKey": "plex:account:server:library",
              "secondaryText": "Grimes",
              "trackCount": 12
            }
          ]
        }
        """.data(using: .utf8)!

        let index = try JSONDecoder().decode(SiriMediaIndex.self, from: json)

        XCTAssertEqual(index.schemaVersion, 1)
        XCTAssertEqual(index.items.first?.kind, .album)
        XCTAssertNil(index.items.first?.duration)
        XCTAssertNil(index.items.first?.genre)
        XCTAssertNil(index.items.first?.artworkCacheKey)
        XCTAssertNil(index.items.first?.artworkCacheType)
    }

    func testV2MediaIndexDecodesWithoutArtworkFields() throws {
        let json = """
        {
          "schemaVersion": 2,
          "generatedAt": 0,
          "items": [
            {
              "kind": "playlist",
              "id": "playlist-1",
              "displayName": "Music Video Ideas",
              "sourceCompositeKey": "plex:account:server",
              "trackCount": 42
            }
          ]
        }
        """.data(using: .utf8)!

        let index = try JSONDecoder().decode(SiriMediaIndex.self, from: json)

        XCTAssertEqual(index.schemaVersion, 2)
        XCTAssertEqual(index.items.first?.kind, .playlist)
        XCTAssertNil(index.items.first?.artworkPath)
        XCTAssertNil(index.items.first?.artworkCacheKey)
        XCTAssertNil(index.items.first?.artworkCacheType)
    }

    func testSourceScopedIdentifierComponentsRoundTrip() throws {
        let identifier = SystemMediaReference.sourceScopedIdentifier(
            kind: .album,
            id: "album-1",
            sourceCompositeKey: "plex://server.one/library"
        )

        let components = try XCTUnwrap(
            SystemMediaReference.components(fromSourceScopedIdentifier: identifier)
        )

        XCTAssertEqual(components.kind, .album)
        XCTAssertEqual(components.id, "album-1")
        XCTAssertEqual(components.sourceCompositeKey, "plex://server.one/library")
    }

    func testSpotlightIdentityStripsSharedPrefix() throws {
        let reference = SystemMediaReference(
            kind: .artist,
            id: "artist-1",
            sourceCompositeKey: "plex://server.one/library",
            displayName: "Artist"
        )

        let spotlightIdentifier = SystemMediaSpotlightIdentity.spotlightIdentifier(for: reference)

        XCTAssertEqual(
            SystemMediaSpotlightIdentity.sourceScopedIdentifier(fromSpotlightIdentifier: spotlightIdentifier),
            reference.sourceScopedIdentifier
        )
        XCTAssertNil(SystemMediaSpotlightIdentity.sourceScopedIdentifier(fromSpotlightIdentifier: reference.sourceScopedIdentifier))
    }

    /// A payload from an earlier build (no `kindIsUnspecified`) still decodes, and the flag survives re-encoding.
    func testPayloadWithoutTheUnspecifiedKindFlagDecodes() throws {
        let old = #"{"schemaVersion":1,"kind":"track","entityID":"Discovery","displayName":"Discovery"}"#
        let decoded = try JSONDecoder().decode(SiriPlaybackRequestPayload.self, from: Data(old.utf8))
        XCTAssertNil(decoded.kindIsUnspecified)
        XCTAssertNil(decoded.queueLocation)
        XCTAssertNil(decoded.repeatMode)
        let flagged = SiriPlaybackRequestPayload(kind: .track, entityID: "x", kindIsUnspecified: true).updatingShuffle(true)
        let roundTrip = try JSONDecoder().decode(SiriPlaybackRequestPayload.self, from: JSONEncoder().encode(flagged))
        XCTAssertEqual(roundTrip.kindIsUnspecified, true)
    }

    /// The live intent's queue location and repeat win where Siri named them; otherwise the payload keeps its own,
    /// and shuffle and the other fields survive. Log text carries the options only.
    func testPlaybackOptionsFollowTheLiveIntentWhereNamed() throws {
        let encoded = SiriPlaybackRequestPayload(
            kind: .album, entityID: "album-1", displayName: "Secret Title", shuffle: true,
            queueLocation: .later, repeatMode: .all
        )
        let cases: [(fields: SiriPlaybackIntentFields, location: SiriPlaybackQueueLocation?, repeatMode: SiriPlaybackRepeat?)] = [
            (SiriPlaybackIntentFields(), .later, .all),
            (SiriPlaybackIntentFields(queueLocation: .next), .next, .all),
            (SiriPlaybackIntentFields(queueLocation: .now, repeatMode: .one), .now, .one),
            (SiriPlaybackIntentFields(repeatMode: .off), .later, .off)
        ]
        for testCase in cases {
            let updated = encoded.updatingPlaybackOptions(from: testCase.fields)
            XCTAssertEqual(updated.queueLocation, testCase.location)
            XCTAssertEqual(updated.repeatMode, testCase.repeatMode)
            XCTAssertEqual(updated.shuffle, true)
            XCTAssertEqual(updated.entityID, "album-1")
            let roundTrip = try JSONDecoder().decode(SiriPlaybackRequestPayload.self, from: JSONEncoder().encode(updated))
            XCTAssertEqual(roundTrip, updated)
        }
        XCTAssertEqual(encoded.updatingShuffle(false).queueLocation, .later)
        XCTAssertEqual(
            SiriPlaybackRequestPayload(kind: .track, entityID: "x").playbackOptionsLogDescription,
            "location=now shuffle=false repeat=unchanged"
        )
        XCTAssertFalse(encoded.playbackOptionsLogDescription.contains("Secret"))
    }
}
