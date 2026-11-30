import Testing
@testable import CoreModel

/// The colors under and beside a theme's text (`ReaderPalette+Marks`): the text keeps
/// WCAG AA's 4.5:1 on every mark of every theme, and the marks can still be seen.
struct ReaderPaletteMarkTests {
    /// A user theme with a page color and the automatic text color (design-2 §4.1).
    static func customColorTheme(_ color: ReaderColor) -> ReaderTheme {
        .user(UserTheme(name: nil, page: .color(color)))
    }

    /// The named themes and a sweep of a user's own colors, light, mid-tone and dark.
    static let palettes: [ReaderPalette] = ReaderTheme.named.map(\.palette)
        + stride(from: 0, through: 0xFF, by: 0x11).flatMap { level in
            [
                Self.customColorTheme(ReaderColor(hex: UInt32(level) * 0x010101)).palette,
                Self.customColorTheme(ReaderColor(hex: UInt32(level) << 16 | 0x3366)).palette,
                Self.customColorTheme(ReaderColor(hex: UInt32(level) << 8 | 0x330066)).palette,
            ]
        }

    @Test func markedTextKeepsAAContrastOnEveryTheme() {
        for palette in Self.palettes {
            for mark in [palette.listeningHighlight, palette.searchHighlight, palette.selectionHighlight] {
                #expect(ReaderPalette.contrast(palette.text, mark) >= ReaderPalette.minimumContrast, "\(palette)")
            }
        }
    }

    /// The dark themes used to draw the system's yellow at 35 %, which left 纯黑's text at
    /// 3.56:1 under it (measured): the tint is weaker there, but still stands out.
    @Test func theDarkThemesGetAWeakerTintThatStillShows() {
        for theme in [ReaderTheme.dark, .black] {
            let palette = theme.palette
            let yellow35 = palette.background.mixed(with: ReaderColor(hex: 0xFFCC00), share: 0.35)
            #expect(ReaderPalette.contrast(palette.text, yellow35) < ReaderPalette.minimumContrast)
            for mark in [palette.listeningHighlight, palette.searchHighlight] {
                #expect(ReaderPalette.contrast(mark, palette.background) > 1.5)
            }
        }
    }

    /// Where the text allows it the marks are as before: the light themes keep 35 % yellow.
    @Test func lightThemesKeepTheirTint() {
        let paper = ReaderTheme.paper.palette
        #expect(paper.listeningHighlight == paper.background.mixed(with: ReaderColor(hex: 0xFFCC00), share: 0.35))
        #expect(paper.searchHighlight == paper.background.mixed(with: ReaderColor(hex: 0xFF9500), share: 0.45))
    }

    /// A mid-tone color of the user's with white text has no room for a light tint: the
    /// sentence is marked darker instead, which raises the text's contrast.
    @Test func aMidToneColorIsMarkedDarker() {
        let palette = Self.customColorTheme(ReaderColor(hex: 0x6E6E6E)).palette
        #expect(palette.text == ReaderColor(hex: 0xFFFFFF))
        #expect(palette.listeningHighlight.luminance < palette.background.luminance)
        #expect(ReaderPalette.contrast(palette.listeningHighlight, palette.background) > 1.3)
    }

    /// The footer was the text color at half opacity, under 4.5:1 on every theme (2.68:1 on
    /// 羊皮纸, measured); it is faded only as far as AA allows, and not at all under Increase
    /// Contrast.
    @Test func theFooterKeepsAAContrast() {
        for palette in Self.palettes {
            let footer = palette.footerText(increasedContrast: false)
            #expect(ReaderPalette.contrast(footer, palette.background) >= ReaderPalette.minimumContrast)
            #expect(palette.footerText(increasedContrast: true) == palette.text)
        }
        let parchment = ReaderTheme.parchment.palette
        #expect(parchment.footerText(increasedContrast: false) != parchment.text)
    }

    @Test func mixingLaysOneColorOverAnother() {
        let black = ReaderColor(hex: 0x000000)
        let white = ReaderColor(hex: 0xFFFFFF)
        #expect(black.mixed(with: white, share: 0.5) == ReaderColor(red: 0.5, green: 0.5, blue: 0.5))
        #expect(black.mixed(with: white, share: 2) == white)
        #expect(black.mixed(with: white, share: -1) == black)
    }
}
