import XCTest
@testable import EnsembleCore

/// Stats groups artists ignoring punctuation. Monday 2026-11-30 is "now".
extension StatsInsightsTests {
    func testTheArtistKeyIgnoresPunctuationButKeepsWordBreaksAndPunctuationOnlyNames() {
        let cases: [(String?, String?, sameArtist: Bool)] = [
            ("Panic At The Disco", "Panic! at the Disco", true),
            ("AC/DC", "ACDC", true),
            ("AC/DC", "AC DC", false), // a space is a word break and is kept
            ("Guns N' Roses", "Guns N Roses", true),
            ("Beyoncé", "BEYONCE", true),
            ("!!!", "", false), // a punctuation-only name keeps its own key and is not the empty name
            ("!!!", "???", false),
            ("!!!", "!!!", true),
        ]
        for (first, second, sameArtist) in cases {
            XCTAssertEqual(
                StatsArtistKey.key(first) == StatsArtistKey.key(second), sameArtist,
                "\(first ?? "nil") vs \(second ?? "nil")"
            )
        }
        XCTAssertEqual(StatsArtistKey.key(nil), "")
    }

    func testTwoSpellingsOfAnArtistAreOneArtistAndOneSongAndTheLongestHeardSpellingShows() async throws {
        let stats = try await makeService([
            listen("a", track: "t1", title: "Hallelujah", artist: "Panic At The Disco", album: "Pray", at: "2026-11-30T09:00", seconds: 600),
            listen("b", track: "t2", title: "Hallelujah", artist: "Panic! at the Disco", album: "Pray", at: "2026-11-30T10:00", seconds: 60),
            listen("c", track: "t3", title: "Other", artist: "Panic! at the Disco", album: "Pray", at: "2026-11-30T11:00", seconds: 120),
            listen("d", track: "t4", title: "Loud", artist: "!!!", album: "Strange Weather", at: "2026-11-30T12:00", seconds: 30),
            listen("e", track: "t5", title: "No Artist", artist: "", album: "Loose", at: "2026-11-30T13:00", seconds: 30),
        ])
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)

        let artists = snapshot.topArtists(by: .minutes)
        XCTAssertEqual(artists.map(\.title), ["Panic At The Disco", "!!!", "Unknown Artist"])
        XCTAssertEqual(artists.first?.seconds, 780)
        XCTAssertEqual(artists.count, 3, "!!! stays its own artist and does not merge with the empty name")

        // One song by the two spellings, with its title, album and time added up and the louder spelling shown.
        let songs = snapshot.topSongs(by: .minutes)
        XCTAssertEqual(songs.filter { $0.title == "Hallelujah" }.count, 1)
        let song = try XCTUnwrap(songs.first { $0.title == "Hallelujah" })
        XCTAssertEqual(song.seconds, 660)
        XCTAssertEqual(song.subtitle, "Panic At The Disco")
        XCTAssertEqual(snapshot.songCount, 4)

        // And one album.
        XCTAssertEqual(snapshot.topAlbums(by: .minutes).filter { $0.title == "Pray" }.count, 1)
    }
}
