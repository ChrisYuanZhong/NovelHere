import CoreModel
import Foundation

/// The reader's settings (PLAN 4.5 "Appearance"), as keys for `SettingsRepository`. Read
/// and written through `HereBookServices` (`readerAppearance`, `setReaderAppearance`).
public enum ReaderSettings {
    /// Theme, font, size, spacing, margins, indent, justification, keep-screen-on and page
    /// turn: one row in the form of `StoredReaderAppearance`, so a member another version of
    /// the app did not write reads as that member's default and the others as they were.
    public static let appearance = SettingKey(
        "reader.appearance", default: ReaderAppearance(),
        stored: StoredReaderAppearance.init, value: \.appearance)
}

/// How `ReaderAppearance` is kept in its row of `settings`: Storage's own shape (a test pins
/// the stored text), every member optional and read by itself.
struct StoredReaderAppearance: Codable, Equatable {
    /// "paper", "parchment", "eyeCareGreen", "dark", "black", "color" (with `themeColor`),
    /// "image" (with `themeImage` and `themeColor`, its average color); absent while the
    /// reader follows the system.
    var theme: String?
    var themeColor: StoredColor?
    var themeImage: String?
    /// "system", "family" or "imported", with `fontName` (a family or a PostScript name).
    var font: String?
    var fontName: String?
    var fontSize: Double?
    var lineSpacing: Double?
    var paragraphSpacing: Double?
    var horizontalMargin: Double?
    var indentsFirstLine: Bool?
    var justifies: Bool?
    var keepsScreenOn: Bool?
    /// `PageTurn.rawValue`: "slide", "curl", "none", "scroll" or "infiniteScroll". The
    /// "scroll" an earlier build wrote (its one-chapter scrolling reader) reads as Scroll
    /// again; an absent or unknown value reads as the default, Slide.
    var pageTurn: String?

    struct StoredColor: Codable, Equatable {
        var red: Double
        var green: Double
        var blue: Double
    }

    init(_ appearance: ReaderAppearance) {
        switch appearance.theme {
        case nil: break
        case .paper?: theme = "paper"
        case .parchment?: theme = "parchment"
        case .eyeCareGreen?: theme = "eyeCareGreen"
        case .dark?: theme = "dark"
        case .black?: theme = "black"
        case .color(let color)?:
            theme = "color"
            themeColor = StoredColor(color)
        case .image(let image)?:
            theme = "image"
            themeImage = image.fileName
            themeColor = StoredColor(image.averageColor)
        }
        switch appearance.font {
        case .system:
            font = "system"
        case .family(let name):
            font = "family"
            fontName = name
        case .imported(let name):
            font = "imported"
            fontName = name
        }
        fontSize = appearance.fontSize
        lineSpacing = appearance.lineSpacing
        paragraphSpacing = appearance.paragraphSpacing
        horizontalMargin = appearance.horizontalMargin
        indentsFirstLine = appearance.indentsFirstLine
        justifies = appearance.justifies
        keepsScreenOn = appearance.keepsScreenOn
        pageTurn = appearance.pageTurn.rawValue
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        theme = try? container.decodeIfPresent(String.self, forKey: .theme)
        themeColor = try? container.decodeIfPresent(StoredColor.self, forKey: .themeColor)
        themeImage = try? container.decodeIfPresent(String.self, forKey: .themeImage)
        font = try? container.decodeIfPresent(String.self, forKey: .font)
        fontName = try? container.decodeIfPresent(String.self, forKey: .fontName)
        fontSize = try? container.decodeIfPresent(Double.self, forKey: .fontSize)
        lineSpacing = try? container.decodeIfPresent(Double.self, forKey: .lineSpacing)
        paragraphSpacing = try? container.decodeIfPresent(Double.self, forKey: .paragraphSpacing)
        horizontalMargin = try? container.decodeIfPresent(Double.self, forKey: .horizontalMargin)
        indentsFirstLine = try? container.decodeIfPresent(Bool.self, forKey: .indentsFirstLine)
        justifies = try? container.decodeIfPresent(Bool.self, forKey: .justifies)
        keepsScreenOn = try? container.decodeIfPresent(Bool.self, forKey: .keepsScreenOn)
        pageTurn = try? container.decodeIfPresent(String.self, forKey: .pageTurn)
    }

    var appearance: ReaderAppearance {
        let defaults = ReaderAppearance()
        return ReaderAppearance(
            theme: storedTheme, font: storedFont ?? defaults.font, fontSize: fontSize ?? defaults.fontSize,
            lineSpacing: lineSpacing ?? defaults.lineSpacing,
            paragraphSpacing: paragraphSpacing ?? defaults.paragraphSpacing,
            horizontalMargin: horizontalMargin ?? defaults.horizontalMargin,
            indentsFirstLine: indentsFirstLine ?? defaults.indentsFirstLine, justifies: justifies ?? defaults.justifies,
            keepsScreenOn: keepsScreenOn ?? defaults.keepsScreenOn,
            pageTurn: pageTurn.flatMap(PageTurn.init(rawValue:)) ?? defaults.pageTurn)
    }

    /// A theme this version does not know, or one without what it needs, is "follow the
    /// system": the default.
    private var storedTheme: ReaderTheme? {
        switch theme {
        case "paper": .paper
        case "parchment": .parchment
        case "eyeCareGreen": .eyeCareGreen
        case "dark": .dark
        case "black": .black
        case "color": themeColor.map { .color($0.color) }
        case "image":
            themeImage.map { .image(ThemeImage(fileName: $0, averageColor: themeColor?.color ?? ReaderColor(hex: 0xFFFFFF))) }
        default: nil
        }
    }

    private var storedFont: ReaderFont? {
        switch (font, fontName) {
        case ("system", _): .system
        case ("family", let name?): .family(name)
        case ("imported", let name?): .imported(postScriptName: name)
        default: nil
        }
    }
}

extension StoredReaderAppearance.StoredColor {
    init(_ color: ReaderColor) {
        self.init(red: color.red, green: color.green, blue: color.blue)
    }

    var color: ReaderColor { ReaderColor(red: red, green: green, blue: blue) }
}
