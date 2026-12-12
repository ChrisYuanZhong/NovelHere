import CoreModel
import Foundation

/// One (X)HTML document converted to the internal model: what an EPUB chapter becomes, for
/// the other formats that carry their text as HTML (MOBI and AZW3, single HTML files).
public struct HTMLDocument: Sendable, Equatable {
    /// Normalized display text (`TextNormalizer`).
    public var text: String
    public var styleRuns: [ChapterContent.StyleRun]
    public var attachments: [ChapterContent.Attachment]
    /// Element id (and `<a name>`) -> UTF-16 offset in `text` of the first character at or
    /// after the element.
    public var anchors: [String: Int]
    /// Text of the first heading (or its `title` attribute if the heading is empty).
    public var headingTitle: String?
    /// `<head><title>`.
    public var documentTitle: String?
    /// `epub:type` tokens on `<body>` and on the wrappers that open before any content.
    public var leadingTypes: Set<String>

    public init(
        text: String = "", styleRuns: [ChapterContent.StyleRun] = [], attachments: [ChapterContent.Attachment] = [],
        anchors: [String: Int] = [:], headingTitle: String? = nil, documentTitle: String? = nil,
        leadingTypes: Set<String> = []
    ) {
        self.text = text
        self.styleRuns = styleRuns
        self.attachments = attachments
        self.anchors = anchors
        self.headingTitle = headingTitle
        self.documentTitle = documentTitle
        self.leadingTypes = leadingTypes
    }
}

/// How a document's markup is read.
public enum HTMLSyntax: Sendable {
    /// XHTML, as EPUB books have it: the XML parser, and the HTML parser for a document the
    /// XML parser cannot read whole.
    case xhtml
    /// HTML that is never XHTML (MOBI 6 books): the HTML parser alone. Read as XML, an
    /// unquoted attribute value (`<a filepos=0000012345>`) would be text and what follows
    /// its element lost, and an unclosed `<p>` would hold the paragraphs after it.
    case html
}

/// The EPUB content converter, for other formats.
public enum HTMLConverter {
    /// Converts one document the way an EPUB chapter is converted.
    ///
    /// - Parameters:
    ///   - resolveResource: an href in the document (an image's `src`, a stylesheet's
    ///     `href`) to the name the book's `resource(named:)` takes; nil when the book has
    ///     no such resource.
    ///   - loadStylesheet: the bytes of a stylesheet by the name `resolveResource` gave;
    ///     nil when it cannot be read. The book's styles are taken from these, from
    ///     `<style>` elements and from `style` attributes (decision 70). An `@import` in a
    ///     sheet is resolved with `resolveResource` too.
    ///   - stylesheetCache: where parsed sheets are kept by name. Pass one cache for all the
    ///     documents of a book so each sheet is parsed once; without it every call parses
    ///     the sheets its document links.
    ///   - syntax: how the markup is read; XHTML unless the format's HTML never is.
    /// - Returns: nil only when the bytes are no document at all.
    public static func convert(
        _ data: Data,
        resolveResource: @escaping (String) -> String?,
        loadStylesheet: @escaping (String) -> Data? = { _ in nil },
        stylesheetCache: HTMLStylesheetCache? = nil,
        syntax: HTMLSyntax = .xhtml
    ) -> HTMLDocument? {
        let cache = stylesheetCache ?? HTMLStylesheetCache()
        func sheet(_ href: String) -> (sheet: CSSStyleSheet, name: String)? {
            guard let name = resolveResource(href),
                  let sheet = cache.sheet(named: name, load: { loadStylesheet(name) })
            else { return nil }
            return (sheet, name)
        }
        let stylesheets = StylesheetSource(linked: { sheet($0) }, imported: { href, _ in sheet(href) })
        guard let converted = ContentConverter.convert(
            data, resolveResource: resolveResource, stylesheets: stylesheets, syntax: syntax)
        else { return nil }
        return HTMLDocument(
            text: converted.text, styleRuns: converted.styleRuns, attachments: converted.attachments,
            anchors: converted.anchors, headingTitle: converted.headingTitle, documentTitle: converted.documentTitle,
            leadingTypes: converted.leadingTypes)
    }

    /// The bytes `convert` hands its parsers (`ContentConverter.preparedForParsers`): legacy
    /// text without an XML declaration, and UTF-8 with a few damaged bytes, as UTF-8; else
    /// the bytes as they are, with the encoding their XML declaration names. So that what
    /// else a format reads of the same file (an HTML file's head) decodes as its text does.
    package static func preparedForParsers(_ data: Data) -> (data: Data, encoding: String?) {
        ContentConverter.preparedForParsers(data)
    }
}
