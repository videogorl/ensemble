#!/usr/bin/env swift
import Foundation

let english = Locale(identifier: "en_US")
let turkish = Locale(identifier: "tr_TR")
let azeri = Locale(identifier: "az_AZ")
let standard: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
let preserveWidth = standard.subtracting(.widthInsensitive)
let letterOrNumber = try NSRegularExpression(pattern: #"\A[\p{L}\p{N}]\z"#)

func scalars(_ value: String) -> [UInt32] {
    value.unicodeScalars.map(\.value)
}

func folded(_ value: String, _ options: String.CompareOptions, _ locale: Locale) -> [UInt32] {
    scalars(value.folding(options: options, locale: locale))
}

func emit(_ name: String, _ rows: [(UInt32, [UInt32])]) {
    let keys = rows.map(\.0)
    let offsets = rows.reduce(into: [0]) { $0.append($0.last! + $1.1.count) }
    array("\(name)Keys", "UInt32", keys)
    array("\(name)Offsets", "UInt16", offsets.map(UInt32.init))
    array("\(name)Scalars", "UInt32", rows.flatMap(\.1))
}

func array(_ name: String, _ type: String, _ values: [UInt32]) {
    guard !values.isEmpty else {
        print("    static let \(name): [\(type)] = []")
        return
    }
    print("    static let \(name): [\(type)] = [")
    let suffix = values.count == 1 ? "" : ","
    for start in stride(from: 0, to: values.count, by: 12) {
        let row = values[start..<min(start + 12, values.count)]
        let literals = row.map { "0x" + String($0, radix: 16) }.joined(separator: ", ")
        print("        \(literals)\(suffix)")
    }
    print("    ]")
}

var full: [(UInt32, [UInt32])] = []
var widthOverrides: [(UInt32, [UInt32])] = []
var turkic: [(UInt32, [UInt32])] = []
var turkicWidthOverrides: [(UInt32, [UInt32])] = []
var marks: [UInt32] = []
var indexingLetters: [UInt32] = []
var artistLettersAndNumbers: [UInt32] = []
var markDecompositions: [(UInt32, [UInt32])] = []
var extendOverrides: [UInt32] = []
var extendOverridesNarrow: [UInt32] = []
var dotBases: [UInt32] = []
var dotBasesNarrow: [UInt32] = []
var fileSystemDecompositions: [(UInt32, [UInt32])] = []

for key in UInt32(0)...0x10FFFF {
    guard let scalar = Unicode.Scalar(key), scalar.properties.generalCategory != .unassigned else { continue }
    let value = String(scalar)
    if CharacterSet.letters.contains(scalar) { indexingLetters.append(key) }
    if letterOrNumber.firstMatch(in: value, range: NSRange(location: 0, length: value.utf16.count)) != nil {
        artistLettersAndNumbers.append(key)
    }
    if key >= 0x80, !(0xAC00...0xD7A3).contains(key), scalars(value.decomposedStringWithCanonicalMapping) != [key] {
        var buffer = [CChar](repeating: 0, count: 32)
        precondition((value as NSString).getFileSystemRepresentation(&buffer, maxLength: buffer.count))
        let decomposition = scalars(String(cString: buffer))
        if decomposition != [key] { fileSystemDecompositions.append((key, decomposition)) }
    }
    let broad = folded(value, standard, english)
    let narrow = folded(value, preserveWidth, english)
    let broadTurkic = folded(value, standard, turkish)
    let narrowTurkic = folded(value, preserveWidth, turkish)
    precondition(broadTurkic == folded(value, standard, azeri))
    precondition(narrowTurkic == folded(value, preserveWidth, azeri))

    if key >= 0x80, broad != [key] { full.append((key, broad)) }
    if narrow != broad { widthOverrides.append((key, narrow)) }
    if key >= 0x80, broadTurkic != broad { turkic.append((key, broadTurkic)) }
    if narrowTurkic != (narrow == broad ? broadTurkic : narrow) { turkicWidthOverrides.append((key, narrowTurkic)) }

    if folded("a" + value, standard, english) == [0x61] {
        marks.append(key)
        let tail = Array(folded("\u{510}" + value, standard, english).dropFirst())
        if tail != [key] { markDecompositions.append((key, tail)) }
    }

    for (options, result) in [(standard, broad), (preserveWidth, narrow)] {
        let policy: UInt32
        if key == 0 {
            policy = 0
        } else if folded(value + "\u{3099}", options, english) == result {
            policy = 1
        } else if folded(value + "\u{301}", options, english) == result {
            policy = 2
        } else {
            policy = 3
        }
        let expected: UInt32 = key == 0 ? 0 : (result.last! < 0x510 ? 1 : (result == [key] ? 2 : 3))
        if policy != expected {
            if options == standard {
                extendOverrides.append((key << 2) | policy)
            } else {
                extendOverridesNarrow.append((key << 2) | policy)
            }
        }
    }

    if broadTurkic == [0x131], folded(value + "\u{307}", standard, turkish) == [0x69] { dotBases.append(key) }
    if narrowTurkic == [0x131], folded(value + "\u{307}", preserveWidth, turkish) == [0x69] {
        dotBasesNarrow.append(key)
    }
}

func ranges(for values: [UInt32]) -> [UInt32] {
    var ranges: [UInt32] = []
    for value in values {
        if let last = ranges.last, value == last + 1 {
            ranges[ranges.count - 1] = value
        } else {
            ranges.append(contentsOf: [value, value])
        }
    }
    return ranges
}

print("enum EnsembleFoldingData {")
emit("fold", full)
emit("width", widthOverrides)
emit("turkic", turkic)
emit("turkicWidth", turkicWidthOverrides)
emit("mark", markDecompositions)
emit("fileSystem", fileSystemDecompositions)
array("markRanges", "UInt32", ranges(for: marks))
array("indexingLetterRanges", "UInt32", ranges(for: indexingLetters))
array("artistLetterAndNumberRanges", "UInt32", ranges(for: artistLettersAndNumbers))
array("extendOverrides", "UInt32", extendOverrides)
array("extendOverridesNarrow", "UInt32", extendOverridesNarrow)
array("dotBases", "UInt32", dotBases)
array("dotBasesNarrow", "UInt32", dotBasesNarrow)
print("}")
