import Foundation
import CoreModel

/// A table-of-contents entry before its anchor has been located in the chapter text.
struct RawTOCEntry: Sendable, Equatable {
    var title: String
    var level: Int
    var chapterIndex: Int
    var fragment: String?
    /// True for a label without a target of its own, placed at the entry that follows it.
    var inheritsTarget = false
}

enum TOCParser {
    /// An entry as written in the TOC document; `href` is nil for a label without a link.
    private struct Item {
        var title: String
        var level: Int
        var href: String?
    }

    /// Parses an EPUB 2 NCX: nested `navPoint`s under `navMap`, in document order.
    static func parseNCX(_ data: Data, entryName: String, archive: EPUBArchive, spineIndex: [String: Int]) -> [RawTOCEntry] {
        guard let root = LXDocument.parseXML(data)?.root,
              let navMap = root.name == "navmap" ? root : root.firstDescendant(named: "navmap")
        else { return [] }

        var items: [Item] = []
        func visit(_ parent: LXNode, level: Int) {
            guard level < LXNode.maxDepth else { return }
            for point in parent.children(named: "navpoint") {
                let label = point.child(named: "navlabel")?.child(named: "text")?.textContent ?? ""
                items.append(Item(
                    title: TextNormalizer.normalizeLine(label),
                    level: level,
                    href: point.child(named: "content")?.attribute("src")
                ))
                visit(point, level: level + 1)
            }
        }
        visit(navMap, level: 0)
        return resolve(items, entryName: entryName, archive: archive, spineIndex: spineIndex)
    }

    /// The root of an EPUB 3 navigation document, read by the XML parser or else the HTML
    /// one; `parseNav` and `parseLandmarks` both read it.
    static func navigationRoot(_ data: Data) -> LXNode? {
        (LXDocument.parseXML(data) ?? LXDocument.parseHTML(data))?.root
    }

    /// Parses the `toc` nav of an EPUB 3 navigation document: nested `ol`/`li` with `a` or `span` labels.
    static func parseNav(_ root: LXNode, entryName: String, archive: EPUBArchive, spineIndex: [String: Int]) -> [RawTOCEntry] {
        let navs = root.descendants(named: "nav")
        guard let nav = navs.first(where: { epubTypes(of: $0).contains("toc") }) ?? navs.first,
              let list = firstList(in: nav)
        else { return [] }

        var items: [Item] = []
        func visit(_ list: LXNode, level: Int) {
            guard level < LXNode.maxDepth else { return }
            for li in list.children(named: "li") {
                var title = ""
                var href: String?
                if let label = label(of: li) {
                    title = TextNormalizer.normalizeLine(label.textContent)
                    if title.isEmpty { title = TextNormalizer.normalizeLine(label.attribute("title") ?? "") }
                    href = label.name == "a" ? label.attribute("href") : nil
                }
                // A list item without a label only groups its children: keep them at this level.
                let hasEntry = !title.isEmpty || href != nil
                if hasEntry { items.append(Item(title: title, level: level, href: href)) }
                if let sublist = li.child(named: "ol") ?? li.child(named: "ul") {
                    visit(sublist, level: hasEntry ? level + 1 : level)
                }
            }
        }
        visit(list, level: 0)
        return resolve(items, entryName: entryName, archive: archive, spineIndex: spineIndex)
    }

    /// Spine entries marked as cover/title page/... in the navigation document's `landmarks` nav.
    static func parseLandmarks(_ root: LXNode, entryName: String, archive: EPUBArchive) -> [OPFPackage.Reference] {
        var references: [OPFPackage.Reference] = []
        for nav in root.descendants(named: "nav") where epubTypes(of: nav).contains("landmarks") {
            for link in nav.descendants(named: "a") {
                guard let href = link.attribute("href"), let target = archive.resolve(href: href, relativeTo: entryName) else { continue }
                for type in epubTypes(of: link) {
                    references.append(OPFPackage.Reference(type: type, entryName: target.entryName))
                }
            }
        }
        return references
    }

    static func epubTypes(of node: LXNode) -> [String] {
        node.tokens("type", prefix: "epub")
    }

    private static func firstList(in node: LXNode) -> LXNode? {
        node.child(named: "ol") ?? node.child(named: "ul") ?? node.firstDescendant(named: "ol") ?? node.firstDescendant(named: "ul")
    }

    /// The `a` that labels a list item, else its `span`, not looking into nested lists: a
    /// link wins over a span before it or around it (a number set apart, a styling wrapper).
    private static func label(of node: LXNode) -> LXNode? {
        firstElement(named: "a", in: node, depth: 0) ?? firstElement(named: "span", in: node, depth: 0)
    }

    private static func firstElement(named name: String, in node: LXNode, depth: Int) -> LXNode? {
        guard depth < 8 else { return nil }
        for child in node.children where child.isElement {
            if child.name == name { return child }
            if child.name == "ol" || child.name == "ul" { continue }
            if let found = firstElement(named: name, in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    /// Maps hrefs to spine indices. An entry without a usable target (a pure label, or a link to a
    /// file outside the spine) takes the position of the entry after it, which is its first child
    /// when it has children; such entries at the very end are dropped.
    private static func resolve(_ items: [Item], entryName: String, archive: EPUBArchive, spineIndex: [String: Int]) -> [RawTOCEntry] {
        var result: [RawTOCEntry] = []
        var next: RawTOCEntry?
        for item in items.reversed() {
            var entry: RawTOCEntry?
            if let href = item.href, let target = archive.resolve(href: href, relativeTo: entryName),
               let index = spineIndex[target.entryName] {
                entry = RawTOCEntry(title: item.title, level: item.level, chapterIndex: index, fragment: target.fragment)
            } else if let next, !item.title.isEmpty {
                entry = RawTOCEntry(
                    title: item.title, level: item.level, chapterIndex: next.chapterIndex,
                    fragment: next.fragment, inheritsTarget: true
                )
            }
            if let entry {
                result.append(entry)
                next = entry
            }
        }
        return result.reversed()
    }
}
