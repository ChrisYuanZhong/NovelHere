import Foundation
import libxml2

/// A parsed libxml2 document. Frees the tree on deinit; nodes keep their document alive.
/// Public for the other markup formats (FB2, DOCX, MOBI's HTML), which parse with the same
/// safe options.
public final class LXDocument {
    fileprivate let pointer: xmlDocPtr
    /// False if the parser had to recover from an error, in which case content may be missing.
    public let isWellFormed: Bool

    private init(pointer: xmlDocPtr, isWellFormed: Bool) {
        self.pointer = pointer
        self.isWellFormed = isWellFormed
    }

    deinit {
        xmlFreeDoc(pointer)
    }

    private static let libraryReady: Void = xmlInitParser()

    /// XML parser in recover mode. Never touches the network and never loads a DTD or an
    /// external entity (neither DTDLOAD nor NOENT is set). Named HTML entities are rewritten
    /// to character references first, because without the XHTML DTD they would be undeclared,
    /// and stray ampersands are escaped.
    /// - Parameter encoding: read the bytes in this encoding (an IANA name) whatever their
    ///   XML declaration says; nil follows the declaration.
    public static func parseXML(_ data: Data, encoding: String? = nil) -> LXDocument? {
        var options = XML_PARSE_RECOVER.rawValue | XML_PARSE_NONET.rawValue
            | XML_PARSE_NOERROR.rawValue | XML_PARSE_NOWARNING.rawValue | XML_PARSE_NOCDATA.rawValue
        if encoding != nil { options |= XML_PARSE_IGNORE_ENC.rawValue }
        return read(HTMLEntities.sanitizingReferences(in: data)) { base, count in
            guard let context = xmlNewParserCtxt() else { return nil }
            defer { xmlFreeParserCtxt(context) }
            guard let document = xmlCtxtReadMemory(context, base, count, nil, encoding, Int32(bitPattern: options)) else { return nil }
            return LXDocument(pointer: document, isWellFormed: context.pointee.wellFormed != 0)
        }
    }

    /// Lenient HTML parser, for documents the XML parser could not make sense of.
    /// - Parameter encoding: read the bytes in this encoding (an IANA name), as for an XHTML
    ///   document whose XML declaration names it; nil reads valid UTF-8 as UTF-8, other bytes
    ///   as their `<meta>` charset says (else Latin-1).
    public static func parseHTML(_ data: Data, encoding: String? = nil) -> LXDocument? {
        let options = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NONET.rawValue
            | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        // Without a declared charset libxml2 assumes Latin-1; books are almost always UTF-8.
        let encoding: String? = encoding ?? (String(data: data, encoding: .utf8) != nil ? "UTF-8" : nil)
        return read(data) { base, count in
            htmlReadMemory(base, count, nil, encoding, Int32(bitPattern: options))
                .map { LXDocument(pointer: $0, isWellFormed: false) }
        }
    }

    private static func read(_ data: Data, with parse: (UnsafePointer<CChar>, Int32) -> LXDocument?) -> LXDocument? {
        _ = libraryReady
        guard !data.isEmpty, data.count < Int(Int32.max) else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> LXDocument? in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return nil }
            return parse(base, Int32(raw.count))
        }
    }

    public var root: LXNode? {
        xmlDocGetRootElement(pointer).map { LXNode(pointer: $0, document: self) }
    }
}

public struct LXNode {
    public enum Kind { case element, text, entityReference, other }

    /// Longest entity value (UTF-8 bytes) that `internalEntityText` returns.
    public static let maxEntityTextBytes = 4096

    /// libxml2 refuses to nest deeper than 256 without XML_PARSE_HUGE; recursive helpers stop there too.
    public static let maxDepth = 256

    fileprivate let pointer: xmlNodePtr
    public let document: LXDocument

    public var kind: Kind {
        let type = pointer.pointee.type
        if type == XML_ELEMENT_NODE { return .element }
        if type == XML_TEXT_NODE || type == XML_CDATA_SECTION_NODE { return .text }
        // Entity references are never expanded by the parser: that is where XML bombs live.
        if type == XML_ENTITY_REF_NODE { return .entityReference }
        return .other
    }

    /// The literal value of an entity declared in the document's own DTD subset, for a
    /// reference to it. Nil for external entities, for values that refer to other entities or
    /// hold markup, and for long values: only plain text is ever returned, and callers bound
    /// how much of it they take.
    public var internalEntityText: String? {
        guard pointer.pointee.type == XML_ENTITY_REF_NODE, let name = pointer.pointee.name,
              let entity = xmlGetDocEntity(document.pointer, name),
              entity.pointee.etype == XML_INTERNAL_GENERAL_ENTITY,
              let content = entity.pointee.content,
              entity.pointee.length > 0, Int(entity.pointee.length) <= Self.maxEntityTextBytes else { return nil }
        var text = String(cString: content)
        guard !text.contains("<") else { return nil }
        for (reference, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'")] {
            text = text.replacingOccurrences(of: reference, with: character)
        }
        guard !text.replacingOccurrences(of: "&amp;", with: "").contains("&") else { return nil }
        return text.replacingOccurrences(of: "&amp;", with: "&")
    }

    public var isElement: Bool { pointer.pointee.type == XML_ELEMENT_NODE }

    /// Lowercased local name. A prefix left in the name by an undeclared namespace is cut off.
    public var name: String {
        guard let raw = pointer.pointee.name else { return "" }
        let name = String(cString: raw)
        if let colon = name.lastIndex(of: ":") {
            return name[name.index(after: colon)...].lowercased()
        }
        return name.lowercased()
    }

    /// Character data of a text or CDATA node.
    public var text: String {
        guard kind == .text, let content = pointer.pointee.content else { return "" }
        return String(cString: content)
    }

    /// Child nodes of an element; empty for every other node type.
    public var children: LXNodeSequence {
        LXNodeSequence(upcoming: isElement ? pointer.pointee.children : nil, document: document)
    }

    public func child(named name: String) -> LXNode? {
        children.first { $0.isElement && $0.name == name }
    }

    public func children(named name: String) -> [LXNode] {
        children.filter { $0.isElement && $0.name == name }
    }

    /// Attribute value, text only. `prefix` selects a namespaced attribute such as `epub:type`,
    /// matched by prefix whether or not the namespace was declared.
    public func attribute(_ name: String, prefix: String? = nil) -> String? {
        guard isElement else { return nil }
        var attribute = pointer.pointee.properties
        while let current = attribute {
            defer { attribute = current.pointee.next }
            guard let rawName = current.pointee.name else { continue }
            let attributeName = String(cString: rawName)
            let attributePrefix = current.pointee.ns?.pointee.prefix.map { String(cString: $0) }
            let matches: Bool
            if let prefix {
                matches = (attributeName == name && attributePrefix == prefix) || attributeName == "\(prefix):\(name)"
            } else {
                matches = attributeName == name && attributePrefix == nil
            }
            guard matches else { continue }

            var value = ""
            var part = current.pointee.children
            while let node = part {
                if node.pointee.type == XML_TEXT_NODE || node.pointee.type == XML_CDATA_SECTION_NODE,
                   let content = node.pointee.content {
                    value += String(cString: content)
                }
                part = node.pointee.next
            }
            return value
        }
        return nil
    }

    /// Space-separated tokens of an attribute, lowercased.
    public func tokens(_ name: String, prefix: String? = nil) -> [String] {
        guard let value = attribute(name, prefix: prefix) else { return [] }
        return value.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// All descendant text, concatenated in document order.
    public var textContent: String {
        var result = ""
        collectText(into: &result, depth: 0)
        return result
    }

    private func collectText(into result: inout String, depth: Int) {
        switch kind {
        case .text:
            result += text
        case .element where depth < Self.maxDepth:
            for child in children {
                child.collectText(into: &result, depth: depth + 1)
            }
        default:
            break
        }
    }

    /// Descendant elements with this name in document order, the receiver excluded.
    public func descendants(named name: String) -> [LXNode] {
        var result: [LXNode] = []
        collectDescendants(named: name, into: &result, depth: 0, firstOnly: false)
        return result
    }

    public func firstDescendant(named name: String) -> LXNode? {
        var result: [LXNode] = []
        collectDescendants(named: name, into: &result, depth: 0, firstOnly: true)
        return result.first
    }

    private func collectDescendants(named name: String, into result: inout [LXNode], depth: Int, firstOnly: Bool) {
        guard depth < Self.maxDepth else { return }
        for child in children where child.isElement {
            if child.name == name {
                result.append(child)
            }
            if firstOnly && !result.isEmpty { return }
            child.collectDescendants(named: name, into: &result, depth: depth + 1, firstOnly: firstOnly)
            if firstOnly && !result.isEmpty { return }
        }
    }
}

public struct LXNodeSequence: Sequence, IteratorProtocol {
    fileprivate var upcoming: xmlNodePtr?
    fileprivate let document: LXDocument

    public mutating func next() -> LXNode? {
        guard let current = upcoming else { return nil }
        upcoming = current.pointee.next
        return LXNode(pointer: current, document: document)
    }
}

extension LXNode {
    /// The element has at least one attribute. Most elements of a book have none, and the
    /// style cascade skips its attribute lookups for them.
    public var hasAttributes: Bool {
        isElement && pointer.pointee.properties != nil
    }

    /// Every attribute of the element in document order: names as written (with a prefix,
    /// "prefix:name"), values as text. Empty for other node types.
    public var attributeList: [(name: String, value: String)] {
        guard isElement else { return [] }
        var result: [(name: String, value: String)] = []
        var attribute = pointer.pointee.properties
        while let current = attribute, result.count < 1024 {
            defer { attribute = current.pointee.next }
            guard let rawName = current.pointee.name else { continue }
            var name = String(cString: rawName)
            if let prefix = current.pointee.ns?.pointee.prefix {
                name = String(cString: prefix) + ":" + name
            }
            var value = ""
            var part = current.pointee.children
            while let node = part {
                if node.pointee.type == XML_TEXT_NODE || node.pointee.type == XML_CDATA_SECTION_NODE,
                   let content = node.pointee.content {
                    value += String(cString: content)
                }
                part = node.pointee.next
            }
            result.append((name, value))
        }
        return result
    }

    /// The parent element; nil at the root.
    public var parentElement: LXNode? {
        guard let parent = pointer.pointee.parent, parent.pointee.type == XML_ELEMENT_NODE else { return nil }
        return LXNode(pointer: parent, document: document)
    }
}
