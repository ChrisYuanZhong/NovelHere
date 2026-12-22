import CoreModel
import Foundation
import Testing
@testable import Storage

/// design-2 §4.1–4.2: the user's themes as one stored list, the appearance's copy of the
/// selected one, and build 1's custom theme.
@Suite struct UserThemeStorageTests {
    static let listRow = "SELECT value FROM settings WHERE key = 'reader.userThemes'"
    static let idA = UUID(uuidString: "0A1B2C3D-0000-4000-8000-00000000000A")!
    static let idB = UUID(uuidString: "0A1B2C3D-0000-4000-8000-00000000000B")!

    /// The row's text is what another version of the app will have to read.
    @Test func theStoredShapeOfTheListIsFrozen() async throws {
        let (database, _) = try makeDatabase()
        #expect(try await database.settings.value(for: ReaderSettings.userThemes) == [])
        let themes = [
            UserTheme(id: Self.idA, name: "Sepia", page: .color(ReaderColor(hex: 0x336699)), basedOn: .parchment),
            UserTheme(
                id: Self.idB, name: nil,
                page: .image(ThemeImage(fileName: "b.jpg", averageColor: ReaderColor(red: 0.5, green: 0.25, blue: 1))),
                text: ReaderColor(hex: 0xFFFFFF)),
        ]
        try await database.settings.set(themes, for: ReaderSettings.userThemes)
        #expect(try database.strings(Self.listRow) == [
            #"[{"basedOn":"parchment","id":"0A1B2C3D-0000-4000-8000-00000000000A","name":"Sepia","page":"color","pageColor":{"blue":0.6,"green":0.4,"red":0.2}},{"id":"0A1B2C3D-0000-4000-8000-00000000000B","page":"image","pageColor":{"blue":1,"green":0.25,"red":0.5},"pageImage":"b.jpg","textColor":{"blue":1,"green":1,"red":1}}]"#,
        ])
        #expect(try await database.settings.value(for: ReaderSettings.userThemes) == themes)
    }

    /// Each theme is read by itself: one without an id or a page is left out, the others
    /// stay; a base this version does not know is none.
    @Test func aListOfAnotherVersionIsReadThemeByTheme() async throws {
        let (database, _) = try makeDatabase()
        try database.execute(#"""
            INSERT INTO settings (key, value) VALUES ('reader.userThemes', '[
                {"id":"0A1B2C3D-0000-4000-8000-00000000000A","name":"Kept","page":"color","pageColor":{"red":1,"green":0,"blue":0},"basedOn":"sepia","glow":true},
                {"name":"No id","page":"color","pageColor":{"red":0,"green":1,"blue":0}},
                {"id":"not a uuid","page":"color","pageColor":{"red":0,"green":1,"blue":0}},
                {"id":"0A1B2C3D-0000-4000-8000-00000000000C","page":"color"},
                {"id":"0A1B2C3D-0000-4000-8000-00000000000D","page":"gradient","pageColor":{"red":0,"green":1,"blue":0}},
                {"id":"0A1B2C3D-0000-4000-8000-00000000000E","page":"image"},
                42,
                "theme",
                {"id":"0A1B2C3D-0000-4000-8000-00000000000B","page":"image","pageImage":"b.jpg","textColor":"white","basedOn":"black"}
            ]')
            """#)
        let themes = try await database.settings.value(for: ReaderSettings.userThemes)
        #expect(themes == [
            UserTheme(id: Self.idA, name: "Kept", page: .color(ReaderColor(red: 1, green: 0, blue: 0))),
            UserTheme(
                id: Self.idB, name: nil, page: .image(ThemeImage(fileName: "b.jpg", averageColor: ReaderColor(hex: 0xFFFFFF))),
                basedOn: .black),
        ])
        try database.execute("UPDATE settings SET value = '{\"not\":\"a list\"}' WHERE key = 'reader.userThemes'")
        #expect(try await database.settings.value(for: ReaderSettings.userThemes) == [])
    }

    /// The appearance keeps a copy of the selected theme, so the page renders with no
    /// lookup; build 1's "color" and "image" rows read as the unnamed legacy theme.
    @Test(arguments: [
        (#"{"theme":"user","themeID":"0A1B2C3D-0000-4000-8000-00000000000A","themeColor":{"red":0.2,"green":0.4,"blue":0.6},"themeName":"Blue","basedOn":"dark"}"#,
         ReaderTheme.user(UserTheme(id: UserThemeStorageTests.idA, name: "Blue", page: .color(ReaderColor(hex: 0x336699)), basedOn: .dark)) as ReaderTheme?),
        (#"{"theme":"user","themeID":"0A1B2C3D-0000-4000-8000-00000000000A","themeImage":"p.jpg","basedOn":"neon"}"#,
         .user(UserTheme(id: UserThemeStorageTests.idA, name: nil, page: .image(ThemeImage(fileName: "p.jpg", averageColor: ReaderColor(hex: 0xFFFFFF)))))),
        (#"{"theme":"user","themeColor":{"red":0.2,"green":0.4,"blue":0.6}}"#, nil),
        (#"{"theme":"user","themeID":"0A1B2C3D-0000-4000-8000-00000000000A"}"#, nil),
        (#"{"theme":"color","themeColor":{"red":0.2,"green":0.4,"blue":0.6}}"#,
         .user(UserTheme(id: UserTheme.legacyID, name: nil, page: .color(ReaderColor(hex: 0x336699))))),
        (#"{"theme":"image","themeImage":"old.jpg","themeColor":{"red":0.2,"green":0.4,"blue":0.6}}"#,
         .user(UserTheme(
            id: UserTheme.legacyID, name: nil,
            page: .image(ThemeImage(fileName: "old.jpg", averageColor: ReaderColor(hex: 0x336699)))))),
        (#"{"theme":"image","themeColor":{"red":0.2,"green":0.4,"blue":0.6}}"#, nil),
        (#"{"theme":"parchment"}"#, .parchment),
    ])
    func theAppearancesThemeIsRead(_ text: String, _ expected: ReaderTheme?) async throws {
        let (database, _) = try makeDatabase()
        try database.execute("INSERT INTO settings (key, value) VALUES ('reader.appearance', '\(text)')")
        // An earlier build's one theme is both modes'; one that can't be read, each mode's own.
        let themes = try await database.settings.value(for: ReaderSettings.appearance).themes
        #expect(themes == expected.map(ReaderThemes.init(both:)) ?? ReaderThemes())
    }

    /// The list and the appearance change in one transaction, and only what changed is
    /// written.
    @Test func theListAndTheAppearanceChangeTogether() async throws {
        let (database, _) = try makeDatabase()
        let theme = UserTheme(id: Self.idA, name: "Mine", page: .color(ReaderColor(hex: 0x204060)), basedOn: .black)
        let result = try await database.settings.changeThemes { themes, appearance in
            themes.append(theme)
            appearance.themes.dark = .user(theme)
            return themes.count
        }
        #expect(result == 1)
        #expect(try await database.settings.value(for: ReaderSettings.userThemes) == [theme])
        #expect(try await database.settings.value(for: ReaderSettings.appearance).themes == ReaderThemes(dark: .user(theme)))

        // Nothing changed: no row is written (a read in a write transaction).
        try database.execute("DELETE FROM settings WHERE key = 'reader.appearance'")
        let count = try await database.settings.changeThemes { themes, _ in themes.count }
        #expect(count == 1)
        #expect(try database.strings("SELECT key FROM settings ORDER BY key") == ["reader.userThemes"])
    }

    @Test func aThemesPaletteAndPictureComeFromItsPageAndText() {
        let light = UserTheme(name: "Light", page: .color(ReaderColor(hex: 0xFFF5CC)))
        #expect(light.palette.background == ReaderColor(hex: 0xFFF5CC))
        #expect(light.palette.text == BuiltInTheme.paper.palette.text)
        #expect(light.picture == nil)
        #expect(!light.hasLowContrast)

        let photo = ThemeImage(fileName: "c.jpg", averageColor: ReaderColor(hex: 0x101010))
        let night = UserTheme(name: nil, page: .image(photo))
        #expect(night.palette.background == photo.averageColor)
        #expect(night.palette.isDark)
        #expect(night.picture == photo)
        #expect(ReaderTheme.user(night).picture == photo)
        #expect(ReaderTheme.user(night).palette == night.palette)

        var chosen = light
        chosen.text = ReaderColor(hex: 0x00AA00)
        #expect(chosen.palette.text == ReaderColor(hex: 0x00AA00))
        #expect(chosen.hasLowContrast)
        chosen.text = ReaderColor(hex: 0x000000)
        #expect(!chosen.hasLowContrast)
    }

    @Test func builtInsAndUserThemesAreTold() {
        #expect(ReaderTheme.named == [.paper, .parchment, .eyeCareGreen, .dark, .black])
        #expect(BuiltInTheme.allCases.map(ReaderTheme.init) == ReaderTheme.named)
        #expect(ReaderTheme.named.map(\.builtIn) == BuiltInTheme.allCases)
        #expect(ReaderTheme.named.allSatisfy { $0.userTheme == nil && $0.picture == nil })
        #expect(ReaderTheme.named.map(\.palette) == BuiltInTheme.allCases.map(\.palette))
        let user = ReaderTheme.user(UserTheme(name: "x", page: .color(ReaderColor(hex: 0)), basedOn: .dark))
        #expect(user.builtIn == nil)
        #expect(user.userTheme?.basedOn == .dark)
        #expect(BuiltInTheme.allCases.map(\.rawValue) == ["paper", "parchment", "eyeCareGreen", "dark", "black"])
    }

    @Test func namesAreTrimmedAndShort() {
        #expect(UserTheme(name: "  夜间  ", page: .color(ReaderColor(hex: 0))).name == "夜间")
        #expect(UserTheme(name: " \n ", page: .color(ReaderColor(hex: 0))).name == nil)
        let long = String(repeating: "长", count: 80)
        #expect(UserTheme(name: long, page: .color(ReaderColor(hex: 0))).name?.count == UserTheme.maxNameLength)
        var renamed = UserTheme(name: "A", page: .color(ReaderColor(hex: 0)))
        renamed.name = "  B  "
        #expect(renamed.name == "B")
    }
}
