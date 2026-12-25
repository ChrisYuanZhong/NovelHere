import CoreGraphics
import CoreModel
import Foundation
import PDFKit

/// One bookmark of a PDF's outline, with its target in display space.
struct OutlineEntry: Sendable, Equatable {
    var title: String
    /// 0 for the outline's top level.
    var depth: Int
    var page: Int
    /// Points from the bottom of the shown page to the top of the target, y up; nil when
    /// the bookmark names the page only (its top).
    var top: Double?
    /// Points from the left of the shown page to the target's left edge; nil when the
    /// bookmark leaves it open. On a page of columns it tells which column the target is in.
    var left: Double?

    init(title: String, depth: Int, page: Int, top: Double? = nil, left: Double? = nil) {
        self.title = title
        self.depth = depth
        self.page = page
        self.top = top
        self.left = left
    }
}

/// Reads a PDF's outline (bookmarks) in order, depth first.
///
/// A bookmark without a target of its own (a group, or one whose action is not a jump
/// within the document) takes the target of its first descendant that has one. Bookmarks
/// with no title, and groups with no target anywhere below, are left out; their children
/// stay. The walk is iterative and capped, as a malicious outline may be deep or cyclic.
enum OutlineReader {
    static let maxEntries = 5_000
    static let maxDepth = 16

    static func entries(of document: PDFDocument) -> [OutlineEntry] {
        guard let root = document.outlineRoot else { return [] }
        let pageCount = document.pageCount
        var found: [(title: String, depth: Int, target: Target?)] = []
        // (node, depth): children pushed in reverse so they come off in order.
        var stack: [(PDFOutline, Int)] = children(of: root, limit: maxEntries).reversed().map { ($0, 0) }
        while let (node, depth) = stack.popLast(), found.count < maxEntries {
            let title = TextNormalizer.normalizeLine(node.label ?? "")
            found.append((title, depth, target(of: node, in: document, pageCount: pageCount)))
            // Never more nodes waiting than could still be read.
            let room = maxEntries - found.count - stack.count
            if depth + 1 < maxDepth, room > 0 {
                stack += children(of: node, limit: room).reversed().map { ($0, depth + 1) }
            }
        }

        var entries: [OutlineEntry] = []
        for (index, item) in found.enumerated() where !item.title.isEmpty {
            var target = item.target
            if target == nil {
                var next = index + 1
                while next < found.count, found[next].depth > item.depth {
                    if let inherited = found[next].target {
                        target = inherited
                        break
                    }
                    next += 1
                }
            }
            guard let target else { continue }
            entries.append(OutlineEntry(title: item.title, depth: item.depth, page: target.page, top: target.top, left: target.left))
        }
        return entries
    }

    private static func children(of node: PDFOutline, limit: Int) -> [PDFOutline] {
        let count = min(max(node.numberOfChildren, 0), limit)
        return (0..<count).compactMap { node.child(at: $0) }
    }

    private typealias Target = (page: Int, top: Double?, left: Double?)

    private static func target(of node: PDFOutline, in document: PDFDocument, pageCount: Int) -> Target? {
        guard let destination = node.destination ?? (node.action as? PDFActionGoTo)?.destination,
              let page = destination.page
        else { return nil }
        let index = document.index(for: page)
        guard index >= 0, index < pageCount else { return nil }
        let point = destination.point
        guard point.y.isFinite, point.y != kPDFDestinationUnspecifiedValue, abs(point.y) < 1_000_000 else {
            return (index, nil, nil)
        }
        // Into display space, as the page's lines are.
        let transform = page.transform(for: .cropBox)
        let shown = page.bounds(for: .cropBox).applying(transform).standardized
        let hasX = point.x.isFinite && point.x != kPDFDestinationUnspecifiedValue && abs(point.x) < 1_000_000
        let mapped = CGPoint(x: hasX ? point.x : 0, y: point.y).applying(transform)
        guard shown.isFiniteRect, mapped.y.isFinite else { return (index, nil, nil) }
        let left = hasX && mapped.x.isFinite ? Double(mapped.x - shown.minX) : nil
        return (index, Double(mapped.y - shown.minY), left)
    }
}

extension PDFBook {
    /// Legacy imports have no provenance marker. Compare their saved titles with
    /// the PDF outline without rendering pages or running Vision.
    public static func matchesBookmarks(at url: URL, stored: [TOCEntry]) -> Bool {
        guard PDFAnalysis.hasDistinctTargets(stored), let document = PDFDocument(url: url) else { return false }
        let labels = OutlineReader.entries(of: document).map(\.title)
        return stored.map(\.title) == labels
    }
}
