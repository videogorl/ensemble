import XCTest

@testable import EnsembleDomain

final class EnsembleFoldingTests: XCTestCase {
    func testFoldingPreservesScalarMappingsAndContext() {
        let cases: [(String, String)] = [
            ("Beyoncé · Straße · ﬃ · Ａ", "beyonce · strasse · ffi · a"),
            ("e\u{301}\u{323}", "e"),
            ("\u{10400}", "\u{10428}"),
            ("\u{5D0}\u{301}\u{316}", "\u{5D0}\u{316}"),
            ("\u{5D0}\u{5B9}\u{5B0}", "\u{5D0}\u{5B0}\u{5B9}"),
            ("ｶﾞ", "カﾞ"),
            ("\u{309A}\u{FF9F}", "\u{FF9F}\u{309A}"),
        ]

        EnsembleText.$localeIdentifier.withValue("en-US") {
            for (input, expected) in cases {
                XCTAssertEqual(Array(EnsembleText.folded(input).utf8), Array(expected.utf8), input)
            }
            XCTAssertEqual(EnsembleText.folded("ÉＰ", widthInsensitive: false), "eｐ")
            XCTAssertEqual(EnsembleText.folded("I İ I\u{307}"), "i i i")
        }
    }

    func testTurkishAndAzeriUseDotContext() {
        for locale in ["tr-TR", "az_AZ"] {
            EnsembleText.$localeIdentifier.withValue(locale) {
                XCTAssertEqual(EnsembleText.folded("I İ I\u{307} I\u{301}\u{307} Ｉ"), "ı ı i ı ı")
                XCTAssertEqual(EnsembleMergeIdentity.normalized("INDIE"), "ındıe")
            }
        }
    }
}
