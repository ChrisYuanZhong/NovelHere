import Foundation

/// Reads the SSML body template of a stored config (`StoredConfigReader`).
enum SSMLTemplate {
    enum Voice: Equatable {
        case literal(String)
        /// `%@voiceName&`: the voice comes from the config's `voiceList`.
        case placeholder
    }

    struct Parsed: Equatable {
        var voice: Voice
        var language: String?
        var style: String?
        var styleDegree: String?
        var role: String?
        /// `<lang xml:lang>`: the language a multilingual voice always speaks.
        var speakingLanguage: String?
        var pitch: String?
        var rate: String?
    }

    static let contentPlaceholder = "%@content&"
    static let voicePlaceholder = "%@voiceName&"
    static let bareTextPlaceholder = "%@"
    static let msttsNamespace = "https://www.w3.org/2001/mstts"

    // Private-use characters stand in for the placeholders while the template is parsed as XML
    // (the placeholders contain a bare "&").
    private static let contentSentinel = "\u{E000}c\u{E001}"
    private static let voiceSentinel = "\u{E000}v\u{E001}"

    static func parse(_ template: String, wrapperFormat: String? = nil) throws(UnsupportedReason) -> Parsed {
        for name in placeholderNames(in: template) + placeholderNames(in: wrapperFormat ?? "")
        where name != "content" && name != "voiceName" {
            throw .unknownPlaceholder(name)
        }
        var text = template
            .replacingOccurrences(of: voicePlaceholder, with: voiceSentinel)
            .replacingOccurrences(of: contentPlaceholder, with: contentSentinel)
            .replacingOccurrences(of: bareTextPlaceholder, with: contentSentinel)
        if let wrapperFormat {
            let wrapper = wrapperFormat
                .replacingOccurrences(of: voicePlaceholder, with: voiceSentinel)
                .replacingOccurrences(of: bareTextPlaceholder, with: contentSentinel)
            text = text.replacingOccurrences(of: contentSentinel, with: wrapper)
        }
        guard text.contains("<speak") else { throw .notSSML }
        let slots = text.components(separatedBy: contentSentinel).count - 1
        guard slots > 0 else { throw .noTextPlaceholder }
        guard slots == 1 else { throw .unsupportedSSML("more than one text placeholder") }

        let builder = TreeBuilder()
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = builder
        let parsedOK = parser.parse()
        if builder.tooDeep { throw .unsupportedSSML("elements nested too deeply") }
        guard parsedOK, let speak = builder.root, speak.name == "speak" else { throw .notSSML }
        // Namespace declarations change nothing; anything else would be dropped silently.
        if let extra = speak.attributes.keys.sorted().first(where: {
            !["version", "xml:lang", "xmlns"].contains($0) && !$0.hasPrefix("xmlns:")
        }) {
            throw .unsupportedSSML("<speak \(extra)=>")
        }

        guard speak.text.trimmed.isEmpty, speak.elements.count == 1, let voice = speak.elements.first,
              voice.name == "voice" else {
            throw .unsupportedSSML("<speak> must hold exactly one <voice>")
        }
        guard let voiceName = voice.attributes["name"]?.trimmed.nonEmpty else {
            throw .unsupportedSSML("<voice> has no name")
        }
        try requireOnly(["name"], in: voice)
        var parsed = Parsed(voice: voiceName == voiceSentinel ? .placeholder : .literal(voiceName))
        if case let .literal(name) = parsed.voice, name.contains("\u{E000}") {
            throw .unsupportedSSML("placeholder inside a voice name")
        }
        parsed.language = speak.attributes["xml:lang"]?.trimmed.nonEmpty

        var node = voice
        var sawExpressAs = false
        var sawLang = false
        var sawProsody = false
        while true {
            if node.elements.isEmpty {
                guard node.text.trimmed == contentSentinel else {
                    throw .unsupportedSSML("fixed text next to the text placeholder")
                }
                break
            }
            guard node.elements.count == 1, node.text.trimmed.isEmpty, let child = node.elements.first else {
                throw .unsupportedSSML("unexpected content inside <\(node.name)>")
            }
            switch child.name {
            case "mstts:express-as" where !sawExpressAs:
                sawExpressAs = true
                try requireOnly(["style", "styledegree", "role"], in: child)
                parsed.style = child.attributes["style"]?.trimmed.nonEmpty
                parsed.styleDegree = child.attributes["styledegree"]?.trimmed.nonEmpty
                parsed.role = child.attributes["role"]?.trimmed.nonEmpty
            case "lang" where !sawLang:
                sawLang = true
                try requireOnly(["xml:lang"], in: child)
                guard let language = child.attributes["xml:lang"]?.trimmed.nonEmpty else {
                    throw .unsupportedSSML("<lang> has no xml:lang")
                }
                parsed.speakingLanguage = language
            case "prosody" where !sawProsody:
                sawProsody = true
                try requireOnly(["pitch", "rate"], in: child)
                parsed.pitch = meaningfulProsody(child.attributes["pitch"], isRate: false)
                parsed.rate = meaningfulProsody(child.attributes["rate"], isRate: true)
            default:
                throw .unsupportedSSML("<\(child.name)>")
            }
            node = child
        }
        let all = [
            parsed.language, parsed.style, parsed.styleDegree, parsed.role, parsed.speakingLanguage, parsed.pitch,
            parsed.rate,
        ]
        guard !all.contains(where: { $0?.contains("\u{E000}") == true }) else {
            throw .unsupportedSSML("placeholder inside an attribute")
        }
        return parsed
    }

    /// Names of `%@name&` placeholders, in order.
    static func placeholderNames(in template: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "%@([A-Za-z_][A-Za-z0-9_]*)&") else { return [] }
        return regex.matches(in: template, range: NSRange(template.startIndex..., in: template)).compactMap {
            Range($0.range(at: 1), in: template).map { String(template[$0]) }
        }
    }

    private static func requireOnly(_ allowed: Set<String>, in node: Node) throws(UnsupportedReason) {
        if let extra = node.attributes.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw .unsupportedSSML("<\(node.name) \(extra)=>")
        }
    }

    /// nil for values that change nothing ("0%", "+0Hz", "default", "medium", rate "1"), so the
    /// request carries (and is billed for) no empty wrapper.
    static func meaningfulProsody(_ value: String?, isRate: Bool) -> String? {
        guard let value = value?.trimmed.nonEmpty else { return nil }
        let lower = value.lowercased()
        if lower == "default" || lower == "medium" { return nil }
        let zero = #"^[+-]?0+(\.0+)?(%|hz|st)$"#
        let one = #"^\+?1(\.0+)?$"#
        if lower.range(of: zero, options: .regularExpression) != nil { return nil }
        if isRate, lower.range(of: one, options: .regularExpression) != nil { return nil }
        return value
    }

    // MARK: XML tree

    private final class Node {
        let name: String
        let attributes: [String: String]
        var elements: [Node] = []
        var text = ""

        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }
    }

    private final class TreeBuilder: NSObject, XMLParserDelegate {
        /// speak > voice > express-as > lang > prosody is 5 levels; a deeper tree is never built,
        /// because releasing a long chain of nodes recurses.
        static let maxDepth = 8

        var root: Node?
        private(set) var tooDeep = false
        private var stack: [Node] = []

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
        ) {
            guard stack.count < Self.maxDepth else {
                tooDeep = true
                parser.abortParsing()
                return
            }
            let node = Node(name: elementName, attributes: attributeDict)
            if let parent = stack.last { parent.elements.append(node) } else if root == nil { root = node }
            stack.append(node)
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            stack.last?.text += String(decoding: CDATABlock, as: UTF8.self)
        }
    }
}
