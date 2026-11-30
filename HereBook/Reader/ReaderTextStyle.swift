import CoreModel
import ReaderFonts
import UIKit

/// What the reader sets a chapter's text from besides the chapter itself
/// (`ReaderLayout.ChapterText`'s inputs, PLAN 4.5 "Appearance"): the appearance, the colors
/// of the theme in effect, the book's language (the system font's Chinese glyph forms and
/// line breaking), the system's Bold Text, and the screen, since images are decoded no
/// larger than it can show them. The imported fonts are part of it: a face that registers
/// after the reader opened is found only when the text is set again.
///
/// Made on the main actor (`ReaderPage`) and handed to `ChapterTextLoader`, which builds the
/// text off it. The reading text keeps the appearance's size; Dynamic Type sizes the
/// reader's controls.
nonisolated struct ReaderTextStyle: Sendable, Hashable {
    var appearance: ReaderAppearance
    var palette: ReaderPalette
    /// BCP 47 (`BookMetadata.language`); nil leaves it to the system.
    var language: String?
    /// The reader's longer side in pixels: the pictures' sizes the text is laid out with
    /// are read no larger (so turning the device does not set the text again), and no
    /// picture is decoded larger; each is decoded at the size it is drawn
    /// (`ChapterTextLoader.decodedPixels`).
    var imageMaxPixels: CGFloat
    var importedFonts: [ImportedFont]
    /// Bold Text is on (Settings, Accessibility): the body is set one weight heavier.
    var boldText: Bool
    /// `AppModel.fontGeneration`: it grows when a family becomes usable in this process
    /// (an Apple font downloaded or activated, design-2 §5.4), so a page set in the system
    /// font while the family was missing is set again in it.
    var fontGeneration: Int

    init(
        appearance: ReaderAppearance, palette: ReaderPalette, language: String?, displayScale: CGFloat,
        longerSide: CGFloat, importedFonts: [ImportedFont], boldText: Bool, fontGeneration: Int = 0
    ) {
        self.appearance = appearance
        self.palette = palette
        self.language = language
        imageMaxPixels = (longerSide * displayScale).rounded(.up)
        self.importedFonts = importedFonts
        self.boldText = boldText
        self.fontGeneration = fontGeneration
    }

    /// The other style sets every character where this one does: it differs only in what
    /// `ChapterText.LayoutKey` leaves out (the theme's colors, keeping the screen on, the
    /// page turn), so the pages laid out for one are the other's (a color dragged across
    /// the picker).
    func laysOutLike(_ other: ReaderTextStyle) -> Bool {
        var same = other
        same.palette = palette
        same.appearance.theme = appearance.theme
        same.appearance.keepsScreenOn = appearance.keepsScreenOn
        same.appearance.pageTurn = appearance.pageTurn
        return same == self
    }

    /// Space left and right of the text, in points, before the screen's safe area.
    var horizontalMargin: CGFloat { CGFloat(appearance.horizontalMargin) }
}
