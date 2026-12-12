import CoreModel

/// Inline runs on their way into a `ChapterTextBuilder`, a run joined to the run of the same
/// kind that ends where it starts. Sources split text wherever any attribute changes (a red
/// stretch with a bold word in it comes as three pieces); the chapter gets one red run.
struct RunMerger {
    private var open: [ChapterContent.StyleRun.Kind: Range<Int>] = [:]

    /// Marks `kind` over `range` of the builder's raw text. True when that starts a run,
    /// false when it extends one (or the range is empty).
    @discardableResult
    mutating func mark(_ kind: ChapterContent.StyleRun.Kind, _ range: Range<Int>, in builder: inout ChapterTextBuilder) -> Bool {
        guard !range.isEmpty else { return false }
        if let current = open[kind], current.upperBound == range.lowerBound {
            open[kind] = current.lowerBound..<range.upperBound
            return false
        }
        if let current = open[kind] { builder.addRun(kind, range: current) }
        open[kind] = range
        return true
    }

    /// Hands every run still open to the builder.
    mutating func flush(into builder: inout ChapterTextBuilder) {
        for (kind, range) in open { builder.addRun(kind, range: range) }
        open = [:]
    }
}
