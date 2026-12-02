import Foundation
import Synchronization

/// The book's own colors fitted to the reader's page (decision 70, "Adapted to theme"): a
/// color the source marks (`ChapterContent.StyleRun.Kind.color`, a block's accent) keeps its
/// hue, and its lightness is moved just far enough that it reads on the theme's page at
/// WCAG AA's 4.5:1, or AAA's 7:1 under Increase Contrast. Black, white and grays take the
/// theme's text color: a book's "#333" body or "#000" headings are its text, which the
/// theme sets.
///
/// A color is fitted to every surface it is drawn on (`Surface`), each with its own target:
/// the page, or the tints of the boxes it is in (`ReaderPalette.fittedBookColor`). Where a
/// sentence's opaque mark covers it (the sentence read aloud, a search hit, a selection), the
/// reader draws it again fitted to that mark alone (`ReaderPalette.bookColor(_:onMark:
/// increasedContrast:)`), so the page keeps the book's colors as vivid as the page allows,
/// and the marked text still reads.
///
/// Lightness and hue are OKLCH's (Björn Ottosson's Oklab in polar form, as CSS Color 4
/// defines it): a lightness that follows how light a color looks, so a fitted red and a
/// fitted blue of the same lightness look equally light, and a hue that stays put while the
/// lightness moves. Where the hue cannot be as saturated at the new lightness inside sRGB,
/// the chroma is reduced, never the hue changed.
///
/// On a dark page a fitted color is no lighter than the theme's text unless the contrast
/// needs it: the dark themes dim their text on purpose, and a bright yellow line in a 纯黑
/// page would glare.
///
/// Pure and deterministic; results are kept per (color, surfaces, text), as a chapter asks
/// for the same few colors many times and every theme change asks again.
public enum BookColorFitting {
    /// OKLCH chroma below which a color is a gray: black, white, grays and the near-grays
    /// books set their text in (#333, #1a1a1a, a warm #5a5040). It takes the text color.
    public static let neutralChroma = 0.04
    /// WCAG AAA's contrast for body text: the target under Increase Contrast.
    public static let increasedContrast = 7.0
    /// Aimed at above the target, as the screen rounds colors to 8 bits (as
    /// `ReaderPalette.markedTextContrast` does).
    static let roundingMargin = 0.1
    /// How much lighter than the theme's text a fitted color may be on a dark page, in
    /// OKLCH lightness.
    static let darkPageAllowance = 0.03

    /// A color a fitted color is drawn on, and the contrast it has to reach there.
    public struct Surface: Sendable, Hashable {
        public let color: ReaderColor
        public let minimumContrast: Double

        public init(_ color: ReaderColor, minimumContrast: Double) {
            self.color = color
            self.minimumContrast = minimumContrast
        }
    }

    /// The contrast a fitted color reaches on the page.
    public static func contrastTarget(increasedContrast: Bool) -> Double {
        increasedContrast ? Self.increasedContrast : ReaderPalette.minimumContrast
    }

    /// A gray: it is set in the theme's text color.
    public static func isNeutral(_ color: ReaderColor) -> Bool {
        OKLCH(color).chroma < neutralChroma
    }

    /// `color` as the reader draws it on `page`, among text in `text`: `fitted(_:on:text:)`
    /// with the page alone.
    public static func fitted(
        _ color: ReaderColor, page: ReaderColor, text: ReaderColor, minimumContrast: Double
    ) -> ReaderColor {
        fitted(color, on: [Surface(page, minimumContrast: minimumContrast)], text: text)
    }

    /// `color` as the reader draws it on each of `surfaces`, among text in `text`: the text
    /// color for a gray; else the same hue, at the lightness nearest its own that reaches
    /// each surface's contrast against it, moved away from the first surface's lightness
    /// (the page's, or the tint over it: darker on a light page, lighter on a dark one), and
    /// on a dark page no lighter than the text unless the contrast needs it. The text color
    /// as well when no color of the hue reaches them all (a mid-tone page under 7:1).
    ///
    /// The surfaces are the page's side of the text, as the theme's tints and marks are
    /// (the text keeps its contrast on them): the first one decides the side.
    public static func fitted(_ color: ReaderColor, on surfaces: [Surface], text: ReaderColor) -> ReaderColor {
        guard !surfaces.isEmpty else { return color }
        let key = Key(color: color, surfaces: surfaces, text: text)
        if let kept = kept.withLock({ $0[key] }) { return kept }
        let fitted = fit(color, on: surfaces, text: text)
        kept.withLock { kept in
            if kept.count >= keptLimit { kept.removeAll(keepingCapacity: true) }
            kept[key] = fitted
        }
        return fitted
    }

    // MARK: - Fitting

    private struct Key: Hashable {
        let color: ReaderColor
        let surfaces: [Surface]
        let text: ReaderColor
    }

    /// Fitted colors kept; all are dropped when it is full (a theme dragged across the
    /// color picker makes a new page color every 100 ms).
    static let keptLimit = 4096
    private static let kept = Mutex<[Key: ReaderColor]>([:])

    /// Steps of the binary search for a lightness: to 2^-32.
    private static let lightnessSteps = 32

    static func fit(
        _ color: ReaderColor, page: ReaderColor, text: ReaderColor, minimumContrast: Double
    ) -> ReaderColor {
        fit(color, on: [Surface(page, minimumContrast: minimumContrast)], text: text)
    }

    static func fit(_ color: ReaderColor, on surfaces: [Surface], text: ReaderColor) -> ReaderColor {
        let source = OKLCH(color)
        guard let page = surfaces.first?.color, source.chroma >= neutralChroma,
            surfaces.allSatisfy({ $0.minimumContrast.isFinite })
        else { return text }
        let lightens = text.luminance > page.luminance
        // Reaches every surface's aim on its far side: lighter than a dark page, darker than
        // a light one.
        func readsOnAll(_ candidate: ReaderColor) -> Bool {
            surfaces.allSatisfy { surface in
                let isOnFarSide = lightens
                    ? candidate.luminance > surface.color.luminance : candidate.luminance < surface.color.luminance
                return isOnFarSide
                    && ReaderPalette.contrast(candidate, surface.color) >= surface.minimumContrast + roundingMargin
            }
        }
        // The color of the hue at a lightness, as saturated as the source and sRGB allow.
        func shade(_ lightness: Double) -> ReaderColor {
            OKLCH(lightness: lightness, chroma: source.chroma, hue: source.hue).inGamut
        }
        // Monotonic in lightness along `shade`.
        func reads(_ lightness: Double) -> Bool {
            readsOnAll(shade(lightness))
        }

        // The color as published reads: it is kept, unless it is lighter than a dark page's
        // text allows.
        let readsAsPublished = readsOnAll(color)
        let lightness: Double
        if lightens {
            // The least lightness that reads.
            guard reads(1) else { return text }
            var low = 0.0
            var high = 1.0
            for _ in 0..<lightnessSteps {
                let middle = (low + high) / 2
                if reads(middle) { high = middle } else { low = middle }
            }
            let cap = max(OKLCH(text).lightness + darkPageAllowance, high)
            if readsAsPublished, source.lightness <= cap { return color }
            lightness = min(max(source.lightness, high), cap)
        } else {
            // The greatest lightness that reads.
            if readsAsPublished { return color }
            guard reads(0) else { return text }
            var low = 0.0
            var high = 1.0
            for _ in 0..<lightnessSteps {
                let middle = (low + high) / 2
                if reads(middle) { low = middle } else { high = middle }
            }
            lightness = min(source.lightness, low)
        }
        // The searches end on the reading side; a last check against rounding in the
        // conversions, stepping on toward the far end (at most 500 steps).
        var result = lightness
        let step = lightens ? 0.002 : -0.002
        while !reads(result), lightens ? result < 1 : result > 0 {
            result = min(max(result + step, 0), 1)
        }
        return reads(result) ? shade(result) : text
    }
}

/// A color in OKLCH: Oklab's lightness (0 black ... 1 white), chroma and hue (degrees),
/// from and to sRGB. The matrices are Oklab's published ones (CSS Color 4, §9).
struct OKLCH: Equatable {
    var lightness: Double
    var chroma: Double
    /// Degrees, 0 ..< 360; meaningless for a gray.
    var hue: Double

    /// Steps of the binary search for the chroma sRGB can show: to 2^-24 of the color's.
    static let chromaSteps = 24

    init(lightness: Double, chroma: Double, hue: Double) {
        self.lightness = lightness
        self.chroma = chroma
        self.hue = hue
    }

    init(_ color: ReaderColor) {
        let (red, green, blue) = (Self.linear(color.red), Self.linear(color.green), Self.linear(color.blue))
        let l = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
        let m = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
        let s = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
        lightness = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        chroma = (a * a + b * b).squareRoot()
        let degrees = atan2(b, a) * 180 / .pi
        hue = degrees < 0 ? degrees + 360 : degrees
    }

    /// Linear sRGB components; outside 0...1 for a color sRGB cannot show.
    var linearRGB: (red: Double, green: Double, blue: Double) {
        let radians = hue * .pi / 180
        let a = chroma * cos(radians)
        let b = chroma * sin(radians)
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        return (
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    /// sRGB can show it, within the published matrices' rounding (under 1e-6 in linear
    /// light).
    var isInGamut: Bool {
        let rgb = linearRGB
        let tolerance = 1e-6
        return [rgb.red, rgb.green, rgb.blue].allSatisfy { $0 >= -tolerance && $0 <= 1 + tolerance }
    }

    /// The color, its chroma reduced as far as sRGB needs, hue and lightness kept.
    var inGamut: ReaderColor {
        let lightness = min(max(lightness, 0), 1)
        var shown = OKLCH(lightness: lightness, chroma: max(chroma, 0), hue: hue)
        if !shown.isInGamut {
            var low = 0.0
            var high = shown.chroma
            for _ in 0..<Self.chromaSteps {
                let middle = (low + high) / 2
                shown.chroma = middle
                if shown.isInGamut { low = middle } else { high = middle }
            }
            shown.chroma = low
        }
        let rgb = shown.linearRGB
        return ReaderColor(red: Self.gamma(rgb.red), green: Self.gamma(rgb.green), blue: Self.gamma(rgb.blue))
    }

    private static func linear(_ component: Double) -> Double {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }

    private static func gamma(_ component: Double) -> Double {
        let clamped = min(max(component, 0), 1)
        return clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * pow(clamped, 1 / 2.4) - 0.055
    }
}

// The book's colors on a theme, and the set-off blocks' colors
// (`ChapterContent.StyleRun.Kind.block`): a quotation's rule and a box's tint and frame
// come from the theme, the book's accent fitted to the page as its text is.
extension ReaderPalette {
    /// How much of the text color tints a box's background over the page: enough to see
    /// on every theme, little enough that the text inside keeps its contrast.
    public static let bookBoxTintShare = 0.06
    /// How much of the text color a quotation's rule, or a box's frame, is drawn with when
    /// the book gives it no color of its own (or a gray).
    public static let bookRuleShare = 0.3

    /// A color of the book (`ChapterContent.StyleRun.Kind.color`) as it is drawn on this
    /// theme (`BookColorFitting`): on the page, or on `surface` where something is drawn
    /// under the text (`bookBoxTint(depth:)`).
    public func fittedBookColor(_ color: ReaderColor, on surface: ReaderColor? = nil, increasedContrast: Bool)
        -> ReaderColor
    {
        fittedBookColor(color, on: [surface ?? background], increasedContrast: increasedContrast)
    }

    /// A color of the book as it is drawn on this theme where the run lies on each of
    /// `surfaces` (the page, the tint of the boxes it is in; the page for none): it reaches
    /// `BookColorFitting.contrastTarget` on each of them. The marks a sentence is drawn on
    /// are not among them: the text under a mark is drawn again in
    /// `bookColor(_:onMark:increasedContrast:)`, so a mark never pales the book's colors on
    /// the rest of the page.
    public func fittedBookColor(_ color: ReaderColor, on surfaces: [ReaderColor], increasedContrast: Bool)
        -> ReaderColor
    {
        let target = BookColorFitting.contrastTarget(increasedContrast: increasedContrast)
        let under = (surfaces.isEmpty ? [background] : surfaces).map {
            BookColorFitting.Surface($0, minimumContrast: target)
        }
        return BookColorFitting.fitted(color, on: under, text: text)
    }

    /// A color of the book as it is drawn where an opaque `mark` covers it (one of
    /// `textMarks`, drawn over the page and any box): the same hue fitted to the mark alone,
    /// at the page's target (`BookColorFitting.contrastTarget`: 4.5:1, or 7:1 under Increase
    /// Contrast). The theme's text where no shade of the hue reaches it; the text keeps 4.5:1
    /// on every mark.
    public func bookColor(_ color: ReaderColor, onMark mark: ReaderColor, increasedContrast: Bool) -> ReaderColor {
        let target = BookColorFitting.contrastTarget(increasedContrast: increasedContrast)
        return BookColorFitting.fitted(color, on: [BookColorFitting.Surface(mark, minimumContrast: target)], text: text)
    }

    /// The opaque marks the reader draws under a sentence (`listeningHighlight`,
    /// `pausedListeningHighlight`, `searchHighlight`, `selectionHighlight`): the text of a
    /// marked sentence is drawn on them instead of the page or a box, the book's colors in it
    /// fitted to the mark (`bookColor(_:onMark:increasedContrast:)`).
    public var textMarks: [ReaderColor] {
        [listeningHighlight, pausedListeningHighlight, searchHighlight, selectionHighlight]
    }

    /// A box's background: `color` laid over the page at `opacity` (so a picture page shows
    /// through it). A few percent of the text color, as little less as the text needs to keep
    /// AA on it; on a page with no contrast to spare (a mid-tone page of the user's), a few
    /// percent of white or black, whichever is away from the text.
    public var bookBoxFill: (color: ReaderColor, opacity: Double) {
        let needed = min(Self.contrast(text, background), Self.markedTextContrast)
        let steps = Int((Self.bookBoxTintShare * 100).rounded())
        for step in stride(from: steps, through: 2, by: -1) {
            let share = Double(step) / 100
            if Self.contrast(text, background.mixed(with: text, share: share)) >= needed { return (text, share) }
        }
        return (isDark ? ReaderColor(hex: 0x000000) : ReaderColor(hex: 0xFFFFFF), Self.bookBoxTintShare)
    }

    /// A box's background as it shows on a plain page (`bookBoxFill`): what the book's colors
    /// inside a box are fitted against.
    public var bookBoxTint: ReaderColor {
        bookBoxTint(depth: 1)
    }

    /// The background where `depth` boxes are drawn over each other (one in another): each
    /// box's translucent fill is laid over the ones under it, so the tint builds up. The
    /// page for depth 0.
    public func bookBoxTint(depth: Int) -> ReaderColor {
        let fill = bookBoxFill
        var tint = background
        // Past a few dozen layers the tint no longer changes in 8 bits.
        for _ in 0..<min(max(depth, 0), 64) { tint = tint.mixed(with: fill.color, share: fill.opacity) }
        return tint
    }

    /// A quotation's rule or a box's frame: the book's accent fitted to the page, or the
    /// text color at `bookRuleShare` for none or a gray. A rule or frame is drawn beside the
    /// text, never under a mark, so it is fitted to the page alone.
    public func bookRuleColor(accent: ReaderColor?, increasedContrast: Bool) -> ReaderColor {
        guard let accent, !BookColorFitting.isNeutral(accent) else {
            return background.mixed(with: text, share: Self.bookRuleShare)
        }
        return BookColorFitting.fitted(
            accent, page: background, text: text,
            minimumContrast: BookColorFitting.contrastTarget(increasedContrast: increasedContrast))
    }
}
