import CoreModel
import Foundation

// What a long-press selects (PLAN 4.5 "long-press selects the sentence or paragraph"). The
// sentence is the listening side's own: `SentenceSplitter` over the same display text, and
// the same rule for an offset between sentences as `PreparedChapter.sentenceIndex(containing:)`,
// so 从这里朗读 on a selected sentence reads exactly that sentence first.
extension ChapterText {
    /// The sentence that holds `utf16Offset`; for an offset between sentences (a "\n") or
    /// past the last one, the next sentence or else the last. Nil for a chapter without
    /// sentences.
    public func sentenceRange(containing utf16Offset: Int) -> Range<Int>? {
        guard !sentences.isEmpty else { return nil }
        var low = 0
        var high = sentences.count
        // The first sentence that ends after the offset.
        while low < high {
            let middle = (low + high) / 2
            if sentences[middle].range.upperBound <= utf16Offset { low = middle + 1 } else { high = middle }
        }
        return sentences[min(low, sentences.count - 1)].range
    }

    /// The paragraph that holds `utf16Offset`, its "\n" left out (a "\n" belongs to the
    /// paragraph it ends). Offsets outside the text are taken to its nearest end.
    public func paragraphRange(containing utf16Offset: Int) -> Range<Int> {
        let offset = min(max(utf16Offset, 0), max(length - 1, 0))
        let start = paragraphs.start(containing: offset)
        var end = paragraphs.end(containing: offset)
        if end > start, (string.string as NSString).character(at: end - 1) == 0x0A { end -= 1 }
        return start..<end
    }
}
