import CoreModel
import Darwin
import Foundation
import Testing
import TXTImport
@testable import RichTextImport

/// Seeded generator so randomized tests are reproducible.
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

/// A scratch directory removed when the value goes away.
final class TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("RichTextImportTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ data: Data, named name: String) throws -> URL {
        let file = url.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }

    func write(_ text: String, named name: String) throws -> URL {
        try write(Data(text.utf8), named: name)
    }
}

extension BookSource {
    /// Every chapter, in order.
    func allChapters() throws -> [ChapterContent] {
        try (0..<chapterCount).map { try chapter(at: $0) }
    }

    /// The whole book as one text.
    func fullText() throws -> String {
        try allChapters().map(\.text).joined(separator: "\n")
    }
}

extension ChapterContent {
    /// The text a run covers.
    func text(of run: StyleRun) -> String {
        text.substring(utf16Range: run.range).map(String.init) ?? "<bad range>"
    }

    /// The runs of a kind, as the text they cover.
    func texts(of kind: StyleRun.Kind) -> [String] {
        styleRuns.filter { $0.kind == kind }.map(text(of:))
    }

    func kinds(covering needle: String) -> Set<StyleRun.Kind> {
        guard let range = text.utf16Range(of: needle) else { return [] }
        return Set(styleRuns.filter { $0.range.lowerBound <= range.lowerBound && $0.range.upperBound >= range.upperBound }.map(\.kind))
    }
}

extension String {
    /// UTF-16 range of the first occurrence of `needle`.
    func utf16Range(of needle: String) -> Range<Int>? {
        let range = (self as NSString).range(of: needle)
        return range.location == NSNotFound ? nil : range.location..<(range.location + range.length)
    }
}

/// What every book of this module promises, whatever its input: normalized chapter text,
/// runs and attachments inside it, a table of contents that points into the chapters.
func checkInvariants(_ book: some BookSource, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let chapters = try book.allChapters()
    for chapter in chapters {
        let length = chapter.text.utf16.count
        #expect(length > 0, sourceLocation: sourceLocation)
        #expect(TextNormalizer.isNormalized(chapter.text), sourceLocation: sourceLocation)
        let units = Array(chapter.text.utf16)
        var headings: [Range<Int>] = []
        for run in chapter.styleRuns {
            #expect(run.range.lowerBound >= 0 && run.range.upperBound <= length && !run.range.isEmpty, sourceLocation: sourceLocation)
            if case .heading(let level) = run.kind {
                #expect((1...6).contains(level), sourceLocation: sourceLocation)
                headings.append(run.range)
            }
        }
        for run in chapter.styleRuns {
            switch run.kind {
            case .textScale(let scale):
                #expect(ChapterContent.StyleRun.textScaleRange.contains(scale), sourceLocation: sourceLocation)
                #expect(abs(scale - 1) > ChapterContent.StyleRun.textScaleTolerance, sourceLocation: sourceLocation)
            case .bold, .italic:
                break
            default:
                continue
            }
            // Headings have the reader's own size and weight.
            #expect(!headings.contains { $0.overlaps(run.range) }, sourceLocation: sourceLocation)
        }
        for attachment in chapter.attachments {
            #expect(units.indices.contains(attachment.utf16Offset), sourceLocation: sourceLocation)
            if units.indices.contains(attachment.utf16Offset) {
                #expect(units[attachment.utf16Offset] == 0xFFFC, sourceLocation: sourceLocation)
            }
            #expect((try? book.resource(named: attachment.resourceName)) != nil, sourceLocation: sourceLocation)
        }
    }
    for entry in book.toc {
        #expect(chapters.indices.contains(entry.chapterIndex), sourceLocation: sourceLocation)
        if chapters.indices.contains(entry.chapterIndex) {
            #expect((0...chapters[entry.chapterIndex].text.utf16.count).contains(entry.utf16Offset), sourceLocation: sourceLocation)
        }
    }
    #expect(zip(book.toc, book.toc.dropFirst()).allSatisfy { $0.position <= $1.position }, sourceLocation: sourceLocation)
}

/// Builds small RTF documents. Text goes in as Swift strings: ASCII stays, RTF's special
/// characters are escaped, everything else becomes `\uN?` (or GBK bytes, `\'hh`, when asked).
enum RTF {
    static func document(
        _ body: String, codePage: Int? = nil, fonts: String = #"{\fonttbl{\f0\fswiss Helvetica;}{\f1\fnil\fcharset134 STSong;}}"#,
        colors: String = #"{\colortbl;\red0\green0\blue0;\red255\green0\blue0;\red51\green51\blue51;\red0\green0\blue200;}"#,
        info: String = ""
    ) -> String {
        let charset = codePage.map { #"\ansi\ansicpg\#($0)"# } ?? #"\ansi"#
        return #"{\rtf1\#(charset)\deff0"# + fonts + colors + info + "\n" + body + "\n}"
    }

    /// `text` with `\uN?` escapes for everything beyond ASCII.
    static func unicode(_ text: String) -> String {
        var result = ""
        for unit in text.utf16 {
            switch unit {
            case 0x5C: result += #"\\"#
            case 0x7B: result += #"\{"#
            case 0x7D: result += #"\}"#
            case 0x0A: result += #"\par "#
            case 0..<0x80: result.unicodeScalars.append(Unicode.Scalar(UInt8(unit)))
            default: result += #"\u\#(Int16(bitPattern: unit))?"#
            }
        }
        return result
    }

    /// `text` as GBK bytes in `\'hh` form (for documents in code page 936).
    static func gbk(_ text: String) -> String {
        guard let data = text.data(using: TextEncodings.gb18030) else { return "" }
        var result = ""
        for byte in data {
            switch byte {
            case 0x5C: result += #"\\"#
            case 0x7B: result += #"\{"#
            case 0x7D: result += #"\}"#
            case 0x0A: result += #"\par "#
            case 0..<0x80: result.unicodeScalars.append(Unicode.Scalar(byte))
            default: result += #"\'"# + String(byte, radix: 16)
            }
        }
        return result
    }

    /// `\uN?`: the UTF-16 unit N (signed, as RTF writes units above 0x7FFF), then `fallback`
    /// for readers that cannot show it.
    static func u(_ value: Int, fallback: String = "?") -> String {
        "\\" + "u" + String(value) + fallback
    }

    /// One plain body paragraph (12 pt, dark gray, indented).
    static func body(_ text: String) -> String {
        #"\pard\fi480\plain\f0\fs24\cf3 "# + unicode(text) + #"\par"# + "\n"
    }
}

enum Sample {
    private static let sentences = [
        "夜色深沉，少年站在山巅之上，望着远方的灯火。",
        "他知道，这一去便再也回不来了。",
        "“你真的要走吗？”身后传来一个声音。",
        "他没有回头，只是轻轻点了点头。",
        "这个世界很大，他想去看看。",
        "风从山谷里吹上来，带着草木的清香。",
        "The rain kept falling on the old stone bridge.",
        "Nobody in the village remembered the last dry summer.",
    ]

    /// Deterministic body paragraphs of about `length` UTF-16 units in total.
    static func paragraphs(totalLength length: Int, seed: UInt64) -> [String] {
        var rng = SplitMix64(seed: seed)
        var result: [String] = []
        var total = 0
        while total < length {
            let count = Int.random(in: 1...6, using: &rng)
            let paragraph = (0..<count).map { _ in sentences[Int.random(in: 0..<sentences.count, using: &rng)] }.joined()
            result.append(paragraph)
            total += paragraph.utf16.count + 1
        }
        return result
    }

    /// The smallest PNG: one transparent pixel.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==") ?? Data()

    static var pngDataURI: String { "data:image/png;base64," + png.base64EncodedString() }
}

/// Runs `body` and prints how long it took and the process's peak memory footprint so far
/// (the whole test process: a ceiling, not the import's own).
func measure<T>(_ label: String, bytes: Int, _ body: () throws -> T) throws -> T {
    let clock = ContinuousClock()
    var result: T?
    let elapsed = try clock.measure { result = try body() }
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    let peak = status == KERN_SUCCESS ? "\(info.ledger_phys_footprint_peak >> 20) MB peak" : "peak unknown"
    print("\(label): \(bytes >> 10) KB in \(elapsed), \(peak)")
    return try #require(result)
}
