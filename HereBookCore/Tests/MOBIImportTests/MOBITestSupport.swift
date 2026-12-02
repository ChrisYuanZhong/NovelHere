import CoreModel
import Foundation
import Testing
@testable import MOBIImport

/// A seeded generator, so a failing mutation can be found again.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The fixtures, built once.
enum Fixtures {
    static let mobi6 = MOBI6Fixture.section().data()
    static let mobi6Uncompressed = MOBI6Fixture.section(options: TextRecordOptions(compression: .none, extraDataFlags: 0)).data()
    static let mobi6Huff = MOBI6Fixture.section(options: TextRecordOptions(compression: .huffCDIC, extraDataFlags: 0x3)).data()
    static let kf8 = KF8Fixture.section().data()
    static let combined = SectionWriter.combined(mobi6: MOBI6Fixture.section(), kf8: kf8Half())

    /// A combined file's KF8 half: no images of its own, and a first resource record that is
    /// none (as real combined files have it).
    static func kf8Half() -> SectionWriter {
        var half = KF8Fixture.section(images: [])
        half.firstImageElsewhere = true
        return half
    }

    static let all: [(name: String, data: Data)] = [
        ("MOBI 6", mobi6), ("MOBI 6 uncompressed", mobi6Uncompressed), ("MOBI 6 HUFF/CDIC", mobi6Huff),
        ("KF8", kf8), ("combined", combined),
    ]
}

func openBook(_ data: Data, preferKF8: Bool = true) throws -> MOBIBook {
    try MOBIBook(data: data, fallbackTitle: "Fallback", preferKF8: preferKF8)
}

func allChapters(_ book: MOBIBook) throws -> [ChapterContent] {
    try (0..<book.chapterCount).map { try book.chapter(at: $0) }
}

/// The record number in an `image:<record>` name.
func imageRecord(_ name: String?) -> Int? {
    guard let name, name.hasPrefix("image:") else { return nil }
    return Int(name.dropFirst(6))
}

/// The UTF-16 offset of `needle` in `text`.
func utf16Offset(of needle: String, in text: String) -> Int? {
    text.range(of: needle).map { text.utf16.distance(from: text.utf16.startIndex, to: $0.lowerBound) }
}

/// Windows-1252 bytes for text that has them (the tests' legacy-encoding fixture).
func windows1252(_ text: String) -> [UInt8] {
    let high: [UInt32: UInt8] = [
        0x20AC: 0x80, 0x201A: 0x82, 0x0192: 0x83, 0x201E: 0x84, 0x2026: 0x85, 0x2020: 0x86, 0x2021: 0x87,
        0x02C6: 0x88, 0x2030: 0x89, 0x0160: 0x8A, 0x2039: 0x8B, 0x0152: 0x8C, 0x017D: 0x8E, 0x2018: 0x91,
        0x2019: 0x92, 0x201C: 0x93, 0x201D: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97, 0x02DC: 0x98,
        0x2122: 0x99, 0x0161: 0x9A, 0x203A: 0x9B, 0x0153: 0x9C, 0x017E: 0x9E, 0x0178: 0x9F,
    ]
    return text.unicodeScalars.map { scalar in
        if scalar.value < 0x80 || (0xA0...0xFF).contains(scalar.value) { return UInt8(scalar.value) }
        return high[scalar.value] ?? UInt8(ascii: "?")
    }
}

extension ChapterContent {
    /// The runs of a kind, as the text they cover.
    func texts(of kind: StyleRun.Kind) -> [String] {
        styleRuns.filter { $0.kind == kind }.map { text.substring(utf16Range: $0.range).map(String.init) ?? "<bad range>" }
    }

    /// A run of the book's bold or italic overlaps a heading.
    var hasBoldOrItalicInAHeading: Bool {
        let headings = styleRuns.filter { if case .heading = $0.kind { true } else { false } }.map(\.range)
        return styleRuns.contains { run in
            (run.kind == .bold || run.kind == .italic) && headings.contains { $0.overlaps(run.range) }
        }
    }
}
