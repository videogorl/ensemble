#if canImport(FoundationEssentials)
import FoundationEssentials
#else
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
#endif

public enum EnsembleText {
    @TaskLocal public static var localeIdentifier: String?

    static var usesTurkicCasing: Bool {
        if let localeIdentifier { return isTurkic(localeIdentifier) }
        #if canImport(Darwin)
        return isTurkic(Locale.current.identifier)
        #else
        return false
        #endif
    }

    private static func isTurkic(_ localeIdentifier: String) -> Bool {
        let language = localeIdentifier.prefix(while: { $0 != "-" && $0 != "_" && $0 != "@" }).lowercased()
        return language == "tr" || language == "az"
    }

    public static func folded(_ value: String, widthInsensitive: Bool = true) -> String {
        fold(value, widthInsensitive: widthInsensitive, turkic: usesTurkicCasing)
    }

    static func fold(_ value: String, widthInsensitive: Bool, turkic: Bool, straightenQuotes: Bool = false) -> String {
        let input = value.unicodeScalars
        var output = String.UnicodeScalarView()
        output.reserveCapacity(value.utf8.count)
        var index = input.startIndex

        while index < input.endIndex {
            var key = input[index].value
            input.formIndex(after: &index)
            if straightenQuotes, (0x2018...0x201D).contains(key),
                index == input.endIndex || !isExtending(input[index].value)
            {
                switch key {
                case 0x2018, 0x2019: key = 0x27
                case 0x201C, 0x201D: key = 0x22
                default: break
                }
            }
            let replacement = key < 0x80 ? nil : mapping(for: key, widthInsensitive: widthInsensitive, turkic: turkic)
            let foldedBase: UInt32
            if turkic, key == 0x49 {
                foldedBase = 0x131
            } else if (0x41...0x5A).contains(key) {
                foldedBase = key + 0x20
            } else {
                foldedBase = replacement?.last ?? key
            }
            let outputStart = output.endIndex

            if turkic, foldedBase == 0x131, index < input.endIndex, input[index] == "\u{307}",
                (widthInsensitive ? FoldingData.dotBases : FoldingData.dotBasesNarrow).contains(key)
            {
                output.append("i")
                input.formIndex(after: &index)
            } else if let replacement {
                for scalar in replacement { output.append(Unicode.Scalar(scalar)!) }
            } else {
                output.append(Unicode.Scalar(foldedBase)!)
            }

            guard key != 0, index < input.endIndex, isExtending(input[index].value) else { continue }
            let overrides = widthInsensitive ? FoldingData.extendOverrides : FoldingData.extendOverridesNarrow
            let override = overrides.first { $0 >> 2 == key }.map { $0 & 3 }

            if override == 1 || (override == nil && foldedBase < 0x510) {
                repeat {
                    input.formIndex(after: &index)
                } while index < input.endIndex && isExtending(input[index].value)
                continue
            }

            var remainingCapacity = 64 - (replacement?.count ?? 1)
            if override == 2 || (override == nil && replacement == nil), input[index].value < 0x510 {
                input.formIndex(after: &index)
            }

            var marks: [Unicode.Scalar] = []
            while remainingCapacity > 0, index < input.endIndex, isExtending(input[index].value) {
                let mark = input[index]
                if let decomposition = lookup(
                    mark.value, FoldingData.markKeys, FoldingData.markOffsets, FoldingData.markScalars)
                {
                    guard decomposition.count <= remainingCapacity else { break }
                    marks.append(contentsOf: decomposition.map { Unicode.Scalar($0)! })
                    remainingCapacity -= decomposition.count
                } else {
                    marks.append(mark)
                    remainingCapacity -= 1
                }
                input.formIndex(after: &index)
            }

            guard !marks.isEmpty else { continue }
            if isExtending(foldedBase) {
                var markStart = output.endIndex
                while markStart > outputStart {
                    let previous = output.index(before: markStart)
                    guard isExtending(output[previous].value) else { break }
                    markStart = previous
                }
                if markStart < output.endIndex {
                    marks.insert(contentsOf: output[markStart...], at: 0)
                    output.removeSubrange(markStart...)
                }
            }

            let firstNonzero =
                marks.firstIndex { $0.properties.canonicalCombiningClass.rawValue != 0 } ?? marks.endIndex
            output.append(contentsOf: marks[..<firstNonzero])
            output.append(contentsOf: marks[firstNonzero...].sorted(by: combiningClassPrecedes))
        }

        return String(output)
    }

    public static func decomposedFilePath(_ path: String) -> String {
        guard path.utf8.contains(where: { $0 >= 0x80 }) else { return path }
        var result = String.UnicodeScalarView()
        result.reserveCapacity(path.utf8.count)
        var combining: [Unicode.Scalar] = []

        func append(_ scalar: Unicode.Scalar) {
            if scalar.properties.canonicalCombiningClass.rawValue == 0 {
                if !combining.isEmpty {
                    result.append(contentsOf: combining.sorted(by: combiningClassPrecedes))
                    combining.removeAll(keepingCapacity: true)
                }
                result.append(scalar)
            } else {
                combining.append(scalar)
            }
        }

        for scalar in path.unicodeScalars {
            let key = scalar.value
            if (0xAC00...0xD7A3).contains(key) {
                let syllable = key - 0xAC00
                append(Unicode.Scalar(0x1100 + syllable / 588)!)
                append(Unicode.Scalar(0x1161 + syllable % 588 / 28)!)
                let trailing = syllable % 28
                if trailing != 0 { append(Unicode.Scalar(0x11A7 + trailing)!) }
            } else if key >= 0x80,
                let decomposition = lookup(
                    key, FoldingData.fileSystemKeys, FoldingData.fileSystemOffsets, FoldingData.fileSystemScalars)
            {
                for component in decomposition { append(Unicode.Scalar(component)!) }
            } else {
                append(scalar)
            }
        }
        result.append(contentsOf: combining.sorted(by: combiningClassPrecedes))
        return String(result)
    }

    private static func combiningClassPrecedes(_ lhs: Unicode.Scalar, _ rhs: Unicode.Scalar) -> Bool {
        lhs.properties.canonicalCombiningClass < rhs.properties.canonicalCombiningClass
    }

    public static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200B, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            return true
        default:
            return false
        }
    }

    public static func trimmed(_ value: String) -> String {
        let scalars = value.unicodeScalars
        var lower = scalars.startIndex
        var upper = scalars.endIndex
        while lower < upper, isWhitespace(scalars[lower]) { scalars.formIndex(after: &lower) }
        while lower < upper {
            let previous = scalars.index(before: upper)
            guard isWhitespace(scalars[previous]) else { break }
            upper = previous
        }
        return String(scalars[lower..<upper])
    }

    public static func roundedSeconds(_ duration: Double) -> Int64? {
        guard duration > 0 else { return nil }
        return Int64(exactly: duration.rounded())
    }

    private typealias FoldingData = EnsembleFoldingData

    private static func mapping(for key: UInt32, widthInsensitive: Bool, turkic: Bool) -> ArraySlice<UInt32>? {
        if !widthInsensitive {
            if turkic,
                let override = lookup(
                    key, FoldingData.turkicWidthKeys, FoldingData.turkicWidthOffsets, FoldingData.turkicWidthScalars)
            {
                return override
            }
            if let override = lookup(key, FoldingData.widthKeys, FoldingData.widthOffsets, FoldingData.widthScalars) {
                return override.first == key && override.count == 1 ? nil : override
            }
        }
        if turkic,
            let override = lookup(key, FoldingData.turkicKeys, FoldingData.turkicOffsets, FoldingData.turkicScalars)
        {
            return override
        }
        return lookup(key, FoldingData.foldKeys, FoldingData.foldOffsets, FoldingData.foldScalars)
    }

    private static func lookup(
        _ key: UInt32, _ keys: [UInt32], _ offsets: [UInt16], _ scalars: [UInt32]
    ) -> ArraySlice<UInt32>? {
        let index = lowerBound(key, in: keys)
        guard index < keys.count, keys[index] == key else { return nil }
        return scalars[Int(offsets[index])..<Int(offsets[index + 1])]
    }

    private static func lowerBound(_ key: UInt32, in keys: [UInt32]) -> Int {
        var lower = 0
        var upper = keys.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if keys[middle] < key { lower = middle + 1 } else { upper = middle }
        }
        return lower
    }

    static func isIndexingLetter(_ scalar: Unicode.Scalar) -> Bool {
        contains(scalar.value, in: FoldingData.indexingLetterRanges)
    }

    static func isArtistLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
        contains(scalar.value, in: FoldingData.artistLetterAndNumberRanges)
    }

    private static func isExtending(_ key: UInt32) -> Bool {
        key >= 0x300 && contains(key, in: FoldingData.markRanges)
    }

    private static func contains(_ key: UInt32, in ranges: [UInt32]) -> Bool {
        let index = lowerBound(key, in: ranges)
        return index % 2 == 1 || (index < ranges.count && ranges[index] == key)
    }
}
