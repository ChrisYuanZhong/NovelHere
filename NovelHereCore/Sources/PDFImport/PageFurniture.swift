import Foundation

/// Running headers, footers and page numbers: what a printed page repeats around its text,
/// dropped before the text is reflowed (decision 71).
///
/// Only the two outermost lines in a band at the top and at the bottom of each page are
/// candidates. A candidate is dropped when it is a bare page number ("12", "xii", "- 12 -",
/// "第 12 页", "Page 3 of 9") standing apart from the text, smaller than it or in the same
/// place page after page (a numeral in the body's size with text close below it opens a
/// section), when the same line, with its digits masked, sits at the same
/// place on at least `maskedRepeats` other pages nearby and stands apart from the text or is
/// smaller than it (a running head with its page number), when the very same line sits
/// there on one other page nearby and stands apart from the text (a chapter title repeated
/// on the pages of a short chapter), or when it stands apart and other pages nearby have a
/// line standing apart in the same size at the same place (running heads that alternate:
/// the book's title on even pages, the chapter's on odd ones).
///
/// Whatever those rules say, a line inside the text block stays: running heads, footers
/// and page numbers sit in the margin, outside it. The block's edge on each side is where
/// body text begins on the pages nearby: the outermost line in the body's size that has
/// the next line close to it, is no page number and does not repeat. That
/// keeps the first and last lines of pages in books set with a blank line between
/// paragraphs (which stand apart, page after page, in the same place), headings in the
/// body's size that open pages, and numerals that open sections ("IV"). A line in the
/// body's size that stands apart is dropped for repeating only when the pages nearby show
/// the block's edge and the line is outside it: where every page opens with such a line
/// (a book of one-page chapters), it is taken for a heading. Lines larger than the body
/// text are never dropped for repeating: those are chapter headings that happen to open
/// pages ("Chapter 3", "Chapter 4"), not running heads.
enum PageFurniture {
    /// The bands, as a share of the page's height.
    static let bandShare = 0.15
    static let linesPerBand = 2
    /// Pages either side of a page within which a repeat counts.
    static let window = 12
    static let maskedRepeats = 3
    static let slotRepeats = 2
    /// A line this much larger than the body is no running head or page number.
    static let maxSizeRatio = 1.15
    /// A line this much smaller than the body is set apart by its size, as running heads
    /// often are.
    static let smallSizeRatio = 0.95
    /// The share of the pages nearby whose edge counts as the text block's: low, so that
    /// pages whose outermost body line stands apart (a paragraph's last line before a
    /// blank line), which give the next line in as their edge, do not move it.
    static let edgePercentile = 0.25

    enum Band: Hashable { case top, bottom }

    private struct Candidate {
        var page: Int
        var line: Int
        var band: Band
        /// Distance from the page's edge on the band's side.
        var offset: Double
        var height: Double
        var text: String
        var repeatKey: String
        var masked: String
        var size: Double
        var standsApart: Bool
        var outermost: Bool
    }

    /// The lines of each page that are running heads, footers or page numbers, as indices
    /// into `pages[i].lines`.
    static func furniture(in pages: [PDFPageText], bodySize: Double) -> [Set<Int>] {
        var candidates: [Candidate] = []
        for (pageIndex, page) in pages.enumerated() where page.height > 0 && !page.lines.isEmpty {
            // Top to bottom by position, whatever the reading order.
            let order = page.lines.indices.sorted { page.lines[$0].box.maxY > page.lines[$1].box.maxY }
            let topLimit = page.height * (1 - bandShare)
            let bottomLimit = page.height * bandShare
            var taken = Set<Int>()
            for (rank, lineIndex) in order.prefix(linesPerBand).enumerated() where page.lines[lineIndex].box.minY >= topLimit {
                let below = rank + 1 < order.count ? page.lines[order[rank + 1]].box.maxY : nil
                candidates.append(candidate(page: pageIndex, line: lineIndex, in: page, band: .top, neighbor: below, outermost: rank == 0))
                taken.insert(lineIndex)
            }
            let upward = Array(order.reversed())
            for (rank, lineIndex) in upward.prefix(linesPerBand).enumerated()
            where page.lines[lineIndex].box.maxY <= bottomLimit && !taken.contains(lineIndex) {
                let above = rank + 1 < upward.count ? page.lines[upward[rank + 1]].box.minY : nil
                candidates.append(candidate(page: pageIndex, line: lineIndex, in: page, band: .bottom, neighbor: above, outermost: rank == 0))
            }
        }

        // Candidates in page order, grouped; each group is searched only within the window.
        var byMasked: [String: [Int]] = [:]
        var byBand: [Band: [Int]] = [:]
        for (index, candidate) in candidates.enumerated() {
            byMasked["\(candidate.band)|\(candidate.masked)", default: []].append(index)
            byBand[candidate.band, default: []].append(index)
        }
        /// The members of a group (indices of `items`, in page order) within the window
        /// around a page.
        func nearby<Item>(_ group: [Int]?, of page: Int, in items: [Item], page pageOf: (Item) -> Int) -> ArraySlice<Int> {
            guard let group else { return [] }
            var low = 0
            var high = group.count
            while low < high {
                let middle = (low + high) / 2
                if pageOf(items[group[middle]]) < page - window { low = middle + 1 } else { high = middle }
            }
            var end = low
            while end < group.count, pageOf(items[group[end]]) <= page + window { end += 1 }
            return group[low..<end]
        }
        func nearby(_ group: [Int]?, of candidate: Candidate) -> ArraySlice<Int> {
            nearby(group, of: candidate.page, in: candidates) { $0.page }
        }

        // How often each candidate's line repeats nearby, at about the same place.
        var maskedPages = Array(repeating: Set<Int>(), count: candidates.count)
        var samePages = Array(repeating: Set<Int>(), count: candidates.count)
        for (index, candidate) in candidates.enumerated() {
            for otherIndex in nearby(byMasked["\(candidate.band)|\(candidate.masked)"], of: candidate) {
                let other = candidates[otherIndex]
                guard other.page != candidate.page, abs(other.offset - candidate.offset) <= max(4, candidate.height)
                else { continue }
                maskedPages[index].insert(other.page)
                if other.repeatKey == candidate.repeatKey { samePages[index].insert(other.page) }
            }
        }

        func bodySized(_ candidate: Candidate) -> Bool {
            bodySize <= 0 || candidate.size <= 0
                || (candidate.size >= bodySize * smallSizeRatio && candidate.size <= bodySize * maxSizeRatio)
        }

        // Where the text block begins on each page, by band: the outermost line of body text
        // there (in the body's size, the next line close to it, no page number, no repeat).
        var edges: [Band: [(page: Int, offset: Double)]] = [:]
        for (index, candidate) in candidates.enumerated() {
            guard bodySized(candidate), !candidate.standsApart, maskedPages[index].count < maskedRepeats,
                  !PageNumberPattern.matches(candidate.text)
            else { continue }
            if let last = edges[candidate.band]?.last, last.page == candidate.page {
                edges[candidate.band]![edges[candidate.band]!.count - 1].offset = min(last.offset, candidate.offset)
            } else {
                edges[candidate.band, default: []].append((candidate.page, candidate.offset))
            }
        }
        let edgeIndices = edges.mapValues { Array($0.indices) }
        /// The text block's edge on the band's side near a page, as a distance from the
        /// page's edge; nil when no page nearby shows it.
        func textEdge(_ band: Band, near page: Int) -> Double? {
            guard let bandEdges = edges[band] else { return nil }
            let offsets = nearby(edgeIndices[band], of: page, in: bandEdges) { $0.page }.map { bandEdges[$0].offset }
            return PageLayout.percentile(offsets, edgePercentile)
        }

        // Page association, as in Dedoc: compare rectos with rectos and versos
        // with versos. A single OCR edit is enough tolerance for long running
        // heads. Require two other isolated rows and keep changing chapter numbers.
        func noisyRepeat(_ candidate: Candidate) -> Bool {
            guard (10...100).contains(candidate.repeatKey.utf16.count) else { return false }
            var matches = 0
            for index in nearby(byBand[candidate.band], of: candidate) {
                let other = candidates[index]
                guard other.page != candidate.page, (other.page - candidate.page).isMultiple(of: 2),
                      pages[other.page].recognized, other.outermost, other.standsApart,
                      abs(other.offset - candidate.offset) <= max(4, candidate.height),
                      abs(other.repeatKey.utf16.count - candidate.repeatKey.utf16.count) <= 1,
                      oneEditApart(candidate.repeatKey, other.repeatKey) else { continue }
                matches += 1
                if matches >= slotRepeats { return true }
            }
            return false
        }

        var dropped = Array(repeating: Set<Int>(), count: pages.count)
        for (index, candidate) in candidates.enumerated() {
            let small = bodySize <= 0 || candidate.size <= 0 || candidate.size <= bodySize * maxSizeRatio
            guard small else { continue }
            // Inside the text block, give or take half a line: text, not furniture.
            let edge = textEdge(candidate.band, near: candidate.page)
            if let edge, candidate.offset > edge - max(candidate.height, 1) * 0.5 {
                continue
            }
            if PageNumberPattern.matches(candidate.text) {
                // In the body's size with text close to it, a number is text ("IV" over a
                // section), unless the place holds one page after page: page numbers sit
                // apart from the text.
                let isText = bodySized(candidate) && !candidate.standsApart && maskedPages[index].count < maskedRepeats
                if !isText { dropped[candidate.page].insert(candidate.line) }
                continue
            }
            // OCR estimates size from glyph bounds. Even adjacent lines of the same font
            // can differ enough to classify a repeated opening sentence as a small header.
            if pages[candidate.page].recognized && !candidate.standsApart { continue }
            // Smaller than the body, or standing apart in the margin, as running heads are. A
            // line in the body's size that stands apart where no page nearby shows the text
            // block's edge may as well be a heading opening each page: it stays.
            let smaller = bodySize > 0 && candidate.size > 0 && candidate.size < bodySize * smallSizeRatio
            // A scan can put the first body row just outside the margin band.
            // Require repeated, isolated text at the same height before using that
            // evidence alone. Keep varying chapter numbers on one-page chapters.
            if pages[candidate.page].recognized, edge == nil, candidate.outermost, candidate.standsApart,
               pages[candidate.page].lines.count >= 3,
               samePages[index].count >= slotRepeats || noisyRepeat(candidate) {
                dropped[candidate.page].insert(candidate.line)
                continue
            }
            let apartInMargin = candidate.standsApart && edge != nil
            guard smaller || apartInMargin else { continue }
            if maskedPages[index].count >= maskedRepeats || (!samePages[index].isEmpty && candidate.standsApart) {
                dropped[candidate.page].insert(candidate.line)
                continue
            }
            guard candidate.standsApart else { continue }
            var slotPages = Set<Int>()
            for otherIndex in nearby(byBand[candidate.band], of: candidate) {
                let other = candidates[otherIndex]
                guard other.page != candidate.page, other.standsApart,
                      abs(other.offset - candidate.offset) <= 1.5, abs(other.size - candidate.size) <= 0.5
                else { continue }
                slotPages.insert(other.page)
            }
            if slotPages.count >= slotRepeats { dropped[candidate.page].insert(candidate.line) }
        }
        removeRunningTitles(in: pages, dropped: &dropped)
        return dropped
    }

    private static func removeRunningTitles(in pages: [PDFPageText], dropped: inout [Set<Int>]) {
        // Find running chapter titles before linking. Otherwise a missing
        // directory entry lets every occurrence become a chapter, and a
        // cleaner OCR reading in the margin can win over the real opening.
        struct Row {
            let key: String
            let end: Int
            let left: Double
            let right: Double
            let y: Double
            let isolated: Bool
        }
        var previous: PrintedLinks.Title?
        var firstOccurrence: [String: Int] = [:]
        var rows: [Int: Row] = [:]
        for (page, data) in pages.enumerated() {
            guard data.recognized, data.height > 0, data.width > 0 else { continue }
            // A stray mark or a folio may already have been discarded above the title.
            var start = 0
            // Keep already identified headers as evidence for nearby pages.
            while start < data.lines.count, dropped[page].contains(start),
                  data.lines[start].text.count <= 1 || PageNumberPattern.matches(data.lines[start].text) {
                start += 1
            }
            guard start < data.lines.count else { continue }
            let first = data.lines[start]
            var end = start + 1
            while end < data.lines.count, Reflow.sameRow(data.lines[end - 1].box, data.lines[end].box) { end += 1 }
            let label = data.lines[start..<end].map(\.text).joined(separator: " ")
            guard label.utf16.count <= 100 else { continue }
            let title = PrintedLinks.Title(label)
            let key: String
            // A lost space can make a repeat fail the chapter rule even
            // though its normalized title matches a known opening.
            if firstOccurrence[title.identity] != nil || HeadingChapters.standard.kind(of: label) != nil {
                if previous.map({ title.repeats($0) }) != true { previous = title }
                key = previous?.identity ?? title.identity
                if firstOccurrence[key] == nil { firstOccurrence[key] = page }
            } else {
                // A book title may be split across observations. Require a
                // compact row and some separation even when Vision inflates
                // the glyph box. Never remove a full-width continuation.
                guard end < data.lines.count,
                      data.lines[end - 1].box.maxX - first.box.minX < data.width * 0.7,
                      first.box.minY - data.lines[end].box.maxY >= first.box.height * 0.5 else { continue }
                key = title.key
                guard key.count >= 6 else { continue }
            }
            guard end < data.lines.count, first.box.midY > data.height * (1 - bandShare) else { continue }
            rows[page] = Row(key: key, end: end, left: first.box.minX / data.width,
                             right: data.lines[end - 1].box.maxX / data.width, y: first.box.midY / data.height,
                             isolated: first.box.minY - data.lines[end].box.maxY >= first.box.height)
        }
        for (page, row) in rows where page != firstOccurrence[row.key] {
            let chapter = firstOccurrence[row.key] != nil
            var matches = 0
            for i in (page - window)...(page + window) where i != page {
                guard let other = rows[i] else { continue }
                let aligned = abs(other.y - row.y) < 0.01
                let sameEdge = abs(other.left - row.left) < 0.03 || abs(other.right - row.right) < 0.03
                if !chapter {
                    // Two isolated copies corroborate a less distinct book title.
                    guard other.key == row.key, aligned, sameEdge, other.isolated else { continue }
                } else if other.key == row.key {
                    // A skewed scan can move the entire row down in the top band.
                    guard aligned || (row.isolated && other.isolated && sameEdge) else { continue }
                } else {
                    // Short chapters may have just one repeat of the opener.
                    // Require the same running-head position on two like-sided pages.
                    guard firstOccurrence[other.key] != nil, firstOccurrence[other.key] != i,
                          (page - i).isMultiple(of: 2), aligned, sameEdge,
                          row.isolated, other.isolated else { continue }
                }
                matches += 1
                if matches == slotRepeats {
                    dropped[page].formUnion(0..<row.end)
                    break
                }
            }
        }
    }

    /// Bounded Levenshtein distance without a matrix. Digits must agree.
    static func oneEditApart(_ a: String, _ b: String) -> Bool {
        let left = Array(a), right = Array(b)
        guard abs(left.count - right.count) <= 1, left.filter(\.isNumber) == right.filter(\.isNumber) else { return false }
        var i = 0
        while i < min(left.count, right.count), left[i] == right[i] { i += 1 }
        return left.dropFirst(i + (left.count >= right.count ? 1 : 0))
            .elementsEqual(right.dropFirst(i + (right.count >= left.count ? 1 : 0)))
    }

    private static func candidate(page pageIndex: Int, line lineIndex: Int, in page: PDFPageText, band: Band, neighbor: Double?, outermost: Bool) -> Candidate {
        let line = page.lines[lineIndex]
        let offset = band == .top ? page.height - line.box.maxY : line.box.minY
        // Apart: more than a line's height of space to the next line toward the text.
        let gap = neighbor.map { band == .top ? line.box.minY - $0 : $0 - line.box.maxY }
        let standsApart = gap.map { $0 >= max(line.box.height, 1) } ?? true
        let text = page.recognized ? line.text.filter { !$0.isWhitespace } : line.text
        return Candidate(
            page: pageIndex, line: lineIndex, band: band, offset: offset, height: line.box.height,
            text: line.text, repeatKey: text, masked: mask(text), size: line.size, standsApart: standsApart, outermost: outermost)
    }

    /// Lowercased, with every run of digits and every word that is a roman numeral
    /// replaced by "#", and spaces collapsed: "XII  The Title 34" -> "# the title #".
    static func mask(_ text: String) -> String {
        var words: [String] = []
        for word in text.lowercased().split(whereSeparator: { $0.isWhitespace }) {
            if PageNumberPattern.isRomanNumeral(word) {
                words.append("#")
                continue
            }
            var masked = ""
            var inDigits = false
            for character in word {
                if character.isNumber {
                    if !inDigits { masked.append("#") }
                    inDigits = true
                } else {
                    masked.append(character)
                    inDigits = false
                }
            }
            words.append(masked)
        }
        return words.joined(separator: " ")
    }
}

/// A line that is nothing but a page number.
enum PageNumberPattern {
    /// Characters set around a page number ("- 12 -", "[12]", "· xii ·").
    private static let decoration: Set<Character> = [
        " ", "-", "–", "—", "−", "·", "•", "|", "[", "]", "(", ")", "~", "*", "<", ">", "«", "»", "【", "】", "〔", "〕",
    ]

    static func matches(_ text: String) -> Bool {
        let core = String(text.drop { decoration.contains($0) }.reversed().drop { decoration.contains($0) }.reversed())
        guard !core.isEmpty, core.count <= 24 else { return false }
        if isNumber(core) || isRomanNumeral(Substring(core)) { return true }
        let words = core.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "/" })
        // "3 / 9", "3 of 9"
        if words.count == 2, core.contains("/"), words.allSatisfy({ isNumber(String($0)) }) { return true }
        if words.count == 3, words[1] == "of", isNumber(String(words[0])), isNumber(String(words[2])) { return true }
        // "page 3", "p. 3", "page 3 of 9"
        if let first = words.first, ["page", "p.", "pg.", "pp."].contains(first) {
            let rest = words.dropFirst()
            if rest.count == 1, let number = rest.first { return isNumber(String(number)) || isRomanNumeral(number) }
            if rest.count == 3 {
                let parts = Array(rest)
                return isNumber(String(parts[0])) && parts[1] == "of" && isNumber(String(parts[2]))
            }
        }
        return isChinesePageNumber(core)
    }

    /// 1 to 5 digits (ASCII or full-width).
    static func isNumber(_ text: String) -> Bool {
        (1...5).contains(text.count) && text.allSatisfy { $0.isNumber && $0.wholeNumberValue != nil }
    }

    /// A well-formed roman numeral from i to cd (400), in one case: "xii", "IV". Words
    /// spelled with the same letters ("mild", "civil", "dim") are not, nor are large values
    /// ("mix" is 1009), which no page number takes.
    static func isRomanNumeral(_ word: Substring) -> Bool {
        romanValue(word) != nil
    }

    static func romanValue(_ word: Substring) -> Int? {
        guard (1...9).contains(word.count) else { return nil }
        let upper = word.uppercased()
        guard word == upper || word == word.lowercased() else { return nil }
        let values: [Character: Int] = ["I": 1, "V": 5, "X": 10, "L": 50, "C": 100, "D": 500, "M": 1000]
        var total = 0
        var largest = 0
        for character in upper.reversed() {
            guard let value = values[character] else { return nil }
            if value < largest {
                total -= value
            } else {
                total += value
                largest = value
            }
        }
        guard (1...400).contains(total) else { return nil }
        return romanNumeral(total) == upper ? total : nil
    }

    /// The canonical spelling of 1...3999.
    private static func romanNumeral(_ value: Int) -> String {
        let table: [(Int, String)] = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
            (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I"),
        ]
        var rest = value
        var result = ""
        for (amount, letters) in table {
            while rest >= amount {
                result += letters
                rest -= amount
            }
        }
        return result
    }

    /// "第 12 页", "第十二页", "第 3 页 共 9 页", "第3/9页".
    private static func isChinesePageNumber(_ text: String) -> Bool {
        let compact = text.filter { !$0.isWhitespace }
        guard compact.hasPrefix("第") else { return false }
        let numerals: Set<Character> = ["零", "〇", "一", "二", "两", "三", "四", "五", "六", "七", "八", "九", "十", "百", "千"]
        func isNumeral(_ part: Substring) -> Bool {
            !part.isEmpty && part.count <= 8 && part.allSatisfy { ($0.isNumber && $0.wholeNumberValue != nil) || numerals.contains($0) }
        }
        var rest = compact.dropFirst()
        guard let pageMark = rest.firstIndex(where: { $0 == "页" || $0 == "頁" }) else { return false }
        let number = rest[..<pageMark]
        let parts = number.split(separator: "/")
        guard (1...2).contains(parts.count), parts.allSatisfy(isNumeral) else { return false }
        rest = rest[rest.index(after: pageMark)...]
        rest = rest.drop { $0 == "," || $0 == "，" || $0 == "/" || $0 == "、" }
        if rest.isEmpty { return true }
        guard rest.hasPrefix("共"), rest.last == "页" || rest.last == "頁" else { return false }
        return isNumeral(rest.dropFirst().dropLast())
    }
}
