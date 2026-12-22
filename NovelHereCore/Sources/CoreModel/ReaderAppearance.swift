import Foundation

/// How the reader sets a book (PLAN 4.5 "Appearance", 10: the reader appearance sheet). One
/// value for the whole app, stored as one setting (`Storage.ReaderSettings.appearance`).
///
/// The defaults are chosen for Chinese text: 19 pt (the size the first reader used at the
/// default text size), lines 0.45 em apart and paragraphs 0.75 em apart (the same reader's
/// figures), 20 pt side margins, a first-line indent of 2 em and justified lines, as
/// Chinese books are set; the screen may lock as usual; the text scrolls through the whole
/// book (Scroll (Infinite), decision 33). The page is 羊皮纸 in light mode and 深色 in dark
/// mode until the user picks others (decision 150).
public struct ReaderAppearance: Sendable, Hashable, Codable {
    public var themes: ReaderThemes
    public var font: ReaderFont
    /// Points.
    public var fontSize: Double
    /// Extra space between lines, in em (multiples of `fontSize`).
    public var lineSpacing: Double
    /// Extra space after a paragraph, in em.
    public var paragraphSpacing: Double
    /// Space left and right of the text, in points.
    public var horizontalMargin: Double
    /// Every paragraph's first line is indented by `firstLineIndentEm`.
    public var indentsFirstLine: Bool
    /// Lines are justified (both edges straight); else ragged on the trailing edge.
    public var justifies: Bool
    /// The screen does not lock while a book is open in the reader.
    public var keepsScreenOn: Bool
    public var pageTurn: PageTurn
    /// The book's own formatting (decision 70: its colors fitted to the theme, its sizes,
    /// alignment and set-off blocks; `ChapterContent.StyleRun.Kind`) is drawn. Off, the
    /// text is set in the appearance alone, with headings, emphasis and strong as before.
    public var showsBookFormatting: Bool

    public static let fontSizeRange: ClosedRange<Double> = 12...40
    public static let lineSpacingRange: ClosedRange<Double> = 0...1.5
    public static let paragraphSpacingRange: ClosedRange<Double> = 0...2
    public static let horizontalMarginRange: ClosedRange<Double> = 8...64
    /// The first-line indent: two characters, as Chinese paragraphs are indented.
    public static let firstLineIndentEm = 2.0

    public init(
        themes: ReaderThemes = ReaderThemes(), font: ReaderFont = .system, fontSize: Double = 19, lineSpacing: Double = 0.45,
        paragraphSpacing: Double = 0.75, horizontalMargin: Double = 20, indentsFirstLine: Bool = true,
        justifies: Bool = true, keepsScreenOn: Bool = false, pageTurn: PageTurn = .infiniteScroll,
        showsBookFormatting: Bool = true
    ) {
        self.themes = themes
        self.font = font
        self.fontSize = Self.clamped(fontSize, to: Self.fontSizeRange, default: 19)
        self.lineSpacing = Self.clamped(lineSpacing, to: Self.lineSpacingRange, default: 0.45)
        self.paragraphSpacing = Self.clamped(paragraphSpacing, to: Self.paragraphSpacingRange, default: 0.75)
        self.horizontalMargin = Self.clamped(horizontalMargin, to: Self.horizontalMarginRange, default: 20)
        self.indentsFirstLine = indentsFirstLine
        self.justifies = justifies
        self.keepsScreenOn = keepsScreenOn
        self.pageTurn = pageTurn
        self.showsBookFormatting = showsBookFormatting
    }

    /// The same appearance with `font` gone back to the system font when it was one of
    /// `postScriptNames` (an imported font that was removed).
    public func withoutFonts(_ postScriptNames: Set<String>) -> ReaderAppearance {
        guard case .imported(let name) = font, postScriptNames.contains(name) else { return self }
        var copy = self
        copy.font = .system
        return copy
    }

    /// A number outside the range is brought into it; one that is not a number is the
    /// default.
    static func clamped(_ value: Double, to range: ClosedRange<Double>, default fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

/// The reader's theme in light mode and in dark mode (decision 146): Settings' Default Light
/// Theme and Default Dark Theme, and what a theme picked in the reader changes, for the mode the
/// app is in. Either can be any theme.
public struct ReaderThemes: Sendable, Hashable, Codable {
    public var light: ReaderTheme
    public var dark: ReaderTheme

    public init(light: ReaderTheme = .parchment, dark: ReaderTheme = .dark) {
        self.light = light
        self.dark = dark
    }

    /// One theme in both modes.
    public init(both theme: ReaderTheme) {
        self.init(light: theme, dark: theme)
    }

    public subscript(isDark isDark: Bool) -> ReaderTheme {
        get { isDark ? dark : light }
        set { if isDark { dark = newValue } else { light = newValue } }
    }

    /// The user themes picked, each once.
    public var userThemes: [UserTheme] {
        let picked = [light.userTheme, dark.userTheme].compactMap(\.self)
        return picked.count == 2 && picked[0].id == picked[1].id ? [picked[0]] : picked
    }

    public func userTheme(id: UUID) -> UserTheme? {
        userThemes.first { $0.id == id }
    }

    /// Takes the user theme's new values wherever it is picked.
    public mutating func update(_ theme: UserTheme) {
        if light.userTheme?.id == theme.id { light = .user(theme) }
        if dark.userTheme?.id == theme.id { dark = .user(theme) }
    }

    /// A user theme is deleted: where it was picked, the built-in it was made from, or the
    /// mode's own when it has none.
    public mutating func remove(id: UUID, basedOn: BuiltInTheme?) {
        let standard = ReaderThemes()
        if light.userTheme?.id == id { light = basedOn.map(ReaderTheme.init) ?? standard.light }
        if dark.userTheme?.id == id { dark = basedOn.map(ReaderTheme.init) ?? standard.dark }
    }
}

/// The five read-only themes (PLAN 4.5: 纸张, 羊皮纸, 护眼绿, 深色, 纯黑). `ReaderTheme` wraps
/// them, so a user theme can only ever be based on one of these, never on another user
/// theme. The raw values are the names `Storage` keeps them by.
public enum BuiltInTheme: String, Sendable, Hashable, Codable, CaseIterable {
    case paper, parchment, eyeCareGreen, dark, black

    /// The colors the reader sets this theme in.
    public var palette: ReaderPalette {
        switch self {
        case .paper: ReaderPalette(background: ReaderColor(hex: 0xF7F3EA), text: ReaderColor(hex: 0x1F1F1F))
        case .parchment: ReaderPalette(background: ReaderColor(hex: 0xEEDFC2), text: ReaderColor(hex: 0x3B2F22))
        case .eyeCareGreen: ReaderPalette(background: ReaderColor(hex: 0xCCE8CF), text: ReaderColor(hex: 0x1F3322))
        case .dark: ReaderPalette(background: ReaderColor(hex: 0x1C1C1E), text: ReaderColor(hex: 0xCFCFD4))
        case .black: ReaderPalette(background: ReaderColor(hex: 0x000000), text: ReaderColor(hex: 0xA6A6AB))
        }
    }
}

/// A theme the user made (design-2 §4.1): a page (a color or a picture), an optional text
/// color, a name, and the built-in theme it was made from. A theme is its colors only: the
/// font, size and spacing stay the appearance's.
public struct UserTheme: Sendable, Hashable, Codable, Identifiable {
    /// The page behind the text.
    public enum Page: Sendable, Hashable, Codable {
        case color(ReaderColor)
        /// A picture under Application Support/Themes, with its average color.
        case image(ThemeImage)
    }

    /// The id of the theme build 1's single custom color or picture becomes
    /// (`Storage.ReaderSettings`): there was only ever one, and reading a stored row has to
    /// give the same theme every time.
    public static let legacyID = UUID(uuidString: "6D1E5C1A-0B0D-4E37-9A61-5E1A7B0C0DE1")!
    /// The longest name kept, in characters.
    public static let maxNameLength = 50

    public let id: UUID
    /// nil only for build 1's unnamed custom theme; the app shows "Custom Color" or
    /// "Custom Picture" for it. Trimmed and at most `maxNameLength` characters; an empty
    /// name is nil. Names need not be unique: ids are.
    public var name: String? {
        didSet { name = Self.normalizedName(name) }
    }
    public var page: Page
    /// nil: dark or light text, whichever reads best on the page (the contrast rule of
    /// `ReaderPalette`).
    public var text: ReaderColor?
    /// The built-in it was made from: what the reader falls back to when this theme is
    /// deleted while in use. nil for build 1's custom theme (the mode's own then).
    public var basedOn: BuiltInTheme?

    public init(id: UUID = UUID(), name: String?, page: Page, text: ReaderColor? = nil, basedOn: BuiltInTheme? = nil) {
        self.id = id
        self.name = Self.normalizedName(name)
        self.page = page
        self.text = text
        self.basedOn = basedOn
    }

    /// The colors the reader sets this theme in, computed from `page` and `text` so they
    /// cannot drift apart: the page's color or the picture's average color, and the text
    /// color, or the contrast choice while there is none.
    public var palette: ReaderPalette {
        let background = switch page {
        case .color(let color): color
        case .image(let image): image.averageColor
        }
        guard let text else { return ReaderPalette(onBackground: background) }
        return ReaderPalette(background: background, text: text)
    }

    /// The page's picture, if it is one.
    public var picture: ThemeImage? {
        if case .image(let image) = page { image } else { nil }
    }

    /// A text color chosen by the user that reads below WCAG AA on the page (allowed, with a
    /// note in the sheet). Never for the automatic text color.
    public var hasLowContrast: Bool {
        guard text != nil else { return false }
        let palette = palette
        return ReaderPalette.contrast(palette.text, palette.background) < ReaderPalette.minimumContrast
    }

    /// A name as kept: trimmed, cut to `maxNameLength` characters, nil when empty.
    public static func normalizedName(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxNameLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A reading theme: one of the five built-ins (PLAN 4.5), or a theme of the user's
/// (design-2 §4). A user theme is held by value, so the palette needs no lookup.
public enum ReaderTheme: Sendable, Hashable, Codable {
    case paper
    case parchment
    case eyeCareGreen
    case dark
    case black
    /// A theme the user made: a page color or picture, and a text color or the contrast
    /// choice.
    case user(UserTheme)

    /// The five built-in themes, in the order the sheet offers them.
    public static let named: [ReaderTheme] = BuiltInTheme.allCases.map(ReaderTheme.init)

    public init(_ builtIn: BuiltInTheme) {
        self = switch builtIn {
        case .paper: .paper
        case .parchment: .parchment
        case .eyeCareGreen: .eyeCareGreen
        case .dark: .dark
        case .black: .black
        }
    }

    /// The built-in this is; nil for a user theme.
    public var builtIn: BuiltInTheme? {
        switch self {
        case .paper: .paper
        case .parchment: .parchment
        case .eyeCareGreen: .eyeCareGreen
        case .dark: .dark
        case .black: .black
        case .user: nil
        }
    }

    /// The user theme this is; nil for a built-in.
    public var userTheme: UserTheme? {
        if case .user(let theme) = self { theme } else { nil }
    }

    /// The picture behind the text, if the theme has one.
    public var picture: ThemeImage? {
        userTheme?.picture
    }

    /// The colors the reader sets this theme in.
    public var palette: ReaderPalette {
        switch self {
        case .paper: BuiltInTheme.paper.palette
        case .parchment: BuiltInTheme.parchment.palette
        case .eyeCareGreen: BuiltInTheme.eyeCareGreen.palette
        case .dark: BuiltInTheme.dark.palette
        case .black: BuiltInTheme.black.palette
        case .user(let theme): theme.palette
        }
    }
}

/// An sRGB color, each component 0...1.
public struct ReaderColor: Sendable, Hashable, Codable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = ReaderAppearance.clamped(red, to: 0...1, default: 0)
        self.green = ReaderAppearance.clamped(green, to: 0...1, default: 0)
        self.blue = ReaderAppearance.clamped(blue, to: 0...1, default: 0)
    }

    /// 0xRRGGBB.
    public init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// WCAG relative luminance, 0 (black) ... 1 (white).
    public var luminance: Double {
        func linear(_ component: Double) -> Double {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}

/// A theme picture: its file under Application Support/Themes and its average color,
/// measured when it was imported (the text color is chosen from it, and it fills the page
/// while the picture loads).
public struct ThemeImage: Sendable, Hashable, Codable {
    public var fileName: String
    public var averageColor: ReaderColor

    public init(fileName: String, averageColor: ReaderColor) {
        self.fileName = fileName
        self.averageColor = averageColor
    }
}

/// The colors of a theme.
public struct ReaderPalette: Sendable, Hashable {
    public var background: ReaderColor
    public var text: ReaderColor

    public init(background: ReaderColor, text: ReaderColor) {
        self.background = background
        self.text = text
    }

    /// Text for a background of the user's (custom color, a picture's average color): of
    /// the text colors of 纸张 and 深色, the one with more contrast; pure black or white
    /// when even that is under WCAG AA's 4.5:1, which happens on mid-tone backgrounds
    /// (relative luminance about 0.10 to 0.24). Black or white reaches at least 4.58:1 on
    /// any background.
    init(onBackground background: ReaderColor) {
        let themed = [BuiltInTheme.paper.palette.text, BuiltInTheme.dark.palette.text]
        let pure = [ReaderColor(hex: 0x000000), ReaderColor(hex: 0xFFFFFF)]
        func best(_ candidates: [ReaderColor]) -> ReaderColor {
            candidates.max { Self.contrast($0, background) < Self.contrast($1, background) }!
        }
        let text = best(themed)
        self.init(background: background, text: Self.contrast(text, background) >= Self.minimumContrast ? text : best(pure))
    }

    /// WCAG AA's minimum contrast for body text.
    public static let minimumContrast = 4.5

    /// The WCAG contrast ratio of two colors, 1 ... 21.
    public static func contrast(_ first: ReaderColor, _ second: ReaderColor) -> Double {
        let (lighter, darker) = (max(first.luminance, second.luminance), min(first.luminance, second.luminance))
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// Light text on a darker background: the system's dark appearance suits the reader's
    /// controls.
    public var isDark: Bool { text.luminance > background.luminance }
}

/// The type the reader sets text in (PLAN 4.5: system list, font picker, imported TTF/OTF).
public enum ReaderFont: Sendable, Hashable, Codable {
    /// The system font (PingFang for Chinese).
    case system
    /// A font family the system has, by family name.
    case family(String)
    /// A font the user imported (`ReaderFonts.ImportedFont`), by PostScript name.
    case imported(postScriptName: String)
}

/// How the reader moves through the text (PLAN 4.5): pages that slide, curl or turn without
/// animation, or text that scrolls vertically: `scroll` one chapter at a time,
/// `infiniteScroll` (the default, decision 33) through every chapter as one continuous
/// scroll. There is no other switch for scrolling (the owner's decision of 2026-11-29), so
/// these five are the whole choice, in the order the appearance sheet offers them. The raw
/// values are stored (`Storage.ReaderSettings`): the "scroll" an earlier build wrote reads
/// as `scroll`.
public enum PageTurn: String, Sendable, Hashable, Codable, CaseIterable {
    case slide, curl, none, scroll, infiniteScroll

    /// The text scrolls vertically (Scroll, Scroll (Infinite)) instead of turning in pages.
    public var scrolls: Bool { self == .scroll || self == .infiniteScroll }
}
