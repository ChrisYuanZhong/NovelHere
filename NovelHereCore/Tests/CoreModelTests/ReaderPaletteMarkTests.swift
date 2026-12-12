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

    /// requests-5 decision 40: where listening is paused, the sentence keeps a lighter mark of
    /// the same hue: halfway between the page and the playing mark on every theme, the text
    /// still at AA on it, and still apart from the page. A yellow tint hardly changes a light
    /// page's luminance, so how far it stands apart is measured per component.
    @Test func thePausedMarkIsTheListeningMarkAtHalfStrength() {
        func distance(_ first: ReaderColor, _ second: ReaderColor) -> Double {
            max(abs(first.red - second.red), abs(first.green - second.green), abs(first.blue - second.blue))
        }
        for palette in Self.palettes {
            let playing = palette.listeningHighlight
            let paused = palette.pausedListeningHighlight
            #expect(ReaderPalette.contrast(palette.text, paused) >= ReaderPalette.markedTextContrast, "\(palette)")
            // The same hue, lighter: on the line from the page to the playing mark, halfway.
            for (page, mark, mid) in [
                (palette.background.red, playing.red, paused.red), (palette.background.green, playing.green, paused.green),
                (palette.background.blue, playing.blue, paused.blue),
            ] {
                #expect(abs(mid - (page + (mark - page) * 0.5)) < 0.0001, "\(palette)")
            }
        }
        // Seen on every named theme: the paused mark stands apart from the page and from the
        // playing one (by more than 25 of 255 in some component).
        for theme in ReaderTheme.named {
            let palette = theme.palette
            #expect(distance(palette.pausedListeningHighlight, palette.background) > 0.1, "\(theme)")
            #expect(distance(palette.pausedListeningHighlight, palette.listeningHighlight) > 0.1, "\(theme)")
        }
        // 纸张: the system's yellow at 17.5 % instead of 35 %.
        let paper = ReaderTheme.paper.palette
        let expected = paper.background.mixed(with: ReaderColor(hex: 0xFFCC00), share: 0.175)
        #expect(distance(paper.pausedListeningHighlight, expected) < 0.0001)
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
