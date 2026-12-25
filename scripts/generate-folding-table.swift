#!/usr/bin/env swift
import Foundation

let english = Locale(identifier: "en_US")
let turkish = Locale(identifier: "tr_TR")
let azeri = Locale(identifier: "az_AZ")
let standard: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

func scalars(_ value: String) -> [UInt32] {
    value.unicodeScalars.map(\.value)
}

func folded(_ value: String, _ locale: Locale) -> [UInt32] {
    scalars(value.folding(options: standard, locale: locale))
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
var turkic: [(UInt32, [UInt32])] = []
var marks: [UInt32] = []
var markDecompositions: [(UInt32, [UInt32])] = []
var extendOverrides: [UInt32] = []
var dotBases: [UInt32] = []

for key in UInt32(0)...0x10FFFF {
    guard let scalar = Unicode.Scalar(key), scalar.properties.generalCategory != .unassigned else { continue }
    let value = String(scalar)
    let replacement = folded(value, english)
    let turkicReplacement = folded(value, turkish)
    precondition(turkicReplacement == folded(value, azeri))

    if key >= 0x80, replacement != [key] { full.append((key, replacement)) }
    if key >= 0x80, turkicReplacement != replacement { turkic.append((key, turkicReplacement)) }

    if folded("a" + value, english) == [0x61] {
        marks.append(key)
        let tail = Array(folded("\u{510}" + value, english).dropFirst())
        if tail != [key] { markDecompositions.append((key, tail)) }
    }

    let policy: UInt32
    if key == 0 {
        policy = 0
    } else if folded(value + "\u{3099}", english) == replacement {
        policy = 1
    } else if folded(value + "\u{301}", english) == replacement {
        policy = 2
    } else {
        policy = 3
    }
    let expected: UInt32 = key == 0 ? 0 : (replacement.last! < 0x510 ? 1 : (replacement == [key] ? 2 : 3))
    if policy != expected { extendOverrides.append((key << 2) | policy) }

    if turkicReplacement == [0x131], folded(value + "\u{307}", turkish) == [0x69] { dotBases.append(key) }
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
emit("turkic", turkic)
emit("mark", markDecompositions)
array("markRanges", "UInt32", ranges(for: marks))
array("extendOverrides", "UInt32", extendOverrides)
array("dotBases", "UInt32", dotBases)
print("}")
