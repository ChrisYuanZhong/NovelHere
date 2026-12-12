import ListeningContracts

/// Which chapter of a re-imported book's new version each old chapter is, for
/// `BookCatalog.replaceContents(movingChapters:)`: positions, bookmarks and stored audio
/// follow a chapter that got another index (PLAN 2: "re-import of an updated file keeps
/// position and audio"; a preface added in front moves every chapter up one).
///
/// Worked out from the chapters' text hashes alone, by `BookLibrary.commitReplacement`:
/// 1. Anchors: chapters whose hash occurs once in the old version and once in the new one.
///    Of those, the longest run that keeps its order on both sides is kept (a chapter that
///    swapped places with others is not followed).
/// 2. Between two anchors, chapters with equal hashes are matched from each end of the gap
///    inwards (repeated chapters, such as empty illustration pages).
/// 3. What is left of a gap is paired in order when both sides have as many chapters: a
///    chapter edited in place. Its audio stays valid sentence by sentence; a position in
///    it starts again at the chapter's start, as its hash changed.
/// Anything else (a gap with more chapters on one side, chapters split anew by other TXT
/// chapter rules) is not moved.
enum ChapterMoves {
    /// `moves[old] = new` for every old chapter that is a chapter of the new version.
    static func between(old: [ChapterRecord], new: [ChapterRecord]) -> [Int: Int] {
        let oldHashes = old.map(\.textHash)
        let newHashes = new.map(\.textHash)
        var moves: [Int: Int] = [:]
        let anchors = [(old: -1, new: -1)] + orderedAnchors(oldHashes, newHashes) + [(old: old.count, new: new.count)]
        for (start, end) in zip(anchors, anchors.dropFirst()) {
            if start.old >= 0 { moves[start.old] = start.new }
            var oldGap = (start.old + 1)..<end.old
            var newGap = (start.new + 1)..<end.new
            while let first = oldGap.first, let other = newGap.first, oldHashes[first] == newHashes[other] {
                moves[first] = other
                oldGap = oldGap.dropFirst()
                newGap = newGap.dropFirst()
            }
            while let last = oldGap.last, let other = newGap.last, oldHashes[last] == newHashes[other] {
                moves[last] = other
                oldGap = oldGap.dropLast()
                newGap = newGap.dropLast()
            }
            guard oldGap.count == newGap.count else { continue }
            for (first, other) in zip(oldGap, newGap) { moves[first] = other }
        }
        return moves
    }

    /// The chapters unique on both sides, in old order, cut to the longest run whose new
    /// indices increase.
    private static func orderedAnchors(_ old: [String], _ new: [String]) -> [(old: Int, new: Int)] {
        let oldCounts = old.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        var newPlaces: [String: [Int]] = [:]
        for (index, hash) in new.enumerated() { newPlaces[hash, default: []].append(index) }
        let unique = old.enumerated().compactMap { index, hash -> (old: Int, new: Int)? in
            guard oldCounts[hash] == 1, let places = newPlaces[hash], places.count == 1 else { return nil }
            return (index, places[0])
        }
        return longestIncreasingRun(unique)
    }

    /// Patience sorting over the new indices: O(n log n) for books of thousands of chapters.
    private static func longestIncreasingRun(_ pairs: [(old: Int, new: Int)]) -> [(old: Int, new: Int)] {
        var tails: [Int] = []
        var previous = [Int](repeating: -1, count: pairs.count)
        for (index, pair) in pairs.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if pairs[tails[middle]].new < pair.new { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var run: [(old: Int, new: Int)] = []
        var current = tails.last ?? -1
        while current >= 0 {
            run.append(pairs[current])
            current = previous[current]
        }
        return run.reversed()
    }
}
