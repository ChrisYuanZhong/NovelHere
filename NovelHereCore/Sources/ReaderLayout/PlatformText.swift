#if canImport(UIKit)
import UIKit

/// The paragraph style the chapter's string carries (see below).
typealias PlatformParagraphStyle = NSParagraphStyle
typealias PlatformMutableParagraphStyle = NSMutableParagraphStyle
typealias PlatformTextAlignment = NSTextAlignment
typealias PlatformWritingDirection = NSWritingDirection
#elseif canImport(AppKit)
import AppKit

typealias PlatformParagraphStyle = NSParagraphStyle
typealias PlatformMutableParagraphStyle = NSMutableParagraphStyle
typealias PlatformTextAlignment = NSTextAlignment
typealias PlatformWritingDirection = NSWritingDirection
#endif

// The chapter's attributed string is read by CoreText, which the paged reader lays pages
// out with. The font key is shared with the platform's (`kCTFontAttributeName` is `.font`,
// and a `CTFont` is a `UIFont`), and so is the paragraph-style key
// (`kCTParagraphStyleAttributeName` is `.paragraphStyle`), where CoreText reads an
// `NSParagraphStyle` as it reads its own `CTParagraphStyle`; the string carries the
// former, whose values can be set and read by name. That class is the only reason the
// module imports UIKit (AppKit on the Mac, where it is tested). The text color is a
// `CGColor` under CoreText's own key.

extension NSAttributedString.Key {
    /// `kCTForegroundColorAttributeName`: the text color CoreText draws with (a `CGColor`).
    static let coreTextForegroundColor = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
    /// `kCTLanguageAttributeName`: the text's language, for line breaking and glyph forms.
    static let coreTextLanguage = NSAttributedString.Key(kCTLanguageAttributeName as String)
    /// `kCTKernAttributeName`: space added after the character, in points (an `NSNumber`);
    /// how a justified line's room is shared (`LineJustification`).
    static let coreTextKern = NSAttributedString.Key(kCTKernAttributeName as String)
    /// `kCTRunDelegateAttributeName`: the space an image takes in a line (`CTRunDelegate`).
    static let coreTextRunDelegate = NSAttributedString.Key(kCTRunDelegateAttributeName as String)
    /// The image a run delegate stands for (`LayoutImage`), drawn by `PageFrame`.
    static let readerLayoutImage = NSAttributedString.Key("NovelHereReaderLayoutImage")
    /// `kCTUnderlineStyleAttributeName`: CoreText underlines the run in its text color (a
    /// `CTUnderlineStyle` raw value).
    static let coreTextUnderlineStyle = NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)
    /// `kCTBaselineOffsetAttributeName`: how far the run's baseline is raised, in points (a
    /// superscript's; lowered when negative).
    static let coreTextBaselineOffset = NSAttributedString.Key(kCTBaselineOffsetAttributeName as String)
    /// A line through the run (the book's strikethrough), drawn by `PageFrame`: CoreText
    /// draws none. Its value is `true`.
    static let readerStrikethrough = NSAttributedString.Key("NovelHereReaderStrikethrough")
    /// The book's own color of a run, as the book gives it (a `CGColor` in sRGB), on every
    /// run of a color that is not a gray (`BookColorFitting.isNeutral`): what `PageFrame`
    /// fits the run to again where an opaque mark covers it. The run's text color is the
    /// color fitted to the page (`coreTextForegroundColor`). Its value depends on the book
    /// alone, never the theme, so the runs it splits are the same on every theme.
    static let readerBookColor = NSAttributedString.Key("NovelHereReaderBookColor")
}

extension NSParagraphStyle {
    /// A paragraph style with the reader's values; the rest are the defaults.
    /// `headIndent` is from the leading edge, `tailIndent` (0 or negative) from the trailing
    /// one, as CoreText reads them.
    static func reader(
        lineSpacing: CGFloat = 0, paragraphSpacing: CGFloat = 0, spacingBefore: CGFloat = 0,
        firstLineIndent: CGFloat = 0, alignment: NSTextAlignment = .natural, headIndent: CGFloat = 0,
        tailIndent: CGFloat = 0
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = paragraphSpacing
        style.paragraphSpacingBefore = spacingBefore
        style.firstLineHeadIndent = firstLineIndent
        style.alignment = alignment
        style.headIndent = headIndent
        style.tailIndent = tailIndent
        // An immutable copy: the chapter's string is read from several threads.
        return style.copy() as? NSParagraphStyle ?? style
    }
}
