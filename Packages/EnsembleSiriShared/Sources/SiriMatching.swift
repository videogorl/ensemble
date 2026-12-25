import Foundation

/// Shared App Group and index filenames used by the app, Core, and Siri extension.
public enum SiriSharedConstants {
    public static let appGroupIdentifier = "group.com.videogorl.ensemble"
    public static let indexFilename = "siri-media-index.json"
    public static let pendingPlaybackFilename = "siri-pending-playback.json"
    public static let pendingAffinityFilename = "siri-pending-affinity.json"
    public static let pendingAddToPlaylistFilename = "siri-pending-addtoplaylist.json"
    public static let darwinNotificationName = "com.videogorl.ensemble.siri.pendingPlayback"
    public static let darwinAffinityNotificationName = "com.videogorl.ensemble.siri.pendingAffinity"
    public static let darwinAddToPlaylistNotificationName = "com.videogorl.ensemble.siri.pendingAddToPlaylist"
}

/// Normalizes spoken Siri phrases and indexed media titles into comparable strings.
public enum SiriPhraseNormalizer {
    private static let nonLatinText = try? NSRegularExpression(
        pattern: #"[\p{L}\p{M}\p{N}&&[^\p{sc=Latin}\p{sc=Common}\p{sc=Inherited}]]"#
    )

    public static let appNameSuffixes = [" ensemble music", " ensemble"]
    public static let trailingConnectorWords: Set<String> = ["on", "in", "using", "with"]
    public static let leadingMediaTypePrefixes = [
        "the playlist ",
        "playlist ",
        "the album ",
        "album ",
        "the artist ",
        "artist ",
        "the song ",
        "song ",
        "the track ",
        "track "
    ]
    public static let leadingPlaybackCommandPrefixes = [
        "shuffle "
    ]

    /// Applies only case, diacritic, punctuation, and whitespace normalization.
    /// Apostrophes vanish ("don't" and "dont" agree) and "&" reads as "and", so a title and what Siri heard compare equal.
    public static func basic(_ raw: String) -> String {
        let folded =
            raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: "['\u{2018}\u{2019}\u{02BC}`]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&", with: " and ")
        let includesNonLatinText =
            nonLatinText?.firstMatch(
                in: raw,
                range: NSRange(raw.startIndex..., in: raw)
            ) != nil
        let separators = includesNonLatinText ? #"[^\p{L}\p{M}\p{N} ]"# : "[^a-zA-Z0-9 ]"
        return
            folded
            .replacingOccurrences(of: separators, with: " ", options: .regularExpression)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    /// Optional-friendly basic normalization for Core repository fields.
    public static func basic(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return basic(raw)
    }

    /// Normalizes a user query for broad Siri lookup by removing app and media-type words.
    public static func normalized(_ raw: String) -> String {
        var candidate = basic(raw)
        for suffix in appNameSuffixes where candidate.hasSuffix(suffix) {
            candidate = String(candidate.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }

        candidate = trimTrailingConnectorWords(in: candidate)
        candidate = strippingLeadingPlaybackCommandPrefix(from: candidate)
        candidate = strippingLeadingMediaTypePrefix(from: candidate)
        return candidate
    }

    /// Returns all useful query forms for matching Siri requests against stored media names.
    public static func queryVariants(for raw: String?) -> [String] {
        guard let raw else { return [] }
        let base = basic(raw)
        guard !base.isEmpty else { return [] }

        var variants = Set<String>()

        func insertVariants(for candidate: String) {
            variants.insert(candidate)

            let commandStripped = strippingLeadingPlaybackCommandPrefix(from: candidate)
            variants.insert(commandStripped)
            variants.insert(strippingLeadingMediaTypePrefix(from: candidate))
            variants.insert(strippingLeadingMediaTypePrefix(from: commandStripped))
            variants.insert(strippingPossessiveAndTrailingMediaType(from: candidate))
        }

        insertVariants(for: base)

        let trimmedBase = trimTrailingConnectorWords(in: base)
        insertVariants(for: trimmedBase)

        for suffix in appNameSuffixes where base.hasSuffix(suffix) {
            let trimmed = base.dropLast(suffix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let phraseWithoutConnector = trimTrailingConnectorWords(in: trimmed)
            insertVariants(for: phraseWithoutConnector)
        }

        return variants
            .filter { !$0.isEmpty }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count {
                    return lhs.count < rhs.count
                }
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            }
    }

    /// Returns the shortest usable query variant, which is generally best for UI labels.
    public static func bestQueryVariant(for raw: String?) -> String? {
        queryVariants(for: raw).first
    }

    public static func trimTrailingConnectorWords(in value: String) -> String {
        var tokens = value.split(separator: " ").map(String.init)
        while let last = tokens.last, trailingConnectorWords.contains(last) {
            tokens.removeLast()
        }
        return tokens.joined(separator: " ")
    }

    public static func strippingLeadingPlaybackCommandPrefix(from value: String) -> String {
        for prefix in leadingPlaybackCommandPrefixes where value.hasPrefix(prefix) {
            let stripped = value.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if leadingMediaTypePrefixes.contains(where: { stripped.hasPrefix($0) }) {
                return stripped
            }
        }
        return value
    }

    /// "shuffle my focus playlist" names the playlist "focus"; the stripped form is one more variant, never a replacement.
    public static func strippingPossessiveAndTrailingMediaType(from value: String) -> String {
        var tokens = value.split(separator: " ").map(String.init)
        if tokens.first == "shuffle", tokens.dropFirst().first == "my" { tokens.removeFirst() }
        if tokens.first == "my" { tokens.removeFirst() }
        if let last = tokens.last, tokens.count > 1, ["playlist", "album", "song", "track", "artist"].contains(last) {
            tokens.removeLast()
        }
        return tokens.joined(separator: " ")
    }

    public static func strippingLeadingMediaTypePrefix(from value: String) -> String {
        for prefix in leadingMediaTypePrefixes where value.hasPrefix(prefix) {
            let stripped = value.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                return stripped
            }
        }
        return value
    }
}

/// Scores normalized Siri queries against normalized media names.
public enum SiriMatchScorer {
    public static let prefixScore = 0.84
    public static let containmentScore = 0.7
    /// A title shorter than the request must be at least this share of the request's words to match by containment.
    public static let minimumContainedShare = 0.5

    /// Scores one normalized query against one normalized candidate.
    public static func scoreMatch(query: String, candidate: String) -> Double {
        guard !query.isEmpty, !candidate.isEmpty else { return 0 }
        if candidate == query { return 1.0 }
        // "&" reads as "and", which carries no title: a bare "and" matches only itself, never by containment or resemblance.
        if query == "and" || candidate == "and" { return 0 }
        // A request that is part of a longer title matches it ("Dark Side" is "The Dark Side of the Moon"). A short title
        // inside a longer request counts only when it is a real share of it: the one-word "Kim" is not "kim and jessie".
        if candidate.hasPrefix(query) { return prefixScore }
        if candidate.contains(query) { return containmentScore }
        let queryWords = query.split(separator: " ").count
        let candidateWords = candidate.split(separator: " ").count
        if Double(candidateWords) / Double(queryWords) >= minimumContainedShare {
            if query.hasPrefix(candidate + " ") { return prefixScore }
            if " \(query) ".contains(" \(candidate) ") { return containmentScore }
        }

        var score = 0.0
        let overlap = tokenOverlapScore(query: query, candidate: candidate)
        if overlap >= 0.67 {
            score = max(score, 0.45 + overlap * 0.35)
        }

        let fuzzySimilarity = normalizedEditSimilarity(lhs: query, rhs: candidate)
        if fuzzySimilarity >= 0.66 {
            score = max(score, 0.35 + fuzzySimilarity * 0.4)
        }

        return score
    }

    /// Scores multiple normalized query variants against one normalized candidate.
    public static func scoreMatch(queries: [String], candidate: String) -> Double {
        queries.reduce(0) { best, query in
            max(best, scoreMatch(query: query, candidate: candidate))
        }
    }

    /// Scores overlap based on shared query/candidate tokens.
    public static func tokenOverlapScore(query: String, candidate: String) -> Double {
        let queryTokens = Set(query.split(separator: " ").map(String.init))
        let candidateTokens = Set(candidate.split(separator: " ").map(String.init))
        guard !queryTokens.isEmpty, !candidateTokens.isEmpty else { return 0 }

        let overlap = queryTokens.intersection(candidateTokens).count
        let referenceCount = max(queryTokens.count, candidateTokens.count)
        return Double(overlap) / Double(referenceCount)
    }

    /// Uses edit-distance similarity so Siri transcript drift can still map to indexed entities.
    public static func normalizedEditSimilarity(lhs: String, rhs: String) -> Double {
        let lhsChars = Array(lhs)
        let rhsChars = Array(rhs)
        guard !lhsChars.isEmpty, !rhsChars.isEmpty else { return 0 }

        var previous = Array(0...rhsChars.count)
        for (lhsIndex, lhsChar) in lhsChars.enumerated() {
            var current = [lhsIndex + 1]
            current.reserveCapacity(rhsChars.count + 1)

            for (rhsIndex, rhsChar) in rhsChars.enumerated() {
                let insertion = current[rhsIndex] + 1
                let deletion = previous[rhsIndex + 1] + 1
                let substitution = previous[rhsIndex] + (lhsChar == rhsChar ? 0 : 1)
                current.append(min(insertion, deletion, substitution))
            }

            previous = current
        }

        let distance = previous.last ?? max(lhsChars.count, rhsChars.count)
        let normalizer = max(lhsChars.count, rhsChars.count)
        return 1 - (Double(distance) / Double(normalizer))
    }
}
