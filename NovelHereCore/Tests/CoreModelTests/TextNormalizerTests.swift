import Testing
import CoreModel

@Suite struct TextNormalizerTests {
    @Test func trimsCollapsesAndDropsEmptyParagraphs() {
        let raw = "　　第一段  内容\t很多   空格  \r\n\r\n\n  \n　　第二段\u{00A0}内容"
        #expect(TextNormalizer.normalize(raw).scalarValues == "第一段 内容 很多 空格\n第二段 内容".scalarValues)
    }

    @Test func recognizesEveryLineBreakForm() {
        let raw = "a\rb\r\nc\u{2028}d\u{2029}e\u{0B}f\u{0C}g\u{85}h"
        #expect(TextNormalizer.normalize(raw) == "a\nb\nc\nd\ne\nf\ng\nh")
    }

    @Test func joinsParagraphSequences() {
        let paragraphs = ["  a  b ", "", "   ", "c\nd", "\u{3000}e"]
        #expect(TextNormalizer.normalize(paragraphs: paragraphs) == "a b\nc\nd\ne")
        #expect(TextNormalizer.normalize(paragraphs: [String]()) == "")
        #expect(TextNormalizer.normalize(paragraphs: "x \n y".split(separator: "\n")) == "x\ny")
        #expect(TextNormalizer.normalize(" \n\t\n") == "")
    }

    @Test func composesToNFC() {
        #expect(TextNormalizer.normalize("e\u{301}cole").scalarValues == [0xE9, 0x63, 0x6F, 0x6C, 0x65])
        // CJK compatibility ideograph -> unified ideograph.
        #expect(TextNormalizer.normalize("\u{F900}").scalarValues == [0x8C48])
    }

    @Test func removesControlsBOMAndZeroWidthSpaceButKeepsJoiners() {
        #expect(TextNormalizer.normalize("\u{FEFF}a\u{200B}b\u{0}c\u{7F}d").scalarValues == "abcd".scalarValues)
        // Dropped characters do not stop whitespace from collapsing.
        #expect(TextNormalizer.normalize("a \u{200B} b").scalarValues == "a b".scalarValues)
        let family = "👨\u{200D}👩\u{200D}👧"
        #expect(TextNormalizer.normalize(family).scalarValues == family.scalarValues)
    }

    /// Soft hyphens mark where a word may break; without them search and the voices see the
    /// whole word. The offsets of the text around them carry over.
    @Test func removesSoftHyphens() {
        #expect(TextNormalizer.normalize("won\u{AD}der\u{AD}ful \u{AD} day") == "wonderful day")
        #expect(TextNormalizer.normalizeLine("Hy\u{AD}phen") == "Hyphen")
        let normalized = TextNormalizer.normalizeWithOffsets("in\u{AD}for\u{AD}ma\u{AD}tion")
        #expect(normalized.text == "information")
        #expect(normalized.range(forSourceRange: 0..<14) == 0..<11)
        #expect(normalized.offset(forSourceOffset: 3) == 2)
    }

    @Test func keepsAttachmentPlaceholders() {
        #expect(TextNormalizer.normalize(" \u{FFFC} \n text").scalarValues == "\u{FFFC}\ntext".scalarValues)
    }

    @Test func normalizeLineTreatsLineBreaksAsSpaces() {
        #expect(TextNormalizer.normalizeLine(" 第一章 \r\n  开始\t了 ") == "第一章 开始 了")
        #expect(TextNormalizer.normalizeLine("\n") == "")
    }

    @Test func isNormalizedComparesCodeUnits() {
        #expect(TextNormalizer.isNormalized("a b\nc"))
        #expect(TextNormalizer.isNormalized(""))
        for bad in ["a  b", " a", "a ", "a\n\nb", "a\n", "\na", "a\tb", "e\u{301}", "a\u{3000}b"] {
            #expect(!TextNormalizer.isNormalized(bad), "\(bad.scalarValues)")
        }
    }

    @Test func normalizingIsIdempotentOnRandomInput() {
        var rng = SplitMix64(seed: 0xB00C)
        let alphabet = ["a", "B", "中", "文", "。", "😀", "e\u{301}", "\u{FFFC}", " ", "  ", "\t", "\u{3000}",
                        "\n", "\r\n", "\r", "\u{200B}", "\u{FEFF}", "\u{A0}", "\u{2028}", "\u{1}"]
        for _ in 0..<500 {
            let raw = randomText(from: alphabet, maxPieces: 60, using: &rng)
            let once = TextNormalizer.normalize(raw)
            #expect(TextNormalizer.isNormalized(once), "\(raw.scalarValues)")

            let units = Array(once.utf16)
            #expect(units.first != 0x0A && units.last != 0x0A)
            for (index, unit) in units.enumerated() where unit == 0x20 || unit == 0x0A {
                // No separator is doubled, and no space touches a paragraph edge.
                #expect(index > 0 && index + 1 < units.count)
                if index > 0 && index + 1 < units.count {
                    #expect(units[index - 1] != 0x20 && units[index - 1] != 0x0A)
                    #expect(units[index + 1] != 0x20 && units[index + 1] != 0x0A)
                }
            }
            #expect(!units.contains { [0x09, 0x0D, 0x3000, 0xA0, 0x200B, 0xFEFF, 0x01].contains($0) })
            #expect(TextNormalizer.normalizeWithOffsets(raw).text.scalarValues == once.scalarValues)
        }
    }

    // MARK: - Offsets

    @Test func mapsSourceOffsetsAndRanges() {
        //         0         1         2         3
        //         012345678901234567890123456 7890123
        let raw = "  Hello   world \n\n  second\u{3000}line  "
        let result = TextNormalizer.normalizeWithOffsets(raw)
        #expect(result.text == "Hello world\nsecond line")
        #expect(result.sourceLength == 33)

        #expect(result.offset(forSourceOffset: 0) == 0)
        #expect(result.offset(forSourceOffset: 2) == 0)
        #expect(result.offset(forSourceOffset: 7) == 6)   // dropped spaces -> next kept character
        #expect(result.offset(forSourceOffset: 10) == 6)
        #expect(result.offset(forSourceOffset: 15) == 12)
        #expect(result.offset(forSourceOffset: 20) == 12)
        #expect(result.offset(forSourceOffset: 27) == 19)
        #expect(result.offset(forSourceOffset: 31) == 23)
        #expect(result.offset(forSourceOffset: 33) == 23)
        #expect(result.offset(forSourceOffset: -4) == 0)   // clamped
        #expect(result.offset(forSourceOffset: 999) == 23)

        #expect(result.range(forSourceRange: 2..<7) == 0..<5)
        #expect(result.range(forSourceRange: 0..<10) == 0..<5)     // surrounding spaces are not included
        #expect(result.range(forSourceRange: 7..<15) == 6..<11)
        #expect(result.range(forSourceRange: 7..<18) == 6..<11)    // nor a trailing paragraph break
        #expect(result.range(forSourceRange: 10..<26) == 6..<18)
        #expect(result.range(forSourceRange: 15..<20) == 12..<12)  // whitespace only -> empty
        #expect(result.range(forSourceRange: 0..<33) == 0..<23)
    }

    @Test func mapsOffsetsAcrossSurrogatesAndComposition() {
        let emoji = TextNormalizer.normalizeWithOffsets(" 😀 a")
        #expect(emoji.text == "😀 a")
        #expect(emoji.offset(forSourceOffset: 1) == 0)
        #expect(emoji.offset(forSourceOffset: 3) == 3)
        #expect(emoji.range(forSourceRange: 1..<3) == 0..<2)

        let composed = TextNormalizer.normalizeWithOffsets("e\u{301}  x\u{FFFC}")
        #expect(composed.text.scalarValues == [0xE9, 0x20, 0x78, 0xFFFC])
        #expect(composed.range(forSourceRange: 0..<2) == 0..<1)
        #expect(composed.offset(forSourceOffset: 4) == 2)
        #expect(composed.offset(forSourceOffset: 5) == 3)
        #expect(composed.range(forSourceRange: 4..<6) == 2..<4)

        // A cluster NFC makes longer (U+0344 is two scalars) maps no offset into the
        // surrogate pair after it.
        let source = "\u{1F600}\u{0344}\u{200D}\u{1F468}\u{0BC6} x"
        let longer = TextNormalizer.normalizeWithOffsets(source)
        let units = Array(longer.text.utf16)
        let sourceUnits = Array(source.utf16)
        for offset in 0...source.utf16.count where offset == sourceUnits.count || !UTF16.isTrailSurrogate(sourceUnits[offset]) {
            for mapped in [longer.offset(forSourceOffset: offset), longer.range(forSourceRange: 0..<offset).upperBound] {
                #expect(mapped == units.count || !UTF16.isTrailSurrogate(units[mapped]), "source offset \(offset)")
            }
        }
    }

    @Test func offsetsPointAtTheSameCharacterOnRandomInput() {
        var rng = SplitMix64(seed: 0x0FF5E7)
        let kept = ["a", "b", "中", "😀", "\u{FFFC}", "，"]
        let dropped = [" ", "\t", "\n", "\r", "\u{3000}", "\u{200B}"]
        let droppedUnits = Set(dropped.flatMap { Array($0.utf16) })
        for _ in 0..<300 {
            let raw = randomText(from: kept + dropped, maxPieces: 50, using: &rng)
            let result = TextNormalizer.normalizeWithOffsets(raw)
            let source = Array(raw.utf16)
            let target = Array(result.text.utf16)
            #expect(result.sourceLength == source.count)
            #expect(result.range(forSourceRange: 0..<source.count) == 0..<target.count)

            var previous = 0
            for index in 0...source.count {
                let mapped = result.offset(forSourceOffset: index)
                #expect(mapped >= previous)
                previous = mapped
                if index < source.count && !droppedUnits.contains(source[index]) {
                    #expect(mapped < target.count && target[mapped] == source[index], "\(raw.scalarValues) @\(index)")
                    #expect(result.range(forSourceRange: index..<index + 1) == mapped..<mapped + 1)
                }
            }
        }
    }
}
