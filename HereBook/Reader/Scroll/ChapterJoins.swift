import ListeningContracts
import TXTImport

/// Which chapters of the book run on from the one before (PLAN 4.2: a TXT stretch over
/// 20,000 characters is cut into parts of about 6,000, so a file without headings is parts
/// from start to end). The scrolling reader reads them as one text: Scroll (Infinite) puts a
/// part under the one before as the next paragraph, with no chapter's room between them,
/// and Scroll keeps the parts of one stretch together as it keeps a chapter
/// (`stretch(containing:)`). Pages are unchanged: each part begins a page, as a chapter does.
/// EPUB chapters never run on.
struct ChapterJoins: Equatable {
    /// For each chapter, whether it runs on from the one before.
    private let continues: [Bool]
    /// For each chapter, the first and the last chapter of its stretch.
    private let firsts: [Int]
    private let lasts: [Int]

    /// The chapters of a book; nil, or a book that is not TXT, has none joined.
    init(_ book: BookRecord?) {
        guard let book else {
            self.init(continues: [])
            return
        }
        self.init(
            continues: book.format == .txt
                ? TXTBook.continuations(chapterCount: book.chapterCount, toc: book.toc)
                : Array(repeating: false, count: book.chapterCount))
    }

    init(continues: [Bool]) {
        self.continues = continues
        var firsts: [Int] = []
        for (index, continues) in continues.enumerated() {
            firsts.append(continues ? firsts.last ?? index : index)
        }
        var lasts = Array(repeating: 0, count: continues.count)
        for index in continues.indices.reversed() {
            lasts[index] = index + 1 < continues.count && continues[index + 1] ? lasts[index + 1] : index
        }
        self.firsts = firsts
        self.lasts = lasts
    }

    /// The chapters it knows: the book's count when it was made.
    var chapterCount: Int { continues.count }

    /// Chapter `index` runs on from chapter `index − 1`.
    func continuesPrevious(_ index: Int) -> Bool {
        continues.indices.contains(index) && continues[index]
    }

    /// The chapter and every chapter joined to it on either side; the chapter alone when it
    /// is not one this book has.
    func stretch(containing index: Int) -> ClosedRange<Int> {
        guard continues.indices.contains(index) else { return index...index }
        return firsts[index]...lasts[index]
    }
}
