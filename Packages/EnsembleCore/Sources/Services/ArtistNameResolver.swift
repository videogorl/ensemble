import EnsembleDomain
import EnsemblePersistence
import Foundation

/// Folds a damaged artist spelling into the clean one it came from. Imported history sometimes holds a
/// name with U+FFFD where a character was lost ("Janelle Mon\u{FFFD}e"); it is the same artist as
/// "Janelle Monáe". A damaged name matches a clean name that has the same normalised form with U+FFFD
/// standing for any single character, and only when exactly one such clean artist exists. Stored rows are
/// never rewritten; Stats applies this when it groups.
struct ArtistNameResolver {
    private static let replacement: Character = "\u{FFFD}"
    /// Normalised clean names with their display spelling, by length (in characters).
    private let candidates: [Int: [String: String]]

    init<Names: Sequence>(names: Names) where Names.Element == String? {
        var candidates: [Int: [String: String]] = [:]
        for case let name? in names where !name.contains(Self.replacement) {
            guard let key = EnsembleMergeIdentity.normalizedArtist(name) else { continue }
            // Of several spellings sharing a key, the first in sort order is the one shown.
            let known = candidates[key.count]?[key]
            if known == nil || name < known! { candidates[key.count, default: [:]][key] = name }
        }
        self.candidates = candidates
    }

    /// The clean spelling a damaged `name` stands for, or `name` itself.
    func resolve(_ name: String?) -> String? {
        guard let name, name.contains(Self.replacement),
              let damaged = EnsembleMergeIdentity.normalizedArtist(name) else { return name }
        let matches = (candidates[damaged.count] ?? [:]).filter { key, _ in
            zip(key, damaged).allSatisfy { $1 == Self.replacement || $0 == $1 }
        }
        return matches.count == 1 ? matches.first?.value : name
    }

    func resolving(_ totals: [ListenTrackTotal]) -> [ListenTrackTotal] {
        totals.map { total in
            ListenTrackTotal(
                sourceCompositeKey: total.sourceCompositeKey, trackKey: total.trackKey, title: total.title,
                artistName: resolve(total.artistName), albumName: total.albumName, seconds: total.seconds, plays: total.plays
            )
        }
    }

    /// Groups with `artistName` among their values spelled by their clean artist.
    func resolving(_ groups: [ListenGroup]) -> [ListenGroup] {
        groups.map { group in
            guard let name = group.values["artistName"], let clean = resolve(name), clean != name else { return group }
            var values = group.values
            values["artistName"] = clean
            return ListenGroup(values: values, seconds: group.seconds, listens: group.listens, plays: group.plays)
        }
    }
}
