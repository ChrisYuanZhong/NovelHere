import Testing
@testable import CoreModel

/// The book's own colors fitted to the reader's page (decision 70, "Adapted to theme"):
/// every fitted color reads at 4.5:1 (7:1 under Increase Contrast) on every theme, keeps
/// its hue, moves no further than it must, and grays become the theme's text. The marks a
/// sentence is drawn on do not pale it on the page: a color under a mark is fitted to that
/// mark alone, at the same target.
@Suite struct BookColorFittingTests {
    /// The colors of the owner's example book, chromatic and gray.
    static let bookColors: [UInt32] = [
        0xB50A02, 0x4169E1, 0x191970, 0x8B2B22, 0xC0392B, 0x002FA7, 0x008080, 0xFF0000, 0x333333, 0x000000, 0xFFFFFF,
    ]
    static let grays: Set<UInt32> = [0x333333, 0x000000, 0xFFFFFF]

    /// The five built-ins, user themes with a page color (light, mid-tone, dark, tinted) and
    /// the automatic text, a user theme with its own text color, and picture themes (their
    /// palette's page is the picture's average color).
    static let palettes: [ReaderPalette] = ReaderTheme.named.map(\.palette)
        + [0xFFFFFF, 0xDDEEFF, 0x808080, 0x5A6B7C, 0x2A1B3D, 0x102030, 0xFFE4B5].map { hex in
            UserTheme(name: nil, page: .color(ReaderColor(hex: hex))).palette
        }
        + [
            UserTheme(name: nil, page: .color(ReaderColor(hex: 0x1B2A1B)), text: ReaderColor(hex: 0xE8F0E0)).palette,
            UserTheme(
                name: nil, page: .image(ThemeImage(fileName: "a.jpg", averageColor: ReaderColor(hex: 0x6B8CA8)))
            ).palette,
            UserTheme(
                name: nil, page: .image(ThemeImage(fileName: "b.jpg", averageColor: ReaderColor(hex: 0xD9C7A0)))
            ).palette,
        ]

    /// The difference of two hues in degrees, 0...180.
    static func hueDistance(_ first: Double, _ second: Double) -> Double {
        let difference = abs(first - second).truncatingRemainder(dividingBy: 360)
        return min(difference, 360 - difference)
    }

    @Test(arguments: [false, true])
    func everyFittedColorReadsOnEveryPage(increasedContrast: Bool) {
        let target = increasedContrast ? 7.0 : 4.5
        for palette in Self.palettes {
            // Not every custom page leaves room for 7:1 in every hue; the theme's own text is
            // the measure there.
            let reachable = ReaderPalette.contrast(ReaderColor(hex: 0), palette.background) >= target + 0.2
                || ReaderPalette.contrast(ReaderColor(hex: 0xFFFFFF), palette.background) >= target + 0.2
            for hex in Self.bookColors {
                let source = ReaderColor(hex: hex)
                let fitted = palette.fittedBookColor(source, increasedContrast: increasedContrast)
                let label = "\(String(hex, radix: 16)) on \(palette.background)"
                if Self.grays.contains(hex) {
                    #expect(fitted == palette.text, "\(label)")
                    continue
                }
                guard fitted != palette.text else {
                    #expect(!reachable, "\(label): fell back to the text color")
                    continue
                }
                #expect(ReaderPalette.contrast(fitted, palette.background) >= target, "\(label)")
                let before = OKLCH(source)
                let after = OKLCH(fitted)
                if after.chroma > 0.02 {
                    #expect(Self.hueDistance(before.hue, after.hue) < 3, "\(label): hue \(before.hue) -> \(after.hue)")
                }
            }
        }
    }

    @Test func theBuiltInThemesFitEveryColorOfTheExampleBook() {
        for theme in ReaderTheme.named {
            let palette = theme.palette
            for increasedContrast in [false, true] {
                for hex in Self.bookColors where !Self.grays.contains(hex) {
                    let fitted = palette.fittedBookColor(ReaderColor(hex: hex), increasedContrast: increasedContrast)
                    #expect(fitted != palette.text, "\(theme) \(String(hex, radix: 16))")
                    #expect(OKLCH(fitted).chroma > BookColorFitting.neutralChroma / 2, "\(theme) \(String(hex, radix: 16))")
                }
            }
        }
    }

    @Test func grayColorsTakeTheTextColor() {
        for palette in Self.palettes {
            for gray in [0x000000, 0x333333, 0x1A1A1A, 0x777777, 0xCCCCCC, 0xFFFFFF, 0x5A5448] as [UInt32] {
                #expect(BookColorFitting.isNeutral(ReaderColor(hex: gray)))
                #expect(palette.fittedBookColor(ReaderColor(hex: gray), increasedContrast: false) == palette.text)
            }
        }
        for color in [0xB50A02, 0x4169E1, 0x008080, 0x8B2B22] as [UInt32] {
            #expect(!BookColorFitting.isNeutral(ReaderColor(hex: color)))
        }
    }

    /// Colors that already read on the page are drawn as published; and a fitted color
    /// reads, so fitting it again keeps it.
    @Test func aColorThatReadsIsKept() {
        let paper = ReaderTheme.paper.palette
        for hex in [0x191970, 0x8B2B22, 0x002FA7, 0x800000] as [UInt32] {
            #expect(paper.fittedBookColor(ReaderColor(hex: hex), increasedContrast: false) == ReaderColor(hex: hex))
        }
        let black = ReaderTheme.black.palette
        #expect(black.fittedBookColor(ReaderColor(hex: 0xE9967A), increasedContrast: false) == ReaderColor(hex: 0xE9967A))
        for theme in ReaderTheme.named {
            for hex in Self.bookColors where !Self.grays.contains(hex) {
                let fitted = theme.palette.fittedBookColor(ReaderColor(hex: hex), increasedContrast: false)
                #expect(theme.palette.fittedBookColor(fitted, increasedContrast: false) == fitted, "\(theme)")
            }
        }
    }

    /// A color that does not read moves just far enough: the result is barely over the
    /// target on the page, and on the side away from it.
    @Test func aColorMovesJustFarEnough() {
        let paper = ReaderTheme.paper.palette
        let red = ReaderColor(hex: 0xFF0000)
        #expect(ReaderPalette.contrast(red, paper.background) < 4.5)
        let fitted = paper.fittedBookColor(red, increasedContrast: false)
        let contrast = ReaderPalette.contrast(fitted, paper.background)
        #expect(contrast >= 4.5 && contrast < 4.5 + BookColorFitting.roundingMargin + 0.05)
        #expect(OKLCH(fitted).lightness < OKLCH(red).lightness)
        // Under Increase Contrast it moves further, to 7:1 on the page.
        let darker = paper.fittedBookColor(red, increasedContrast: true)
        let pageContrast = ReaderPalette.contrast(darker, paper.background)
        #expect(pageContrast >= 7 && pageContrast < 7 + BookColorFitting.roundingMargin + 0.05)
        #expect(OKLCH(darker).lightness < OKLCH(fitted).lightness)

        let dark = ReaderTheme.dark.palette
        let navy = ReaderColor(hex: 0x191970)
        let lifted = dark.fittedBookColor(navy, increasedContrast: false)
        #expect(OKLCH(lifted).lightness > OKLCH(navy).lightness)
        let liftedContrast = ReaderPalette.contrast(lifted, dark.background)
        #expect(liftedContrast >= 4.5 && liftedContrast < 4.5 + BookColorFitting.roundingMargin + 0.05)
        let further = dark.fittedBookColor(navy, increasedContrast: true)
        let furtherContrast = ReaderPalette.contrast(further, dark.background)
        #expect(furtherContrast >= 7 && furtherContrast < 7 + BookColorFitting.roundingMargin + 0.05)
        #expect(OKLCH(further).lightness > OKLCH(lifted).lightness)
    }

    /// The marks are not among the surfaces a color on the page is fitted to: on 深色 the
    /// sentence read aloud's mark is lighter than the page, and fitting the page's colors to
    /// it as well left every color a pale tint everywhere. Royal blue keeps its color there.
    @Test(arguments: [false, true])
    func theMarksDoNotPaleTheColorsOnThePage(increasedContrast: Bool) {
        let target = BookColorFitting.contrastTarget(increasedContrast: increasedContrast)
        for palette in Self.palettes {
            for hex in Self.bookColors {
                let color = ReaderColor(hex: hex)
                let pageAlone = BookColorFitting.fitted(
                    color, page: palette.background, text: palette.text, minimumContrast: target)
                #expect(palette.fittedBookColor(color, increasedContrast: increasedContrast) == pageAlone)
            }
        }
        let dark = ReaderTheme.dark.palette
        let royalBlue = ReaderColor(hex: 0x4169E1)
        let onPage = OKLCH(dark.fittedBookColor(royalBlue, increasedContrast: increasedContrast))
        let onMark = OKLCH(
            dark.bookColor(royalBlue, onMark: dark.listeningHighlight, increasedContrast: increasedContrast))
        #expect(onPage.chroma > 0.1, "\(onPage)")
        #expect(onMark.chroma < onPage.chroma)
    }

    /// A sentence read aloud, paused on, found or selected is drawn on an opaque mark, which
    /// keeps the theme's text at 4.5:1: the book's colors under it are fitted to the mark
    /// alone, at the page's target (7:1 under Increase Contrast), keeping their hue; the
    /// theme's text only where no shade of the hue reaches it, which on the built-in themes
    /// is never.
    @Test(arguments: [false, true])
    func colorsUnderAMarkReadOnIt(increasedContrast: Bool) {
        let target = increasedContrast ? 7.0 : 4.5
        let builtIn = Set(ReaderTheme.named.map(\.palette))
        for palette in Self.palettes {
            let marks = [
                palette.listeningHighlight, palette.pausedListeningHighlight, palette.searchHighlight,
                palette.selectionHighlight,
            ]
            #expect(palette.textMarks == marks)
            for hex in Self.bookColors {
                let source = ReaderColor(hex: hex)
                for mark in marks where ReaderPalette.contrast(palette.text, mark) >= 4.5 {
                    let label = "\(String(hex, radix: 16)) on \(palette.background), mark \(mark)"
                    let drawn = palette.bookColor(source, onMark: mark, increasedContrast: increasedContrast)
                    if Self.grays.contains(hex) {
                        #expect(drawn == palette.text, "\(label)")
                        continue
                    }
                    guard drawn != palette.text else {
                        #expect(!builtIn.contains(palette), "\(label): fell back to the text color")
                        continue
                    }
                    #expect(ReaderPalette.contrast(drawn, mark) >= target, "\(label)")
                    if OKLCH(drawn).chroma > 0.02 {
                        #expect(Self.hueDistance(OKLCH(drawn).hue, OKLCH(source).hue) < 3, "\(label)")
                    }
                }
            }
        }
    }

    /// A box in a box shows the page under both their tints: the colors in it are fitted to
    /// the tint as deep as it is.
    @Test func colorsInNestedBoxesReadOnTheirTint() {
        for palette in Self.palettes {
            #expect(palette.bookBoxTint(depth: 0) == palette.background)
            #expect(palette.bookBoxTint(depth: 1) == palette.bookBoxTint)
            let fill = palette.bookBoxFill
            #expect(palette.bookBoxTint(depth: 2) == palette.bookBoxTint.mixed(with: fill.color, share: fill.opacity))
            for depth in 1...4 {
                let tint = palette.bookBoxTint(depth: depth)
                for hex in Self.bookColors where !Self.grays.contains(hex) {
                    let fitted = palette.fittedBookColor(ReaderColor(hex: hex), on: [tint], increasedContrast: false)
                    guard fitted != palette.text else { continue }
                    #expect(ReaderPalette.contrast(fitted, tint) >= 4.5, "\(palette.background) depth \(depth)")
                }
            }
        }
    }

    /// The dark themes dim their text; a bright color there is dimmed to about the text's
    /// lightness, unless the contrast needs more.
    @Test func onADarkPageAColorIsNoLighterThanTheText() {
        for theme in [ReaderTheme.dark, .black] {
            let palette = theme.palette
            let textLightness = OKLCH(palette.text).lightness
            for hex in [0xFFFF00, 0x87CEEB, 0xFF69B4, 0x7FFF00] as [UInt32] {
                let fitted = palette.fittedBookColor(ReaderColor(hex: hex), increasedContrast: false)
                #expect(OKLCH(fitted).lightness <= textLightness + BookColorFitting.darkPageAllowance + 0.001)
                #expect(ReaderPalette.contrast(fitted, palette.background) >= 4.5)
                #expect(Self.hueDistance(OKLCH(fitted).hue, OKLCH(ReaderColor(hex: hex)).hue) < 3)
            }
        }
    }

    @Test func fittingIsDeterministicAndKept() {
        let palette = ReaderTheme.eyeCareGreen.palette
        let surfaces = [BookColorFitting.Surface(palette.background, minimumContrast: 4.5)]
        for hex in Self.bookColors {
            let color = ReaderColor(hex: hex)
            let first = palette.fittedBookColor(color, increasedContrast: false)
            #expect(palette.fittedBookColor(color, increasedContrast: false) == first)
            #expect(BookColorFitting.fit(color, on: surfaces, text: palette.text) == first)
        }
    }

    @Test func oklchRoundTripsSRGB() {
        for hex in Self.bookColors + [0x123456, 0xABCDEF, 0x00FF00, 0x0000FF] {
            let color = ReaderColor(hex: hex)
            let back = OKLCH(color).inGamut
            #expect(abs(back.red - color.red) < 1e-5 && abs(back.green - color.green) < 1e-5 && abs(back.blue - color.blue) < 1e-5)
        }
        // Known values (CSS Color 4): white is lightness 1, black 0, sRGB red about
        // oklch(0.628 0.258 29.2).
        #expect(abs(OKLCH(ReaderColor(hex: 0xFFFFFF)).lightness - 1) < 1e-4)
        #expect(abs(OKLCH(ReaderColor(hex: 0)).lightness) < 1e-9)
        let red = OKLCH(ReaderColor(hex: 0xFF0000))
        #expect(abs(red.lightness - 0.628) < 0.001 && abs(red.chroma - 0.258) < 0.001 && abs(red.hue - 29.2) < 0.1)
    }

    /// The blocks' colors: a box's tint is a few percent of the text over the page; a
    /// quotation's rule is the fitted accent, or a fainter text color without one.
    @Test func blockColorsComeFromTheTheme() {
        for palette in Self.palettes {
            let tint = palette.bookBoxTint
            // The text keeps AA on it (or what it had on the page, a user's own color).
            let onPage = ReaderPalette.contrast(palette.text, palette.background)
            #expect(ReaderPalette.contrast(palette.text, tint) >= min(onPage, ReaderPalette.markedTextContrast), "\(palette)")
            #expect(tint != palette.background)
            #expect(palette.bookBoxFill.opacity >= 0.02 && palette.bookBoxFill.opacity <= ReaderPalette.bookBoxTintShare)
            let plain = palette.bookRuleColor(accent: nil, increasedContrast: false)
            #expect(plain == palette.background.mixed(with: palette.text, share: ReaderPalette.bookRuleShare))
            #expect(palette.bookRuleColor(accent: ReaderColor(hex: 0xCCCCCC), increasedContrast: false) == plain)
            // An accent is fitted to the page alone: a rule or a frame is never under a mark.
            let accent = palette.bookRuleColor(accent: ReaderColor(hex: 0x8B2B22), increasedContrast: false)
            #expect(
                accent
                    == BookColorFitting.fitted(
                        ReaderColor(hex: 0x8B2B22), page: palette.background, text: palette.text, minimumContrast: 4.5))
            // Text inside a box is fitted against the tint.
            let inBox = palette.fittedBookColor(ReaderColor(hex: 0xC0392B), on: tint, increasedContrast: false)
            if inBox != palette.text { #expect(ReaderPalette.contrast(inBox, tint) >= 4.5) }
        }
    }

    /// Any color, on any page: an answer, and no hang (the searches are bounded).
    @Test func randomColorsAndPagesAlwaysFit() {
        var generator = SplitMix64(seed: 70)
        for _ in 0..<400 {
            let color = ReaderColor(hex: UInt32.random(in: 0...0xFFFFFF, using: &generator))
            let page = ReaderColor(hex: UInt32.random(in: 0...0xFFFFFF, using: &generator))
            let palette = UserTheme(name: nil, page: .color(page)).palette
            let target = Bool.random(using: &generator) ? 4.5 : 7.0
            let fitted = BookColorFitting.fit(color, page: palette.background, text: palette.text, minimumContrast: target)
            if fitted != palette.text {
                #expect(ReaderPalette.contrast(fitted, palette.background) >= target)
            }
        }
    }
}
