import Foundation
import Testing
import CoreModel
@testable import EPUBImport

typealias RunKind = ChapterContent.StyleRun.Kind

/// Seeded generator, so the fuzz tests are reproducible (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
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

/// A document styled by one `<style>` element.
func styled(_ css: String, _ body: String) throws -> ConvertedDocument {
    try convert(xhtml(head: "<style>\(css)</style>", body: body))
}

extension ConvertedDocument {
    /// The kinds of the runs (headings aside) that cover all of the first `needle`.
    func kinds(at needle: String) -> [RunKind] {
        guard let range = text.utf16Range(of: needle) else { return [] }
        return styleRuns.filter {
            if case .heading = $0.kind { return false }
            return $0.range.lowerBound <= range.lowerBound && range.upperBound <= $0.range.upperBound
        }.map(\.kind)
    }

    /// The runs other than headings.
    var formattingRuns: [ChapterContent.StyleRun] {
        styleRuns.filter { if case .heading = $0.kind { false } else { true } }
    }

    func range(of needle: String) -> Range<Int>? { text.utf16Range(of: needle) }

    /// The text of each run of `kind`, in order.
    func texts(of kind: RunKind) -> [String] {
        styleRuns.filter { $0.kind == kind }.compactMap { text.substring(utf16Range: $0.range).map(String.init) }
    }
}

func color(_ hex: UInt32) -> RunKind { .color(ReaderColor(hex: hex)) }

/// The computed style of the last element of a path of (name, class) pairs under `css`.
func computedStyle(_ css: String, path: [(String, String?)], inline: String? = nil) -> CSSComputedStyle {
    var cascade = CSSCascade()
    cascade.add(CSSStyleSheet(text: css), name: nil) { _, _ in nil }
    var elements: [CSSElement] = []
    var style = CSSComputedStyle()
    var scratch: [Int] = []
    var budget = CSSCascade.matchBudget
    for (index, (name, className)) in path.enumerated() {
        var element = CSSElement(name: name, id: nil, classes: className.map { $0.split(separator: " ") } ?? [])
        element.isRoot = index == 0
        elements.append(element)
        let declarations = index == path.count - 1 ? inline.map(CSSDeclarationParser.parse) ?? [] : []
        style = CSSCascade.compute(
            parent: style, rootFontSize: CSSCascade.mediumFontSize, isBlock: false,
            userAgent: HTMLPresentation.userAgentDefaults(name), hints: [],
            matches: cascade.matches(elements, scratch: &scratch, budget: &budget), inline: declarations)
    }
    return style
}

/// Runs `body` on a thread with the 512 KB stack of Swift's cooperative pool, where the
/// importers run.
func onSmallStack<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        let thread = Thread { continuation.resume(returning: body()) }
        thread.stackSize = 512 * 1024
        thread.start()
    }
}
