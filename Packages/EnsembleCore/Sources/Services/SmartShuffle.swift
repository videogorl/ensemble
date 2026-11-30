import Foundation

/// What SmartMix analysis found that Smart Shuffle orders by. A value is present only when its analysis is trusted.
struct SmartShuffleProfile: Equatable, Sendable, Codable {
    /// Beat-grid confidence at which a tempo is right often enough to sort by (98% against Apple Music's tempos,
    /// counting half and double time), though not to beat-match by: that needs `SmartMixBeatGrid.isTrusted`.
    static let tempoConfidence = 0.3

    var bpm: Double?
    var key: SmartMixKey?

    init(bpm: Double? = nil, key: SmartMixKey? = nil) {
        self.bpm = bpm
        self.key = key
    }

    init(_ analysis: SmartMixAnalysis) {
        bpm = analysis.beatGrid.flatMap { $0.confidence >= Self.tempoConfidence && $0.bpm > 0 ? $0.bpm : nil }
        key = analysis.keys.flatMap { $0.main.isTrusted ? $0.main : nil }
    }

    var isEmpty: Bool { bpm == nil && key == nil }
}

/// Shuffle order in which neighbouring songs go together.
///
/// Each signal says how far apart two songs are, from 0 (a match) to 1 (a mismatch). A signal that is missing
/// for either song counts the same for every candidate, so songs a source knows nothing about are neither
/// favoured nor pushed to the end. Tuned on a 4,000-song library: `scripts/automix-lab/shuffle_sim.py`.
enum SmartShuffle {
    struct Song: Equatable, Sendable {
        var id: String
        var album: String?
        var artist: String?
        var genres: Set<String> = []
        var profile = SmartShuffleProfile()
        /// Songs a source calls similar to this one, by `id`, with its distance to each (0 is identical).
        /// One source's list per song: its own, or the one a copy of it on another source lends.
        var neighbours: [String: Double] = [:]
    }

    /// Random candidates weighed for each place, and how many of the last song's neighbours join them.
    static let sampleSize = 48
    static let neighbourSampleSize = 24

    static let tempoWeight = 2.0
    static let keyWeight = 1.5
    static let neighbourWeight = 1.5
    static let genreWeight = 1.0
    /// What a tempo, key or genre counts when either song lacks it.
    static let unknown = 0.5
    /// No match outweighs keeping an album or an artist apart.
    static let sameArtistPenalty = 6.0
    static let sameAlbumPenalty = 12.0
    /// Tempos this far apart, in octaves, are a full mismatch (about 19%).
    static let tempoMismatch = 0.25
    /// A neighbour at this distance is no closer than a song that is not a neighbour.
    static let farNeighbour = 0.45
    /// Random share of each choice, small against any real difference.
    static let jitter = 0.2

    /// A random order built as a chain: each song is the closest, of a random handful of those left and of the
    /// last song's neighbours, to the one before it. `lead` is the song already playing, which the first follows.
    static func order<Item>(
        _ items: [Item],
        after lead: Song? = nil,
        song: (Item) -> Song,
        using generator: inout some RandomNumberGenerator
    ) -> [Item] {
        var remaining = items.map { (item: $0, song: song($0)) }
        // Where each song is in `remaining`. A song queued twice keeps one entry, checked before use.
        var positions: [String: Int] = [:]
        positions.reserveCapacity(remaining.count)
        for (index, entry) in remaining.enumerated() { positions[entry.song.id] = index }
        func swap(_ first: Int, _ second: Int) {
            guard first != second else { return }
            remaining.swapAt(first, second)
            positions[remaining[first].song.id] = first
            positions[remaining[second].song.id] = second
        }

        var ordered: [Item] = []
        ordered.reserveCapacity(items.count)
        var previous = lead

        while !remaining.isEmpty {
            // A random sample moves to the front; the closest of it and of the neighbours is taken.
            let sampleCount = min(sampleSize, remaining.count)
            for index in 0 ..< sampleCount {
                swap(index, Int.random(in: index ..< remaining.count, using: &generator))
            }
            var best = 0
            if let previous {
                var candidates = Array(0 ..< sampleCount)
                if !previous.neighbours.isEmpty {
                    let nearby = previous.neighbours.keys.compactMap { id -> Int? in
                        guard let index = positions[id], index >= sampleCount, index < remaining.count,
                              remaining[index].song.id == id else { return nil }
                        return index
                    }
                    candidates += nearby.shuffled(using: &generator).prefix(neighbourSampleSize)
                }
                var bestDistance = Double.infinity
                for index in candidates {
                    let distance = distance(from: previous, to: remaining[index].song)
                        + Double.random(in: 0 ..< jitter, using: &generator)
                    if distance < bestDistance {
                        bestDistance = distance
                        best = index
                    }
                }
            }
            swap(best, remaining.count - 1)
            let next = remaining.removeLast()
            if positions[next.song.id] == remaining.count { positions[next.song.id] = nil }
            ordered.append(next.item)
            previous = next.song
        }
        return ordered
    }

    /// The songs a Smart Shuffle plays: all but the disliked ones, unless those are all there is.
    static func kept<Item>(_ items: [Item], isDisliked: (Item) -> Bool) -> [Item] {
        let kept = items.filter { !isDisliked($0) }
        return kept.isEmpty ? items : kept
    }

    static func distance(from first: Song, to second: Song) -> Double {
        var distance = 0.0
        if let album = first.album, album == second.album {
            distance += sameAlbumPenalty
        } else if let artist = first.artist, artist == second.artist {
            distance += sameArtistPenalty
        }

        if let firstBPM = first.profile.bpm, let secondBPM = second.profile.bpm {
            // Half and double time count as the same tempo.
            let octaves = abs(log2(secondBPM / firstBPM)).truncatingRemainder(dividingBy: 1)
            distance += tempoWeight * min(1, min(octaves, 1 - octaves) / tempoMismatch)
        } else {
            distance += tempoWeight * unknown
        }

        if let firstKey = first.profile.key, let secondKey = second.profile.key {
            distance += firstKey.clashes(with: secondKey) ? keyWeight : 0
        } else {
            distance += keyWeight * unknown
        }

        // A source lists only its closest songs, so a song off the list is unknown, not far.
        if let near = first.neighbours[second.id] ?? second.neighbours[first.id] {
            distance += neighbourWeight * min(1, max(0, near) / farNeighbour)
        } else {
            distance += neighbourWeight
        }

        if first.genres.isEmpty || second.genres.isEmpty {
            distance += genreWeight * unknown
        } else if first.genres.isDisjoint(with: second.genres) {
            distance += genreWeight
        }
        return distance
    }
}

/// Every analysed song's profile by track, in one file in Caches beside the analyses. The analyses themselves
/// are filed by audio file, so they cannot be found for a song whose file is not on the device.
final class SmartShuffleProfileStore: @unchecked Sendable {
    /// Above this the file is started again rather than grown without bound.
    static let maximumCount = 50_000

    private let fileURL: URL
    private let lock = NSLock()
    private var profiles: [String: SmartShuffleProfile]?

    init(
        fileURL: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SmartShuffleProfiles.plist")
    ) {
        self.fileURL = fileURL
    }

    func all() -> [String: SmartShuffleProfile] {
        lock.withLock { loaded() }
    }

    func record(_ profile: SmartShuffleProfile, for trackId: String) {
        let data: Data? = lock.withLock {
            var profiles = loaded()
            guard profiles[trackId] != profile, !(profile.isEmpty && profiles[trackId] == nil) else { return nil }
            if profiles.count >= Self.maximumCount { profiles.removeAll() }
            profiles[trackId] = profile.isEmpty ? nil : profile
            self.profiles = profiles
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            return try? encoder.encode(profiles)
        }
        guard let data else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            EnsembleLogger.debug("[SmartShuffle] Profiles not saved: \(type(of: error)) \((error as NSError).code)")
        }
    }

    /// A missing or unreadable file reads as nothing saved. Call with the lock held.
    private func loaded() -> [String: SmartShuffleProfile] {
        if let profiles { return profiles }
        let saved = (try? Data(contentsOf: fileURL))
            .flatMap { try? PropertyListDecoder().decode([String: SmartShuffleProfile].self, from: $0) } ?? [:]
        profiles = saved
        return saved
    }
}
