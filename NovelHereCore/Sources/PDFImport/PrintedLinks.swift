import Foundation

/// Positions are line ordinals on import, or paragraph indices for a stored book.
/// These annotations never change the underlying text or replace embedded bookmarks.
enum PrintedLink: Equatable, Sendable {
    case contents(String?)
    case heading(String, Int)
    case continuation
    case repeatedTitle
}

enum PrintedLinks {
    struct Row {
        var text: String
        var index: Int
        var page: Int?
        var indent: Double?
        var confidence: Float?
        var edge = false
    }

    // Keep the page, indentation and reading order before paragraph reflow. Vision
    // frequently reports the section number, title and page as three observations.
    static func analyze(_ pages: inout [PDFPageText]) throws -> [Int: PrintedLink] {
        var rows: [Row] = []
        var ordinal = 0
        for page in pages {
            try Task.checkCancellation()
            var i = 0
            while i < page.lines.count {
                let first = page.lines[i]
                var end = i + 1
                while end < page.lines.count, Reflow.sameRow(page.lines[end - 1].box, page.lines[end].box) { end += 1 }
                let pieces = page.lines[i..<end]
                let text = end == i + 1 ? first.text : pieces.map(\.text).joined(separator: " ")
                rows.append(Row(text: text, index: ordinal + i, page: page.index,
                                indent: first.box.minX / max(1, page.width),
                                confidence: pieces.compactMap(\.recognitionConfidence).min(),
                                edge: i == 0 && first.box.midY > page.height * (1 - PageFurniture.bandShare)))
                i = end
            }
            ordinal += page.lines.count
        }
        let links = try resolve(rows)
        guard !links.isEmpty else { return [:] }

        // A confirmed title repeated in the same upper margin on several
        // scanned pages is a running header. Only remove complete rows and
        // never the selected opening or repetitions within body paragraphs.
        var repeats: [String: [(page: Int, range: Range<Int>, y: Double)]] = [:]
        var base = 0
        for (page, data) in pages.enumerated() {
            defer { base += data.lines.count }
            guard data.recognized, case .repeatedTitle = links[base],
                  let first = data.lines.first, first.box.midY > data.height * (1 - PageFurniture.bandShare) else { continue }
            var end = 1
            while end < data.lines.count, Reflow.sameRow(data.lines[end - 1].box, data.lines[end].box) { end += 1 }
            guard end < data.lines.count else { continue }
            let key = Title(data.lines[..<end].map(\.text).joined(separator: " ")).key
            repeats[key, default: []].append((page, base..<(base + end), first.box.midY / max(data.height, 1)))
        }
        var removed = IndexSet()
        for group in repeats.values where group.count >= 3 {
            let center = group.map(\.y).sorted()[group.count / 2]
            let aligned = group.filter { abs($0.y - center) < 0.01 }
            guard aligned.count >= 3 else { continue }
            for row in aligned {
                pages[row.page].lines.removeFirst(row.range.count)
                removed.insert(integersIn: row.range)
            }
        }
        guard !removed.isEmpty else { return links }
        var mapped: [Int: PrintedLink] = [:]
        for (index, link) in links where !removed.contains(index) {
            mapped[index - removed.count(in: 0..<index)] = link
        }
        return mapped
    }

    // A legacy paragraph may contain several entries. Split only at a page
    // reference followed by a dotted section number. Keep its storage address.
    private static let boundary = try! NSRegularExpression(pattern: #"(?<=\d)\s+(?=\d{1,4}(?:[.．]\s*\d{1,3})+[^\d.．])"#)
    static func storedRows(_ paragraphs: [PDFParagraph]) -> [Row] {
        var rows: [Row] = []
        for (index, paragraph) in paragraphs.enumerated() {
            let text = paragraph.text
            if paragraph.length <= 2048, text.first?.isNumber == true, text.last?.isNumber == true {
                let split = boundary.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\n")
                for part in split.split(separator: "\n") { rows.append(Row(text: String(part), index: index)) }
            } else {
                rows.append(Row(text: text, index: index))
            }
        }
        return rows
    }

    struct Title {
        let key: String
        let number: String?
        let words: String
        var identity: String { (number ?? "") + "|" + key }
        // Separate the number before removing punctuation: 1.11 and 11.1 differ.
        private static let prefix = try! NSRegularExpression(
            pattern: #"^(?:第\s*([0-9]+)\s*[章回话話節节篇卷]|(?:[\p{L}]+\s+)?([0-9]+(?:\s*\.\s*[0-9]+)*)(?![0-9]))"#)

        init(_ text: String) {
            let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
            let normalized = String(folded.map { character -> Character in
                if !character.isASCII, character.isWholeNumber, let digit = character.wholeNumberValue,
                   digit < 10, character.unicodeScalars.first?.properties.numericType == .decimal {
                    return Character(String(digit))
                }
                return character
            })
            func compact(_ value: Substring) -> String {
                String(value.filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol })
            }
            key = compact(normalized[...])
            if let match = Self.prefix.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
               let digits = Range(match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1), in: normalized),
               let head = Range(match.range, in: normalized) {
                number = normalized[digits].filter { !$0.isWhitespace }
                words = compact(normalized[head.upperBound...])
            } else {
                number = nil
                words = key
            }
        }
    }

    struct Item {
        var title: Title
        var page: Int?
        var level: Int
        var indent: Double?
    }

    static func resolve(_ rows: [Row]) throws -> [Int: PrintedLink] {
        let printed = PrintedContents(rows: rows)
        let starts = printed.titles.keys.sorted()
        guard let start = starts.first(where: { PrintedContents.isCaption(rows[$0].text) }) ?? starts.first,
              let caption = printed.titles[start] else { return [:] }
        let limit = starts.first { $0 > start } ?? rows.count
        guard let end = printed.rows.integerLessThan(limit), end + 1 < rows.count else { return [:] }
        var items: [Item] = []
        var pending = ""
        var positions: [Double] = []
        for i in start...end {
            let row = rows[i]
            let text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !PrintedContents.isCaption(text), !text.isEmpty else { continue }
            let reference = PrintedContents.reference(text, at: i)
            let label = reference?.title ?? text
            let title = Title(label)
            if title.words.isEmpty, title.number != nil, !label.contains(where: \.isLetter) {
                pending = label
                continue
            }
            let combined = pending.isEmpty || title.number != nil ? title : Title(pending + " " + label)
            pending = ""
            guard !combined.key.isEmpty, label.utf16.count <= 120 else { continue }
            let level = combined.number?.filter { $0 == "." }.count ?? 0
            items.append(Item(title: combined, page: reference?.page, level: level, indent: row.indent))
            if let x = row.indent, !positions.contains(where: { abs(x - $0) < 0.018 }) { positions.append(x) }
        }
        guard items.count >= 2 else { return [:] }
        // Use indentation only for unnumbered lists with a few stable columns.
        if (2...5).contains(positions.count), items.allSatisfy({ $0.title.number == nil }) {
            positions.sort()
            for i in items.indices {
                if let x = items[i].indent {
                    items[i].level = positions.firstIndex { abs(x - $0) < 0.018 } ?? 0
                }
            }
        }
        let matches = try align(items, rows: rows, from: end + 1)
        guard matches.count >= 2 else { return [:] }
        var links: [Int: PrintedLink] = [:]
        for i in start...end { links[rows[i].index] = .contents(nil) }
        links[rows[start].index] = .contents(caption)
        var seen: Set<String> = []
        var paths: [String: Int] = [:]
        var priorLevel = -1
        for match in matches {
            let item = items[match.item]
            var level = min(item.level, priorLevel + 1)
            if let number = item.title.number {
                var parent = number.split(separator: ".").dropLast()
                while !parent.isEmpty && paths[parent.joined(separator: ".")] == nil { parent = parent.dropLast() }
                level = min(priorLevel + 1, parent.isEmpty ? 0 : (paths[parent.joined(separator: ".")] ?? -1) + 1)
                paths[number] = level
            }
            priorLevel = level
            let row = rows[match.row]
            let text = rows[match.row...match.end].map(\.text).joined(separator: " ")
            links[row.index] = .heading(text, level)
            if match.end > match.row { links[rows[match.end].index] = .continuation }
            if item.title.number != nil { seen.insert(Title(text).identity) }
        }
        // A running chapter label can be indistinguishable from the opening in
        // stored text. Only suppress repetitions of an already linked numbered title.
        for i in (end + 1)..<rows.count {
            let row = rows[i]
            guard links[row.index] == nil, row.text.utf16.count <= 120,
                  HeadingChapters.standard.kind(of: row.text) != nil,
                  seen.contains(Title(row.text).identity) else { continue }
            links[row.index] = .repeatedTitle
        }
        return links
    }
}

extension PrintedLinks {
    struct Match {
        let item: Int
        let row: Int
        let end: Int
        let weight: Int
        let offset: Int?
    }

    // Bounded Levenshtein on title characters only. A conflicting section
    // number is never repaired by a similar title.
    private static func distance(_ a: String, _ b: String, limit: Int) -> Int? {
        let x = Array(a), y = Array(b)
        guard abs(x.count - y.count) <= limit else { return nil }
        var costs = Array(0...y.count)
        for (i, letter) in x.enumerated() {
            var diagonal = costs[0]
            costs[0] = i + 1
            var best = costs[0]
            for (j, other) in y.enumerated() {
                let above = costs[j + 1]
                costs[j + 1] = min(above + 1, costs[j] + 1, diagonal + (letter == other ? 0 : 1))
                best = min(best, costs[j + 1])
                diagonal = above
            }
            if best > limit { return nil }
        }
        return costs[y.count] <= limit ? costs[y.count] : nil
    }

    private static func score(_ title: Title, _ body: Title) -> Int? {
        guard title.number == body.number else { return nil }
        if title.key == body.key { return 100 }
        if title.words == body.words && !title.words.isEmpty { return 95 }
        let length = min(title.words.count, body.words.count)
        guard length >= (title.number == nil ? 6 : 4) else { return nil }
        let allowance = title.number == nil ? min(3, length / 5) : min(4, max(2, length / 4))
        guard let edits = distance(title.words, body.words, limit: allowance) else { return nil }
        return 85 - edits * 10
    }

    // Index the small directory rather than comparing every body line to every
    // entry. Unnumbered fuzzy candidates must share a two-character fragment.
    static func align(_ items: [Item], rows: [Row], from start: Int) throws -> [Match] {
        var numbers: [String: [Int]] = [:], exact: [String: [Int]] = [:], pairs: [String: [Int]] = [:]
        func grams(_ text: String) -> Set<String> {
            Set(zip(text, text.dropFirst()).map { String([$0, $1]) })
        }
        for (i, item) in items.enumerated() {
            exact[item.title.key, default: []].append(i)
            if let number = item.title.number { numbers[number, default: []].append(i) }
            else if item.title.key.count >= 6 {
                for gram in grams(item.title.key) { pairs[gram, default: []].append(i) }
            }
        }
        // Bound work on repetitive input. A token shared by dozens of
        // entries isn't distinctive enough for approximate matching.
        numbers = numbers.filter { $0.value.count <= 64 }
        exact = exact.filter { $0.value.count <= 64 }
        let longest = items.map { $0.title.key.count }.max() ?? 0
        let longestUnnumbered = items.lazy.filter { $0.title.number == nil }.map { $0.title.key.count }.max() ?? 0
        var options = [[Match]](repeating: [], count: items.count)
        for i in start..<rows.count {
            if i.isMultiple(of: 256) { try Task.checkCancellation() }
            let row = rows[i]
            guard !row.text.isEmpty, row.text.utf16.count <= 120 else { continue }
            let body = Title(row.text)
            guard !body.key.isEmpty else { continue }
            var candidates = Set(exact[body.key] ?? [])
            if let number = body.number { candidates.formUnion(numbers[number] ?? []) }
            else if candidates.isEmpty, !pairs.isEmpty, body.key.count >= 6, body.key.count <= longestUnnumbered + 3 {
                var shared: [Int: Int] = [:]
                for gram in grams(body.key) {
                    guard let ids = pairs[gram], ids.count <= 64 else { continue }
                    for id in ids { shared[id, default: 0] += 1 }
                }
                for (id, count) in shared where count >= max(1, body.key.count / 4) { candidates.insert(id) }
            }
            func record(_ id: Int, _ end: Int, _ score: Int) {
                let offset = row.page.flatMap { page in items[id].page.map { page - $0 } }
                // Confidence and margin position only break ties between plausible rows.
                let weight = score + Int((row.confidence ?? 0) * 3) - (row.edge ? 6 : 0)
                guard options[id].count < 128 else { return }
                options[id].append(Match(item: id, row: i, end: end, weight: weight, offset: offset))
            }
            for id in candidates {
                if let score = score(items[id].title, body) { record(id, i, score) }
            }
            if body.key.count < longest, i + 1 < rows.count, rows[i + 1].page == row.page,
               !rows[i + 1].text.isEmpty,
               row.text.utf16.count + rows[i + 1].text.utf16.count <= 120 {
                let joined = Title(row.text + " " + rows[i + 1].text)
                for id in exact[joined.key] ?? [] where items[id].title.number == joined.number {
                    record(id, i + 1, 98)
                }
            }
        }

        // Estimate the printed-to-physical page shift only from independent,
        // unique exact anchors. Bad page digits cannot veto a text match.
        var votes: [Int: Int] = [:]
        for choices in options {
            let strong = choices.filter { $0.weight >= 94 }
            if strong.count == 1, let offset = strong.first?.offset { votes[offset, default: 0] += 1 }
        }
        let shifts = votes.sorted { $0.value > $1.value }
        let shift = shifts.first.flatMap { $0.value > max(1, shifts.dropFirst().first?.value ?? 0) ? $0.key : nil }

        // Maximum-weight increasing chain. A Fenwick tree answers "best chain
        // ending before row r". Batch updates so an entry cannot match twice.
        struct Chain {
            let match: Match
            let total: Int
            let previous: Int?
        }
        var chains: [Chain] = []
        var tree = [Int?](repeating: nil, count: rows.count + 1)
        func better(_ a: Int?, _ b: Int?) -> Int? {
            guard let a else { return b }
            guard let b else { return a }
            if chains[a].total == chains[b].total { return min(a, b) }
            return chains[a].total > chains[b].total ? a : b
        }
        func best(before row: Int) -> Int? {
            var i = row, result: Int?
            while i > 0 { result = better(result, tree[i]); i -= i & -i }
            return result
        }
        for choices in options {
            let base = chains.count
            for match in choices {
                let prior = best(before: match.row)
                let bonus = shift != nil && match.offset == shift ? 8 : 0
                let total = (prior.map { chains[$0].total } ?? 0) + match.weight + bonus
                chains.append(Chain(match: match, total: total, previous: prior))
            }
            for id in base..<chains.count {
                var i = chains[id].match.end + 1
                while i < tree.count { tree[i] = better(tree[i], id); i += i & -i }
            }
        }
        var result: [Match] = []
        var cursor = best(before: rows.count)
        while let id = cursor {
            result.append(chains[id].match)
            cursor = chains[id].previous
        }
        return result.reversed()
    }
}
