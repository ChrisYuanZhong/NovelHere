import CoreModel
import Foundation
import GRDB

/// The reader's settings (PLAN 4.5 "Appearance"), as keys for `SettingsRepository`. Read
/// and written through `NovelHereServices` (`readerAppearance`, `setReaderAppearance`).
public enum ReaderSettings {
    /// Theme, font, size, spacing, margins, indent, justification, keep-screen-on and page
    /// turn: one row in the form of `StoredReaderAppearance`, so a member another version of
    /// the app did not write reads as that member's default and the others as they were.
    public static let appearance = SettingKey(
        "reader.appearance", default: ReaderAppearance(),
        stored: StoredReaderAppearance.init, value: \.appearance)

    /// The user's themes (design-2 §4.2), in the order they were made: one row, an array in
    /// the form of `StoredUserTheme`. A theme this version cannot read is left out and the
    /// others are kept. The appearance holds copies of those it has picked; this list is the
    /// truth (`NovelHereServices` reconciles the two).
    public static let userThemes = SettingKey(
        "reader.userThemes", default: [UserTheme](),
        stored: StoredUserThemeList.init, value: \.themes)
}

extension SettingsRepository {
    /// Reads the user themes and the appearance, lets `change` edit them, and writes those
    /// it changed, in one transaction: the list and the appearance's copies of the picked
    /// themes cannot be written apart, and no other write comes between the read and the
    /// write. Returns what `change` returns.
    public func changeThemes<Result: Sendable>(
        _ change: @escaping @Sendable (_ themes: inout [UserTheme], _ appearance: inout ReaderAppearance) -> Result
    ) async throws(StorageError) -> Result {
        try await core.asyncWrite { db in
            let storedThemes = try Self.read(ReaderSettings.userThemes, db)
            let storedAppearance = try Self.read(ReaderSettings.appearance, db)
            var themes = storedThemes
            var appearance = storedAppearance
            let result = change(&themes, &appearance)
            if themes != storedThemes { try Self.write(themes, for: ReaderSettings.userThemes, db) }
            if appearance != storedAppearance { try Self.write(appearance, for: ReaderSettings.appearance, db) }
            return result
        }
    }

    private static func read<Value>(_ key: SettingKey<Value>, _ db: Database) throws -> Value {
        guard let text = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key.name]),
              let value = key.decode(text) else { return key.defaultValue }
        return value
    }

    private static func write<Value>(_ value: Value, for key: SettingKey<Value>, _ db: Database) throws {
        try db.execute(
            sql: "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            arguments: [key.name, try key.encode(value)])
    }
}

/// How `ReaderAppearance` is kept in its row of `settings`: Storage's own shape (a test pins
/// the stored text), every member optional and read by itself.
struct StoredReaderAppearance: Codable, Equatable {
    /// The themes in light mode and in dark mode (decision 146), each absent while it is the
    /// default, 羊皮纸 and 深色 (decision 150).
    var lightTheme: StoredTheme?
    var darkTheme: StoredTheme?
    /// What a build before decision 146 kept in the row itself, its one theme for both modes:
    /// read, never written. Such a build reads this version's row as "follow the system".
    var bothThemes: StoredTheme?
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
    /// again; an absent or unknown value reads as the default, Scroll (Infinite)
    /// (decision 33).
    var pageTurn: String?
    /// `ReaderAppearance.showsBookFormatting`; absent (a build before decision 70) is on.
    var showsBookFormatting: Bool?

    private enum CodingKeys: String, CodingKey {
        case lightTheme, darkTheme, font, fontName, fontSize, lineSpacing, paragraphSpacing, horizontalMargin
        case indentsFirstLine, justifies, keepsScreenOn, pageTurn, showsBookFormatting
    }

    struct StoredColor: Codable, Equatable {
        var red: Double
        var green: Double
        var blue: Double
    }

    init(_ appearance: ReaderAppearance) {
        let defaults = ReaderThemes()
        if appearance.themes.light != defaults.light { lightTheme = StoredTheme(appearance.themes.light) }
        if appearance.themes.dark != defaults.dark { darkTheme = StoredTheme(appearance.themes.dark) }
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
        showsBookFormatting = appearance.showsBookFormatting
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lightTheme = try? container.decodeIfPresent(StoredTheme.self, forKey: .lightTheme)
        darkTheme = try? container.decodeIfPresent(StoredTheme.self, forKey: .darkTheme)
        bothThemes = try? StoredTheme(from: decoder)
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
        showsBookFormatting = try? container.decodeIfPresent(Bool.self, forKey: .showsBookFormatting)
    }

    var appearance: ReaderAppearance {
        let defaults = ReaderAppearance()
        return ReaderAppearance(
            themes: storedThemes, font: storedFont ?? defaults.font, fontSize: fontSize ?? defaults.fontSize,
            lineSpacing: lineSpacing ?? defaults.lineSpacing,
            paragraphSpacing: paragraphSpacing ?? defaults.paragraphSpacing,
            horizontalMargin: horizontalMargin ?? defaults.horizontalMargin,
            indentsFirstLine: indentsFirstLine ?? defaults.indentsFirstLine, justifies: justifies ?? defaults.justifies,
            keepsScreenOn: keepsScreenOn ?? defaults.keepsScreenOn,
            pageTurn: pageTurn.flatMap(PageTurn.init(rawValue:)) ?? defaults.pageTurn,
            showsBookFormatting: showsBookFormatting ?? defaults.showsBookFormatting)
    }

    /// A theme this version does not know, or one without what it needs, is the mode's default.
    private var storedThemes: ReaderThemes {
        let defaults = ReaderThemes()
        return ReaderThemes(
            light: (lightTheme ?? bothThemes)?.value ?? defaults.light, dark: (darkTheme ?? bothThemes)?.value ?? defaults.dark)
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

/// A theme picked in the appearance, with a copy of a user theme.
struct StoredTheme: Codable, Equatable {
    /// "paper", "parchment", "eyeCareGreen", "dark", "black", or "user" (design-2 §4.2)
    /// with `themeID` and a copy of the theme: `themeColor` (the page color, or the
    /// picture's average color), `themeImage` (a picture page's file), `textColor`,
    /// `basedOn` and `themeName`. Build 1 wrote "color" (with `themeColor`) and "image" (with
    /// `themeImage` and `themeColor`) for its single custom theme: they read as the unnamed
    /// user theme `UserTheme.legacyID`.
    var theme: String?
    var themeID: String?
    var themeName: String?
    var themeColor: StoredReaderAppearance.StoredColor?
    var themeImage: String?
    var textColor: StoredReaderAppearance.StoredColor?
    /// `BuiltInTheme.rawValue`.
    var basedOn: String?

    init(_ value: ReaderTheme) {
        switch value {
        case .paper: theme = "paper"
        case .parchment: theme = "parchment"
        case .eyeCareGreen: theme = "eyeCareGreen"
        case .dark: theme = "dark"
        case .black: theme = "black"
        case .user(let user):
            theme = "user"
            themeID = user.id.uuidString
            themeName = user.name
            switch user.page {
            case .color(let color):
                themeColor = StoredReaderAppearance.StoredColor(color)
            case .image(let image):
                themeImage = image.fileName
                themeColor = StoredReaderAppearance.StoredColor(image.averageColor)
            }
            textColor = user.text.map(StoredReaderAppearance.StoredColor.init)
            basedOn = user.basedOn?.rawValue
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        theme = try? container.decodeIfPresent(String.self, forKey: .theme)
        themeID = try? container.decodeIfPresent(String.self, forKey: .themeID)
        themeName = try? container.decodeIfPresent(String.self, forKey: .themeName)
        themeColor = try? container.decodeIfPresent(StoredReaderAppearance.StoredColor.self, forKey: .themeColor)
        themeImage = try? container.decodeIfPresent(String.self, forKey: .themeImage)
        textColor = try? container.decodeIfPresent(StoredReaderAppearance.StoredColor.self, forKey: .textColor)
        basedOn = try? container.decodeIfPresent(String.self, forKey: .basedOn)
    }

    /// nil for a theme this version does not know, or one without what it needs.
    var value: ReaderTheme? {
        switch theme {
        case "paper": .paper
        case "parchment": .parchment
        case "eyeCareGreen": .eyeCareGreen
        case "dark": .dark
        case "black": .black
        case "user":
            themeID.flatMap(UUID.init(uuidString:)).flatMap { id in
                StoredUserTheme.page(color: themeColor, image: themeImage).map { page in
                    .user(UserTheme(
                        id: id, name: themeName, page: page, text: textColor?.color,
                        basedOn: basedOn.flatMap(BuiltInTheme.init(rawValue:))))
                }
            }
        // Build 1's single custom theme.
        case "color":
            themeColor.map { .user(UserTheme(id: UserTheme.legacyID, name: nil, page: .color($0.color))) }
        case "image":
            themeImage.map {
                .user(UserTheme(
                    id: UserTheme.legacyID, name: nil,
                    page: .image(ThemeImage(fileName: $0, averageColor: themeColor?.color ?? ReaderColor(hex: 0xFFFFFF)))))
            }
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

/// How one `UserTheme` is kept in `ReaderSettings.userThemes` (design-2 §4.2): every member
/// optional and read by itself. A theme without a readable id or page is left out; a
/// `basedOn` this version does not know reads as none.
struct StoredUserTheme: Codable, Equatable {
    var id: String?
    var name: String?
    /// "color" (with `pageColor`) or "image" (with `pageImage`, and `pageColor` its
    /// average color).
    var page: String?
    var pageColor: StoredReaderAppearance.StoredColor?
    var pageImage: String?
    var textColor: StoredReaderAppearance.StoredColor?
    /// `BuiltInTheme.rawValue`.
    var basedOn: String?

    init(_ theme: UserTheme) {
        id = theme.id.uuidString
        name = theme.name
        switch theme.page {
        case .color(let color):
            page = "color"
            pageColor = StoredReaderAppearance.StoredColor(color)
        case .image(let image):
            page = "image"
            pageImage = image.fileName
            pageColor = StoredReaderAppearance.StoredColor(image.averageColor)
        }
        textColor = theme.text.map(StoredReaderAppearance.StoredColor.init)
        basedOn = theme.basedOn?.rawValue
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try? container.decodeIfPresent(String.self, forKey: .id)
        name = try? container.decodeIfPresent(String.self, forKey: .name)
        page = try? container.decodeIfPresent(String.self, forKey: .page)
        pageColor = try? container.decodeIfPresent(StoredReaderAppearance.StoredColor.self, forKey: .pageColor)
        pageImage = try? container.decodeIfPresent(String.self, forKey: .pageImage)
        textColor = try? container.decodeIfPresent(StoredReaderAppearance.StoredColor.self, forKey: .textColor)
        basedOn = try? container.decodeIfPresent(String.self, forKey: .basedOn)
    }

    var theme: UserTheme? {
        guard let id = id.flatMap(UUID.init(uuidString:)) else { return nil }
        let page: UserTheme.Page? = switch page {
        case "color": pageColor.map { .color($0.color) }
        case "image": pageImage == nil ? nil : Self.page(color: pageColor, image: pageImage)
        default: nil
        }
        guard let page else { return nil }
        return UserTheme(
            id: id, name: name, page: page, text: textColor?.color, basedOn: basedOn.flatMap(BuiltInTheme.init(rawValue:)))
    }

    /// A picture page when there is a file name (its average color, or white while that is
    /// missing: the page it lies on), else a color page when there is a color.
    static func page(color: StoredReaderAppearance.StoredColor?, image: String?) -> UserTheme.Page? {
        if let image, !image.isEmpty {
            return .image(ThemeImage(fileName: image, averageColor: color?.color ?? ReaderColor(hex: 0xFFFFFF)))
        }
        return color.map { .color($0.color) }
    }
}

/// The row of `ReaderSettings.userThemes`: a JSON array of `StoredUserTheme`, each element
/// read by itself, so one this version cannot read takes no other with it.
struct StoredUserThemeList: Codable, Equatable {
    var themes: [UserTheme]

    init(_ themes: [UserTheme]) {
        self.themes = themes
    }

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var themes: [UserTheme] = []
        while !container.isAtEnd {
            if let theme = try container.decode(Lenient<StoredUserTheme>.self).value?.theme { themes.append(theme) }
        }
        self.themes = themes
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(themes.map(StoredUserTheme.init))
    }
}

/// A value decoded where a failure must not end the decoding around it: an array element
/// that is not a `Value` is nil, and the array goes on.
struct Lenient<Value: Decodable>: Decodable {
    var value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}
