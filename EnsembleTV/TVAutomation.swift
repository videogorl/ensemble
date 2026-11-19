#if DEBUG
import EnsembleCore
import Foundation

/// Debug-only launch options for scripted runs without a Plex sign-in.
///
/// - `-EnsembleTVSeedQueue YES`: plays three generated tone files as a local queue.
/// - `-EnsembleTVOpenNowPlaying YES`: opens Now Playing at launch, whatever is playing.
enum TVAutomation {
    @MainActor static var didRun = false
    static var seedsQueue: Bool { UserDefaults.standard.bool(forKey: "EnsembleTVSeedQueue") }
    static var opensNowPlaying: Bool { UserDefaults.standard.bool(forKey: "EnsembleTVOpenNowPlaying") }

    /// Three 3-minute local tracks. Each is a slow arpeggio, quiet enough to leave running.
    static func seededTracks() -> [Track] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("EnsembleTVSeed", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let titles = ["Sample Track One", "Sample Track Two", "Sample Track Three"]
        return titles.enumerated().map { index, title in
            let url = directory.appendingPathComponent("seed-\(index + 1).wav")
            if !FileManager.default.fileExists(atPath: url.path) {
                try? tone(rootHz: 220 * pow(1.122, Double(index)), seconds: 180).write(to: url)
            }
            return Track(
                id: "seed-\(index + 1)", key: "/seed/\(index + 1)", title: title,
                artistName: "Ensemble Test", albumArtistName: "Ensemble Test", albumName: "Seeded Queue",
                trackNumber: index + 1, duration: 180, localFilePath: url.path,
                // A Plex source key, so the track carries Plex capabilities (visualizer, favorites).
                sourceCompositeKey: MusicSourceIdentifier(type: .plex, accountId: "seed", serverId: "seed", libraryId: "1").compositeKey
            )
        }
    }

    /// 16-bit mono PCM WAV at 22.05 kHz.
    private static func tone(rootHz: Double, seconds: Int) -> Data {
        let rate = 22_050
        let count = rate * seconds
        let ratios = [1.0, 1.25, 1.5, 2.0]
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(rate)
            let note = Int(t * 2) % ratios.count
            let envelope = max(0, 1 - (t * 2).truncatingRemainder(dividingBy: 1))
            samples[i] = Int16(sin(2 * .pi * rootHz * ratios[note] * t) * envelope * 0.12 * Double(Int16.max))
        }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + count * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(count * 2))
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
#endif
