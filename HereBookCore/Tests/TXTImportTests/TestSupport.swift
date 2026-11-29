import Foundation
import Testing
import CoreModel
@testable import TXTImport

/// Seeded generator so randomised tests are reproducible.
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
        url = FileManager.default.temporaryDirectory.appendingPathComponent("TXTImportTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ data: Data, named name: String = "book.txt") throws -> URL {
        let file = url.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }

    func write(_ text: String, named name: String = "book.txt") throws -> URL {
        try write(Data(text.utf8), named: name)
    }
}

extension TXTBook {
    /// Every chapter, in order.
    func allChapters() throws -> [ChapterContent] {
        try (0..<chapterCount).map { try chapter(at: $0) }
    }

    /// The whole book as one normalised text.
    func fullText() throws -> String {
        try allChapters().map(\.text).joined(separator: "\n")
    }
}

extension String {
    /// Exact comparison (String == treats canonically equivalent text as equal).
    func isIdentical(to other: String) -> Bool { utf16.elementsEqual(other.utf16) }
}

enum Sample {
    static let simplified = """
    《山海行》
    作者：青衫客

    第一章 风起云涌

    　　夜色深沉，少年站在山巅之上，望着远方的灯火。他知道，这一去便再也回不来了。
    　　“你真的要走吗？”身后传来一个声音。
    　　他没有回头，只是轻轻点了点头。这个世界很大，他想去看看。

    第二章 远行

    　　第二天清晨，他背起行囊，沿着河岸一路向东。我们的故事就从这里开始了，一个人不能没有梦想。
    　　镇上的人都说，朱镕和陶喆去了很远的地方，再也没有消息。
    """

    static let traditional = """
    《山海行》
    作者：青衫客

    第一章 風起雲湧

    　　夜色深沉，少年站在山巔之上，望著遠方的燈火。他知道，這一去便再也回不來了。
    　　「你真的要走嗎？」身後傳來一個聲音。
    　　他沒有回頭，只是輕輕點了點頭。這個世界很大，他想去看看。

    第二章 遠行

    　　第二天清晨，他背起行囊，沿著河岸一路向東。我們的故事就從這裡開始了，一個人不能沒有夢想。
    """

    static let english = "Chapter 1\r\nIt was a dark and stormy night; the rain fell in torrents.\r\n\r\nChapter 2\r\nMorning came slowly.\r\n"

    private static let sentences = [
        "夜色深沉，少年站在山巅之上，望着远方的灯火。",
        "他知道，这一去便再也回不来了。",
        "“你真的要走吗？”身后传来一个声音。",
        "他没有回头，只是轻轻点了点头。",
        "这个世界很大，他想去看看。",
        "风从山谷里吹上来，带着草木的清香。",
        "远处的钟声响了三下，城门缓缓打开。",
        "老人放下茶杯，叹了一口气：“年轻人，路还长着呢。”",
        "雨停了，石板路上映着零星的灯光。",
        "她笑了笑，没有说话，转身走进了人群。",
    ]

    /// Deterministic body paragraphs (no headings) of about `length` UTF-16 units in total.
    static func paragraphs(totalLength length: Int, seed: UInt64) -> [String] {
        var rng = SplitMix64(seed: seed)
        var result: [String] = []
        var total = 0
        while total < length {
            let count = Int.random(in: 1...6, using: &rng)
            let paragraph = (0..<count).map { _ in sentences.randomElement(using: &rng)! }.joined()
            result.append(paragraph)
            total += paragraph.utf16.count + 1
        }
        return result
    }

    /// A raw novel body the way TXT files look: full-width indentation and blank lines.
    static func rawBody(totalLength length: Int, seed: UInt64) -> String {
        paragraphs(totalLength: length, seed: seed).map { "　　\($0)\n" }.joined(separator: "\n")
    }
}
