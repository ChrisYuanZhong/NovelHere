import Foundation

/// A book's table of contents as a tree (design-2 §6.1): the contents sheet shows the upper
/// levels collapsed, with only the path to the current entry open.
///
/// Built from the flat `[TOCEntry]` every book already has, by `level`: an entry is a child
/// of the nearest entry before it with a smaller level. A jump of more than one level
/// (0 → 2) nests under that entry all the same, one step deeper. Entries are named by their
/// index in that array throughout. A flat list (every level 0) gives roots only, with no
/// parents, and the sheet shows it as before.
public struct TOCOutline: Sendable, Equatable {
    /// One entry and the entries under it, in book order.
    public struct Node: Sendable, Equatable {
        /// The entry's index in the array the outline was built from.
        public let entry: Int
        public var children: [Node]

        public init(entry: Int, children: [Node] = []) {
            self.entry = entry
            self.children = children
        }
    }

    /// One row the contents list shows.
    public struct Row: Sendable, Equatable {
        public let entry: Int
        /// Steps from the top of the tree: 0 for a root.
        public let depth: Int
        /// The entry has entries under it (it gets a chevron).
        public let isParent: Bool
        /// A parent whose entries are shown below it.
        public let isExpanded: Bool

        public init(entry: Int, depth: Int, isParent: Bool, isExpanded: Bool) {
            self.entry = entry
            self.depth = depth
            self.isParent = isParent
            self.isExpanded = isExpanded
        }
    }

    /// The top-level entries, in book order.
    public private(set) var roots: [Node]
    /// Each entry's parent; nil for a root.
    private let parents: [Int?]
    /// Each entry's children, in book order.
    private let children: [[Int]]

    public init(_ entries: [TOCEntry]) {
        var parents = [Int?](repeating: nil, count: entries.count)
        var children = [[Int]](repeating: [], count: entries.count)
        var stack: [(entry: Int, level: Int)] = []
        for (index, entry) in entries.enumerated() {
            let level = max(entry.level, 0)
            while let top = stack.last, top.level >= level { stack.removeLast() }
            if let parent = stack.last?.entry {
                parents[index] = parent
                children[parent].append(index)
            }
            stack.append((index, level))
        }
        func node(_ entry: Int) -> Node {
            Node(entry: entry, children: children[entry].map(node))
        }
        self.parents = parents
        self.children = children
        roots = parents.indices.filter { parents[$0] == nil }.map(node)
    }

    /// Whether the entry has entries under it.
    public func isParent(_ entry: Int) -> Bool {
        children.indices.contains(entry) && !children[entry].isEmpty
    }

    /// The entries the entry is under, the outermost first; empty for a root or an index
    /// the outline does not have.
    public func ancestors(of entry: Int) -> [Int] {
        guard parents.indices.contains(entry) else { return [] }
        var path: [Int] = []
        var next = parents[entry]
        while let parent = next {
            path.append(parent)
            next = parents[parent]
        }
        return path.reversed()
    }

    /// Whether tapping the entry goes somewhere of its own. A parent whose position is its
    /// first child's is a label (a group heading in the navigation document): tapping it
    /// shows or hides its entries instead. Every other entry, a 卷 with its own title page
    /// among them, has a target.
    public func hasOwnTarget(_ entry: Int, entries: [TOCEntry]) -> Bool {
        guard isParent(entry), let first = children[entry].first,
              entries.indices.contains(entry), entries.indices.contains(first) else { return true }
        return entries[entry].position != entries[first].position
    }

    /// The rows shown with the parents in `expanded` open, in book order: every root, and
    /// under an open parent its entries.
    public func visibleRows(expanded: Set<Int>) -> [Row] {
        var rows: [Row] = []
        func add(_ nodes: [Node], depth: Int) {
            for node in nodes {
                let isParent = !node.children.isEmpty
                let isExpanded = isParent && expanded.contains(node.entry)
                rows.append(Row(entry: node.entry, depth: depth, isParent: isParent, isExpanded: isExpanded))
                if isExpanded { add(node.children, depth: depth + 1) }
            }
        }
        add(roots, depth: 0)
        return rows
    }

    /// What is open when the sheet opens: the parents of the current entry, and the entry
    /// itself when it is a parent. Everything else is collapsed (the owner: collapsed by
    /// default). Nothing for no current entry.
    public func initialExpansion(current: Int?) -> Set<Int> {
        guard let current, parents.indices.contains(current) else { return [] }
        var open = Set(ancestors(of: current))
        if isParent(current) { open.insert(current) }
        return open
    }

    /// The row that carries the current mark: the current entry when it is shown, else the
    /// collapsed parent it is hidden in (the outermost one, which is the one shown).
    public func shownCurrent(_ current: Int?, expanded: Set<Int>) -> Int? {
        guard let current, parents.indices.contains(current) else { return nil }
        return ancestors(of: current).first { !expanded.contains($0) } ?? current
    }
}
