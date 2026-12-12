import EPUBImport
import Foundation

/// The document's styles (`styles.xml`): paragraph and character styles with their `basedOn`
/// chains, and the document defaults. A document without a styles part has none, and every
/// paragraph is plain body text.
struct DOCXStyles: Sendable {
    struct Style: Sendable {
        var isParagraphStyle: Bool
        /// `w:name`, lowercased. Word writes the English names of its built-in styles
        /// ("heading 1", "title", "quote") whatever the language of its user interface,
        /// while the style ids are localized ("berschrift1" in German).
        var name: String
        var basedOn: String?
        var paragraph: ParagraphProperties
        var run: RunProperties
    }

    /// What a paragraph style makes of its paragraphs, its chain applied.
    struct ParagraphStyle: Sendable {
        var paragraph: ParagraphProperties
        /// Document defaults and the chain's run properties: the base of every run.
        var run: RunProperties
        /// "heading N" in the chain (N - 1), for documents whose headings say no outline level.
        var headingNameLevel: Int?
        var isTitle: Bool
        var isQuote: Bool
    }

    /// Longest `basedOn` chain followed; longer ones (and loops) are cut there.
    static let maxChainLength = 32

    private var styles: [String: Style] = [:]
    private var defaultParagraphStyleID: String?
    private var defaultCharacterStyleID: String?
    private var defaultRun = RunProperties()
    private var defaultParagraph = ParagraphProperties()

    init(root: LXNode?) {
        guard let root else { return }
        if let defaults = root.child(named: "docdefaults") {
            defaultRun = RunProperties(defaults.child(named: "rprdefault")?.child(named: "rpr"))
            defaultParagraph = ParagraphProperties(defaults.child(named: "pprdefault")?.child(named: "ppr"))
            // A style is chosen per paragraph, never by the defaults.
            defaultParagraph.styleID = nil
        }
        for element in root.children(named: "style") {
            guard let id = element.wordAttribute("styleId"), !id.isEmpty, styles[id] == nil else { continue }
            let type = element.wordAttribute("type")?.lowercased() ?? "paragraph"
            guard type == "paragraph" || type == "character" else { continue }
            var paragraph = ParagraphProperties(element.child(named: "ppr"))
            paragraph.styleID = nil
            styles[id] = Style(
                isParagraphStyle: type == "paragraph",
                name: element.childValue("name")?.lowercased() ?? "",
                basedOn: element.childValue("basedon"),
                paragraph: paragraph,
                run: RunProperties(element.child(named: "rpr")))
            if let isDefault = element.wordAttribute("default"), ["1", "true", "on"].contains(isDefault.lowercased()) {
                if type == "paragraph", defaultParagraphStyleID == nil { defaultParagraphStyleID = id }
                if type == "character", defaultCharacterStyleID == nil { defaultCharacterStyleID = id }
            }
        }
    }

    /// The style and the styles it is based on, the most basic first.
    private func chain(_ id: String?, paragraph: Bool) -> [Style] {
        var result: [Style] = []
        var seen: Set<String> = []
        var next = id
        while let current = next, result.count < Self.maxChainLength, seen.insert(current).inserted,
              let style = styles[current], style.isParagraphStyle == paragraph {
            result.append(style)
            next = style.basedOn
        }
        return result.reversed()
    }

    /// A paragraph style, or the default paragraph style for nil or an unknown id.
    func paragraphStyle(_ id: String?) -> ParagraphStyle {
        var styles = chain(id, paragraph: true)
        if styles.isEmpty { styles = chain(defaultParagraphStyleID, paragraph: true) }
        var paragraph = defaultParagraph
        var run = defaultRun
        for style in styles {
            paragraph = style.paragraph.merged(over: paragraph)
            run = style.run.merged(over: run)
        }
        let names = styles.reversed().map(\.name)
        let headingLevel = names.lazy.compactMap(Self.headingLevel(name:)).first
        return ParagraphStyle(
            paragraph: paragraph, run: run, headingNameLevel: headingLevel,
            isTitle: names.contains("title"),
            isQuote: names.contains { $0 == "quote" || $0 == "intense quote" })
    }

    /// A character style's chain of run properties; the default character style for nil.
    func characterRun(_ id: String?) -> RunProperties {
        var run = RunProperties()
        for style in chain(id ?? defaultCharacterStyleID, paragraph: false) {
            run = style.run.merged(over: run)
        }
        return run
    }

    /// "heading 1" ... "heading 9" -> 0 ... 8.
    static func headingLevel(name: String) -> Int? {
        guard name.hasPrefix("heading") else { return nil }
        let rest = name.dropFirst("heading".count).trimmingCharacters(in: .whitespaces)
        guard let level = Int(rest), (1...9).contains(level) else { return nil }
        return level - 1
    }
}
