import CoreModel
import ReaderFonts
import UIKit

/// What the reader sets a chapter's text from besides the chapter itself
/// (`ReaderLayout.ChapterText`'s inputs, PLAN 4.5 "Appearance"): the appearance (its Book
/// Formatting switch included, decision 70), the colors of the theme in effect, the book's
/// language (the system font's Chinese glyph forms and line breaking), the system's Bold
/// Text and Increase Contrast (the book's colors are fitted to 7:1 under it), and the
/// screen, since images are decoded no larger than it can show them. The font's use in this
/// process is part of it (`FontUse`): a face that registers after the reader opened is
/// found only when the text is set again.
///
/// It holds only what changes the text, so an equal style is the same text: keeping the
/// screen on and the page turn are left out of the appearance (as `ChapterText` leaves them
/// out of its layout), and of the fonts only the one the appearance names counts.
///
/// Made on the main actor (`ReaderPage`) and handed to `ChapterTextLoader`, which builds the
/// text off it. The reading text keeps the appearance's size; Dynamic Type sizes the
/// reader's controls.
nonisolated struct ReaderTextStyle: Sendable, Hashable {
    /// The font the appearance names, as far as this process can use it now.
    enum FontUse: Hashable, Sendable {
        case system
        /// A family the system has, or will once downloaded or activated (Apple's fonts,
        /// design-2 §5.4): set again when it becomes usable.
        case family(String, usable: Bool)
        /// An imported face, once it is imported and registered (nil before, or once it is
        /// deleted): set again when that changes, not when another font is imported.
        case imported(ImportedFont?)

        /// What `font` comes to in this process: `imported` the imported fonts, `isUsable`
        /// whether a family can be used now.
        init(_ font: ReaderFont, imported: [ImportedFont], isUsable: (String) -> Bool) {
            switch font {
            case .system: self = .system
            case .family(let family): self = .family(family, usable: isUsable(family))
            case .imported(let name): self = .imported(imported.first { $0.postScriptName == name })
            }
        }
    }

    /// The appearance, without what does not change the text (`pageTurn`, `keepsScreenOn`).
    private(set) var appearance: ReaderAppearance
    var palette: ReaderPalette
    /// BCP 47 (`BookMetadata.language`); nil leaves it to the system.
    var language: String?
    /// The screen's longer side in pixels: the pictures' sizes the text is laid out with
    /// are read no larger (so turning the device does not set the text again), and no
    /// picture is decoded larger; each is decoded at the size it is drawn
    /// (`ChapterTextLoader.decodedPixels`).
    var imageMaxPixels: CGFloat
    var font: FontUse
    /// Bold Text is on (Settings, Accessibility): the body is set one weight heavier.
    var boldText: Bool
    /// Increase Contrast is on (Settings, Accessibility): the book's own colors are fitted
    /// to 7:1 on the page rather than 4.5:1. Colors only: it lays out alike.
    var increasedContrast: Bool

    init(
        appearance: ReaderAppearance, palette: ReaderPalette, language: String?, displayScale: CGFloat,
        longerSide: CGFloat, font: FontUse, boldText: Bool, increasedContrast: Bool = false
    ) {
        self.appearance = Self.textAppearance(appearance)
        self.palette = palette
        self.language = language
        imageMaxPixels = (longerSide * displayScale).rounded(.up)
        self.font = font
        self.boldText = boldText
        self.increasedContrast = increasedContrast
    }

    /// The appearance as far as it sets the text: the page turn and keeping the screen on
    /// fixed, as `ChapterText`'s layout key has them.
    static func textAppearance(_ appearance: ReaderAppearance) -> ReaderAppearance {
        var text = appearance
        text.pageTurn = .slide
        text.keepsScreenOn = false
        return text
    }

    /// The other style sets every character where this one does: it differs only in the
    /// theme's colors or Increase Contrast, which colors the book's text only
    /// (`ChapterText.LayoutKey` leaves them out), so the pages laid out for one are the
    /// other's (a color dragged across the picker). The Book Formatting switch moves
    /// characters: it is part of the appearance compared.
    func laysOutLike(_ other: ReaderTextStyle) -> Bool {
        var same = other
        same.palette = palette
        same.appearance.themes = appearance.themes
        same.increasedContrast = increasedContrast
        return same == self
    }

    /// Space left and right of the text, in points, before the screen's safe area.
    var horizontalMargin: CGFloat { CGFloat(appearance.horizontalMargin) }
}
