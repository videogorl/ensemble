@testable import EnsembleCore
import XCTest

final class SmartShuffleTests: XCTestCase {
    private typealias Song = SmartShuffle.Song

    private func song(
        _ id: String,
        album: String? = nil,
        artist: String? = nil,
        genres: Set<String> = [],
        bpm: Double? = nil,
        key: (Int, SmartMixKey.Mode)? = nil,
        neighbours: [String: Double] = [:]
    ) -> Song {
        Song(
            id: id,
            album: album ?? "album-\(id)",
            artist: artist ?? "artist-\(id)",
            genres: genres,
            profile: SmartShuffleProfile(bpm: bpm, key: key.map { SmartMixKey(tonic: $0.0, mode: $0.1, confidence: 1) }),
            neighbours: neighbours
        )
    }

    /// Each row: the song playing, the song that should follow it, and the one that should not.
    func testTheCloserSongFollows() {
        let cMajor = (0, SmartMixKey.Mode.major)
        let rows: [(name: String, lead: Song, closer: Song, farther: Song)] = [
            ("tempo", song("lead", bpm: 120), song("a", bpm: 122), song("b", bpm: 150)),
            ("half time is the same tempo", song("lead", bpm: 120), song("a", bpm: 61), song("b", bpm: 95)),
            ("key", song("lead", key: cMajor), song("a", key: (9, .minor)), song("b", key: (1, .major))),
            ("genre", song("lead", genres: ["Folk"]), song("a", genres: ["Folk", "Pop"]), song("b", genres: ["Rap"])),
            ("a source's neighbour", song("lead", neighbours: ["a": 0.1]), song("a"), song("b")),
            ("the nearer neighbour", song("lead", neighbours: ["a": 0.1, "b": 0.4]), song("a"), song("b")),
            ("analysis over genre", song("lead", genres: ["Folk"], bpm: 120, key: cMajor),
             song("a", genres: ["Rap"], bpm: 120, key: cMajor), song("b", genres: ["Folk"], bpm: 150, key: (1, .major))),
            ("another album over a perfect match", song("lead", album: "x", artist: "x", bpm: 120, key: cMajor),
             song("a", bpm: 150, key: (1, .major)), song("b", album: "x", artist: "x", bpm: 120, key: cMajor)),
            ("another artist over a perfect match", song("lead", artist: "x", bpm: 120, key: cMajor),
             song("a", bpm: 150, key: (1, .major)), song("b", artist: "x", bpm: 120, key: cMajor)),
            ("an unknown song over a known mismatch", song("lead", bpm: 120, key: cMajor), song("a"), song("b", bpm: 150, key: (1, .major))),
        ]

        var generator = SystemRandomNumberGenerator()
        for row in rows {
            for _ in 0 ..< 20 {
                let ordered = SmartShuffle.order([row.farther, row.closer], after: row.lead, song: { $0 }, using: &generator)
                XCTAssertEqual(ordered.map(\.id), ["a", "b"], row.name)
            }
        }
    }

    func testEverySongIsKeptOnceIncludingRepeats() {
        var generator = SystemRandomNumberGenerator()
        let songs = (0 ..< 300).map { index in
            song("\(index % 250)", bpm: index.isMultiple(of: 3) ? Double(80 + index % 90) : nil, neighbours: ["\((index + 7) % 250)": 0.2])
        }
        let ordered = SmartShuffle.order(songs, song: { $0 }, using: &generator)
        XCTAssertEqual(ordered.map(\.id).sorted(), songs.map(\.id).sorted())
        XCTAssertNotEqual(ordered.map(\.id), SmartShuffle.order(songs, song: { $0 }, using: &generator).map(\.id))
    }

    func testProfilesKeepOnlyTrustedAnalysisAndSurviveRelaunch() throws {
        func analysis(beatConfidence: Double, keyConfidence: Double) -> SmartMixAnalysis {
            let key = SmartMixKey(tonic: 2, mode: .minor, confidence: keyConfidence)
            return SmartMixAnalysis(
                leadingSilence: 0, trailingSilence: 0, analyzedDuration: 200,
                beatGrid: SmartMixBeatGrid(beatTimes: [0, 0.5], firstDownbeatIndex: 0, bpm: 120, confidence: beatConfidence, barConfidence: 0),
                keys: SmartMixKeys(opening: key, main: key, ending: key)
            )
        }
        let rough = SmartShuffleProfile(analysis(beatConfidence: 0.4, keyConfidence: 0.2))
        XCTAssertEqual(rough.bpm, 120, "a tempo too rough to beat-match still sorts")
        XCTAssertEqual(rough.key?.tonic, 2)
        XCTAssertTrue(SmartShuffleProfile(analysis(beatConfidence: 0.1, keyConfidence: 0.01)).isEmpty)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("SmartShuffleTests-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: file) }
        SmartShuffleProfileStore(fileURL: file).record(rough, for: "track")
        XCTAssertEqual(SmartShuffleProfileStore(fileURL: file).all(), ["track": rough])
    }

    func testNeighboursSurviveRelaunchPerSource() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SmartShuffleTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SmartShuffleNeighbourStore(directory: directory)
        await store.record(["2": 0.25], for: "1", sourceKey: "plex:a:b:1")
        await store.record([:], for: "3", sourceKey: "plex:a:b:1")
        await store.save()

        let reopened = SmartShuffleNeighbourStore(directory: directory)
        let saved = await reopened.neighbours(of: ["1", "3", "4"], sourceKey: "plex:a:b:1")
        XCTAssertEqual(saved, ["1": ["2": 0.25], "3": [:]], "a track with no neighbours is not asked about again")
        let other = await reopened.neighbours(of: ["1"], sourceKey: "plex:a:b:2")
        XCTAssertTrue(other.isEmpty)
    }
}
