import EPUBImport
import Foundation

/// Reading WordprocessingML attributes. Word writes its attributes with the `w:` prefix (and
/// relationship ids with `r:`); some generators leave the prefix off, so the bare name is
/// the fallback. Element names are local names (`LXNode.name`), whatever their prefix.
extension LXNode {
    /// `w:<name>`, or `<name>` without a prefix.
    func wordAttribute(_ name: String) -> String? {
        attribute(name, prefix: "w") ?? attribute(name)
    }

    /// The `w:val` of the child element `name`.
    func childValue(_ name: String) -> String? {
        child(named: name)?.wordAttribute("val")
    }

    /// A relationship id attribute (`r:embed`, `r:id`).
    func relationshipAttribute(_ name: String) -> String? {
        attribute(name, prefix: "r") ?? attribute(name)
    }
}

enum DOCXMarkup {
    /// An on/off property (`<w:b/>`, `<w:b w:val="0"/>`): nil when the element is absent.
    static func toggle(_ element: LXNode?) -> Bool? {
        guard let element else { return nil }
        guard let value = element.wordAttribute("val")?.lowercased() else { return true }
        return !["0", "false", "off", "none"].contains(value)
    }

    /// A whole number attribute value ("720", "-120"); nil when it is no number, or one
    /// beyond an `Int` ("1e19").
    static func integer(_ value: String?) -> Int? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty, value.count <= 12 else { return nil }
        if let number = Int(value) { return number }
        // Some writers put decimals where Word writes whole twips. A short string can still
        // hold a huge number in exponent form, which `Int(_:)` would trap on.
        return Double(value).flatMap { $0.isFinite ? Int(exactly: $0.rounded(.towardZero)) : nil }
    }

    /// A "RRGGBB" color; nil for "auto" and anything else.
    static func color(_ value: String?) -> UInt32? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), value.count == 6,
              value.allSatisfy(\.isHexDigit) else { return nil }
        return UInt32(value, radix: 16)
    }

    /// The descendants of `node` with one of `names`, in document order, found without
    /// recursion. The search does not go into a match: what a found text box holds is read
    /// when the text box is.
    static func descendants(of node: LXNode, named names: Set<String>, limit: Int = 4096) -> [LXNode] {
        var found: [LXNode] = []
        var stack = Array(node.children.reversed())
        var visited = 0
        while let next = stack.popLast(), found.count < limit, visited < 1_000_000 {
            visited += 1
            guard next.isElement else { continue }
            if names.contains(next.name) {
                found.append(next)
                continue
            }
            let start = stack.count
            stack.append(contentsOf: next.children)
            stack[start...].reverse()
        }
        return found
    }

    /// The branch of `mc:AlternateContent` to read: the first `mc:Choice` (Word's own,
    /// richer markup; its text boxes and pictures would otherwise come twice), else the
    /// `mc:Fallback`.
    static func chosenBranch(of alternateContent: LXNode) -> LXNode? {
        alternateContent.child(named: "choice") ?? alternateContent.child(named: "fallback")
    }
}
