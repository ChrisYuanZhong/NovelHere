/// Where a chapter's paragraphs begin and end. A paragraph's "\n" belongs to it: the next
/// paragraph begins after it.
struct ParagraphIndex {
    /// Offsets where a paragraph begins, ascending; the first is 0.
    let starts: [Int]
    /// The text's UTF-16 length.
    let length: Int

    init(units: [UInt16]) {
        var starts = [0]
        for (index, unit) in units.enumerated() where unit == 0x0A && index + 1 < units.count {
            starts.append(index + 1)
        }
        self.starts = starts
        length = units.count
    }

    /// The start of the paragraph that holds `offset`.
    func start(containing offset: Int) -> Int {
        starts[max(indexOfStart(after: offset) - 1, 0)]
    }

    /// The end of the paragraph that holds `offset`: after its "\n", or the text's end.
    func end(containing offset: Int) -> Int {
        let index = indexOfStart(after: offset)
        return index < starts.count ? starts[index] : length
    }

    /// The indices in `starts` of the paragraphs `range` touches; none for an empty range.
    func indices(overlapping range: Range<Int>) -> Range<Int> {
        guard !range.isEmpty else { return 0..<0 }
        let first = max(indexOfStart(after: range.lowerBound) - 1, 0)
        return first..<max(indexOfStart(after: range.upperBound - 1), first)
    }

    /// The end of the paragraph whose start is `starts[index]`.
    func end(ofParagraphAt index: Int) -> Int {
        index + 1 < starts.count ? starts[index + 1] : length
    }

    /// The index in `starts` of the first start after `offset`.
    private func indexOfStart(after offset: Int) -> Int {
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
