import CoreModel
import Foundation
import Testing
import TTSPlanning
@testable import Storage

/// The reader's appearance (PLAN 4.5) and the step settings (PLAN 8, 跳转步长): one row each
/// in a stored form of Storage's own, read member by member; and the chapter hashes the
/// bookmarks are found again by (PLAN 4.1).
@Suite struct ReaderAndStepSettingsTests {
    /// A user theme with a page color and the automatic text color.
    static func colorTheme(_ color: ReaderColor) -> ReaderTheme {
        .user(UserTheme(name: nil, page: .color(color)))
    }

    static let appearanceRow = "SELECT value FROM settings WHERE key = 'reader.appearance'"
    static let stepsRow = "SELECT value FROM settings WHERE key = 'listening.steps'"

    // MARK: - Appearance

    @Test func theDefaultsAreChosenForChineseText() {
        let appearance = ReaderAppearance()
        // The owner's defaults (decision 150).
        #expect(appearance.themes[isDark: false] == .parchment)
        #expect(appearance.themes[isDark: true] == .dark)
        #expect(appearance.font == .system)
        #expect(appearance.fontSize == 19)
        #expect(appearance.indentsFirstLine)
        #expect(appearance.justifies)
        #expect(!appearance.keepsScreenOn)
        // Scroll (Infinite) is the default page turn (owner, 2026-11-30).
        #expect(appearance.pageTurn == .infiniteScroll)
    }

    /// The row's text is what another version of the app will have to read.
    @Test func theStoredShapeOfTheAppearanceIsFrozen() async throws {
        let (database, _) = try makeDatabase()
        try await database.settings.set(ReaderAppearance(), for: ReaderSettings.appearance)
        #expect(try database.strings(Self.appearanceRow) == [
            #"{"font":"system","fontSize":19,"horizontalMargin":20,"indentsFirstLine":true,"justifies":true,"keepsScreenOn":false,"lineSpacing":0.45,"pageTurn":"infiniteScroll","paragraphSpacing":0.75,"showsBookFormatting":true}"#,
        ])
        let picture = UserTheme(
            id: UUID(uuidString: "0A1B2C3D-0000-4000-8000-000000000001")!, name: "Night Photo",
            page: .image(ThemeImage(fileName: "a.jpg", averageColor: ReaderColor(red: 0.5, green: 0.25, blue: 1))),
            text: ReaderColor(red: 1, green: 1, blue: 0.5), basedOn: .dark)
        let mine = ReaderAppearance(
            themes: ReaderThemes(light: .paper, dark: .user(picture)),
            font: .imported(postScriptName: "LXGWWenKai-Regular"), fontSize: 22, lineSpacing: 0.6, paragraphSpacing: 1,
            horizontalMargin: 32, indentsFirstLine: false, justifies: false, keepsScreenOn: true, pageTurn: .curl)
        try await database.settings.set(mine, for: ReaderSettings.appearance)
        #expect(try database.strings(Self.appearanceRow) == [
            #"{"darkTheme":{"basedOn":"dark","textColor":{"blue":0.5,"green":1,"red":1},"theme":"user","themeColor":{"blue":1,"green":0.25,"red":0.5},"themeID":"0A1B2C3D-0000-4000-8000-000000000001","themeImage":"a.jpg","themeName":"Night Photo"},"font":"imported","fontName":"LXGWWenKai-Regular","fontSize":22,"horizontalMargin":32,"indentsFirstLine":false,"justifies":false,"keepsScreenOn":true,"lightTheme":{"theme":"paper"},"lineSpacing":0.6,"pageTurn":"curl","paragraphSpacing":1,"showsBookFormatting":true}"#,
        ])
        #expect(try await database.settings.value(for: ReaderSettings.appearance) == mine)

        let color = UserTheme(
            id: UUID(uuidString: "0A1B2C3D-0000-4000-8000-000000000002")!, name: nil, page: .color(ReaderColor(hex: 0x336699)))
        try await database.settings.set(ReaderAppearance(themes: ReaderThemes(light: .user(color))), for: ReaderSettings.appearance)
        #expect(try database.strings(Self.appearanceRow) == [
            #"{"font":"system","fontSize":19,"horizontalMargin":20,"indentsFirstLine":true,"justifies":true,"keepsScreenOn":false,"lightTheme":{"theme":"user","themeColor":{"blue":0.6,"green":0.4,"red":0.2},"themeID":"0A1B2C3D-0000-4000-8000-000000000002"},"lineSpacing":0.45,"pageTurn":"infiniteScroll","paragraphSpacing":0.75,"showsBookFormatting":true}"#,
        ])
    }

    /// Book formatting (decision 70) is on unless the user turned it off; a row written
    /// before it existed reads as on.
    @Test func bookFormattingIsOnUnlessTurnedOff() async throws {
        let (database, _) = try makeDatabase()
        try database.execute(#"""
            INSERT INTO settings (key, value) VALUES ('reader.appearance', '{"font":"system","fontSize":21}')
            """#)
        let old = try await database.settings.value(for: ReaderSettings.appearance)
        #expect(old.showsBookFormatting)
        #expect(old.fontSize == 21)

        let off = ReaderAppearance(showsBookFormatting: false)
        try await database.settings.set(off, for: ReaderSettings.appearance)
        #expect(try database.strings(Self.appearanceRow) == [
            #"{"font":"system","fontSize":19,"horizontalMargin":20,"indentsFirstLine":true,"justifies":true,"keepsScreenOn":false,"lineSpacing":0.45,"pageTurn":"infiniteScroll","paragraphSpacing":0.75,"showsBookFormatting":false}"#,
        ])
        #expect(try await database.settings.value(for: ReaderSettings.appearance) == off)
    }

    /// Build 1's single custom theme, read by this version: the unnamed user theme with the
    /// fixed legacy id.
    @Test func buildOnesCustomThemeIsTheUnnamedUserTheme() async throws {
        let (database, _) = try makeDatabase()
        try database.execute(#"""
            INSERT INTO settings (key, value) VALUES ('reader.appearance',
            '{"font":"imported","fontName":"LXGWWenKai-Regular","fontSize":22,"pageTurn":"curl","theme":"image","themeColor":{"blue":1,"green":0.25,"red":0.5},"themeImage":"a.jpg"}')
            """#)
        let read = try await database.settings.value(for: ReaderSettings.appearance)
        let theme = try #require(read.themes.light.userTheme)
        #expect(read.themes == ReaderThemes(both: .user(theme)))
        #expect(theme.id == UserTheme.legacyID)
        #expect(theme.name == nil)
        #expect(theme.basedOn == nil)
        #expect(theme.text == nil)
        #expect(theme.page == .image(ThemeImage(fileName: "a.jpg", averageColor: ReaderColor(red: 0.5, green: 0.25, blue: 1))))
        #expect(read.font == .imported(postScriptName: "LXGWWenKai-Regular"))
        #expect(read.fontSize == 22)

        try database.execute(#"""
            UPDATE settings SET value = '{"theme":"color","themeColor":{"blue":0.6,"green":0.4,"red":0.2}}' WHERE key = 'reader.appearance'
            """#)
        let color = try #require(try await database.settings.value(for: ReaderSettings.appearance).themes.dark.userTheme)
        #expect(color == UserTheme(id: UserTheme.legacyID, name: nil, page: .color(ReaderColor(red: 0.2, green: 0.4, blue: 0.6))))
    }

    /// Scroll (Infinite), the whole book as one scroll, is one more page turn in the same
    /// member, not a member of its own.
    @Test func theInfiniteScrollPageTurnIsStoredAsAPageTurn() async throws {
        let (database, _) = try makeDatabase()
        let infinite = ReaderAppearance(pageTurn: .infiniteScroll)
        try await database.settings.set(infinite, for: ReaderSettings.appearance)
        #expect(try database.strings(Self.appearanceRow) == [
            #"{"font":"system","fontSize":19,"horizontalMargin":20,"indentsFirstLine":true,"justifies":true,"keepsScreenOn":false,"lineSpacing":0.45,"pageTurn":"infiniteScroll","paragraphSpacing":0.75,"showsBookFormatting":true}"#,
        ])
        #expect(try await database.settings.value(for: ReaderSettings.appearance) == infinite)
    }

    @Test(arguments: [
        ReaderTheme.paper, .parchment, .eyeCareGreen, .dark, .black,
        .user(UserTheme(name: "Blue", page: .color(ReaderColor(hex: 0x336699)), basedOn: .paper)),
        .user(UserTheme(name: nil, page: .image(ThemeImage(fileName: "b.jpg", averageColor: ReaderColor(hex: 0x102030))))),
        .user(UserTheme(
            name: "  Green ink on white  ", page: .color(ReaderColor(hex: 0xFFFFFF)), text: ReaderColor(hex: 0x00AA00),
            basedOn: .eyeCareGreen)),
    ])
    func everyThemeRoundTrips(_ theme: ReaderTheme) async throws {
        let (database, _) = try makeDatabase()
        let mine = ReaderAppearance(themes: ReaderThemes(both: theme), font: .family("Songti SC"))
        try await database.settings.set(mine, for: ReaderSettings.appearance)
        #expect(try await database.settings.value(for: ReaderSettings.appearance) == mine)
    }

    struct ForeignRow: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var text: String
        var expected: ReaderAppearance
    }

    static let foreignAppearanceRows: [ForeignRow] = [
        ForeignRow(
            testDescription: "a member this version does not know",
            text: #"{"fontSize":24,"theme":"black","hyphenates":true}"#,
            expected: ReaderAppearance(themes: ReaderThemes(both: .black), fontSize: 24)),
        ForeignRow(
            testDescription: "a theme for each mode, beside an earlier build's one theme",
            text: #"{"theme":"black","lightTheme":{"theme":"parchment"}}"#,
            expected: ReaderAppearance(themes: ReaderThemes(light: .parchment, dark: .black))),
        ForeignRow(
            testDescription: "a theme for dark mode alone",
            text: #"{"darkTheme":{"theme":"black"}}"#, expected: ReaderAppearance(themes: ReaderThemes(dark: .black))),
        ForeignRow(
            testDescription: "a light theme this version does not know",
            text: #"{"lightTheme":{"theme":"sepia"},"darkTheme":{"theme":"black"}}"#,
            expected: ReaderAppearance(themes: ReaderThemes(dark: .black))),
        ForeignRow(
            testDescription: "a theme this version does not know",
            text: #"{"fontSize":24,"theme":"sepia"}"#, expected: ReaderAppearance(fontSize: 24)),
        ForeignRow(
            testDescription: "a color theme without its color",
            text: #"{"theme":"color","justifies":false}"#, expected: ReaderAppearance(justifies: false)),
        ForeignRow(
            testDescription: "an imported font without its name",
            text: #"{"font":"imported","fontSize":30}"#, expected: ReaderAppearance(fontSize: 30)),
        ForeignRow(
            testDescription: "the scroll page turn an earlier build wrote, read as Scroll (one chapter at a time)",
            text: #"{"fontSize":21,"pageTurn":"scroll"}"#, expected: ReaderAppearance(fontSize: 21, pageTurn: .scroll)),
        ForeignRow(
            testDescription: "a page turn this version does not know",
            text: #"{"fontSize":21,"pageTurn":"continuous"}"#, expected: ReaderAppearance(fontSize: 21, pageTurn: .infiniteScroll)),
        ForeignRow(
            testDescription: "members of another type",
            text: #"{"fontSize":"big","pageTurn":3,"keepsScreenOn":true}"#, expected: ReaderAppearance(keepsScreenOn: true)),
        ForeignRow(
            testDescription: "a size out of range",
            text: #"{"fontSize":400}"#, expected: ReaderAppearance(fontSize: ReaderAppearance.fontSizeRange.upperBound)),
        ForeignRow(testDescription: "not JSON", text: "paper", expected: ReaderAppearance()),
    ]

    @Test(arguments: foreignAppearanceRows)
    func anAppearanceRowOfAnotherVersionIsReadMemberByMember(_ row: ForeignRow) async throws {
        let (database, _) = try makeDatabase()
        try database.execute("INSERT INTO settings (key, value) VALUES ('reader.appearance', '\(row.text)')")
        #expect(try await database.settings.value(for: ReaderSettings.appearance) == row.expected)
    }

    /// Decision 146: a user theme edited or deleted changes wherever it is picked, and only there.
    @Test func aUserThemePickedForBothModesChangesInBoth() {
        var theme = UserTheme(name: "Mine", page: .color(ReaderColor(hex: 0x336699)), basedOn: .parchment)
        var both = ReaderThemes(both: .user(theme))
        #expect(both.userThemes == [theme])
        theme.name = "Ours"
        both.update(theme)
        #expect(both == ReaderThemes(both: .user(theme)))
        both.remove(id: theme.id, basedOn: theme.basedOn)
        #expect(both == ReaderThemes(both: .parchment))

        var dark = ReaderThemes(light: .eyeCareGreen, dark: .user(theme))
        dark.remove(id: UUID(), basedOn: nil)
        #expect(dark.userTheme(id: theme.id) == theme)
        dark.remove(id: theme.id, basedOn: nil)
        #expect(dark == ReaderThemes(light: .eyeCareGreen))
    }

    @Test func aRemovedFontFallsBackToTheSystemFont() {
        let imported = ReaderAppearance(font: .imported(postScriptName: "Gone-Regular"), fontSize: 25)
        #expect(imported.withoutFonts(["Gone-Regular"]) == ReaderAppearance(fontSize: 25))
        #expect(imported.withoutFonts(["Other"]) == imported)
        let family = ReaderAppearance(font: .family("Gone-Regular"))
        #expect(family.withoutFonts(["Gone-Regular"]) == family)
    }

    /// Text on a custom background is dark on light colors and light on dark ones.
    @Test func aCustomThemeSetsTextToSuitItsBackground() {
        #expect(Self.colorTheme(ReaderColor(hex: 0xFFF5CC)).palette.text == ReaderTheme.paper.palette.text)
        #expect(Self.colorTheme(ReaderColor(hex: 0x203040)).palette.text == ReaderTheme.dark.palette.text)
        #expect(Self.colorTheme(ReaderColor(hex: 0x203040)).palette.isDark)
        #expect(!ReaderTheme.paper.palette.isDark)
        #expect(ReaderTheme.black.palette.isDark)
        #expect(ReaderTheme.dark.palette.isDark)
        let photo = ThemeImage(fileName: "c.jpg", averageColor: ReaderColor(hex: 0x101010))
        #expect(ReaderTheme.user(UserTheme(name: nil, page: .image(photo))).palette.background == photo.averageColor)
        #expect(ReaderTheme.user(UserTheme(name: nil, page: .image(photo))).palette.isDark)
    }

    /// Mid-tone backgrounds, where neither theme text color reaches WCAG AA, get pure black
    /// or white; every background gets at least 4.5:1.
    @Test func aCustomThemesTextAlwaysReachesAAContrast() {
        let midGray = ReaderColor(red: 0.47, green: 0.47, blue: 0.47)  // luminance about 0.19
        #expect((0.1...0.24).contains(midGray.luminance))
        let palette = Self.colorTheme(midGray).palette
        #expect([ReaderColor(hex: 0x000000), ReaderColor(hex: 0xFFFFFF)].contains(palette.text))
        #expect(ReaderPalette.contrast(palette.text, midGray) >= 4.5)
        #expect(palette.isDark == (palette.text.luminance > midGray.luminance))
        for step in 0...64 {
            let value = Double(step) / 64
            for color in [
                ReaderColor(red: value, green: value, blue: value), ReaderColor(red: value, green: 0.2, blue: 1 - value),
                ReaderColor(red: 1 - value, green: value, blue: 0.1),
            ] {
                let text = Self.colorTheme(color).palette.text
                #expect(ReaderPalette.contrast(text, color) >= 4.5, "background \(color)")
            }
        }
        #expect(ReaderTheme.named.allSatisfy { ReaderPalette.contrast($0.palette.text, $0.palette.background) >= 4.5 })
    }

    // MARK: - Steps

    /// What a row without Siri's steps reads as: the buttons' steps it holds, with Siri's a
    /// copy of each; a step it lacks is the default, the buttons' or Siri's (decision 123).
    static func copied(skip: SkipStep? = nil, bigSkip: SkipStep? = nil) -> StepSettings {
        StepSettings(
            skip: skip ?? StepSettings.defaultSkip, bigSkip: bigSkip ?? StepSettings.defaultBigSkip,
            siriSkip: skip ?? StepSettings.defaultSiriSkip, siriBigSkip: bigSkip ?? StepSettings.defaultSiriBigSkip)
    }

    @Test func theStoredShapeOfTheStepsIsFrozen() async throws {
        let (database, _) = try makeDatabase()
        #expect(try await database.settings.value(for: ListeningSettings.steps) == StepSettings())
        try await database.settings.set(StepSettings(), for: ListeningSettings.steps)
        #expect(try database.strings(Self.stepsRow) == [
            #"{"bigSkip":{"amount":1,"amounts":{},"unit":"minute"},"siriBigSkip":{"amount":2,"amounts":{},"unit":"minute"},"siriSkip":{"amount":2,"amounts":{},"unit":"sentence"},"skip":{"amount":1,"amounts":{},"unit":"sentence"}}"#,
        ])
        var skip = SkipStep(.skip, unit: .second)
        skip.amount = 45
        skip.unit = .sentence
        skip.amount = 3
        var bigSkip = StepSettings.defaultBigSkip
        bigSkip.unit = .paragraph
        bigSkip.amount = 2
        // Siri differs from the buttons (requests-9).
        let siriSkip = SkipStep(amount: 1, unit: .paragraph, kind: .siriSkip)
        var siriBigSkip = StepSettings.defaultSiriBigSkip
        siriBigSkip.amount = 10
        let mine = StepSettings(skip: skip, bigSkip: bigSkip, siriSkip: siriSkip, siriBigSkip: siriBigSkip)
        try await database.settings.set(mine, for: ListeningSettings.steps)
        #expect(try database.strings(Self.stepsRow) == [
            #"{"bigSkip":{"amount":2,"amounts":{"paragraph":2},"unit":"paragraph"},"siriBigSkip":{"amount":10,"amounts":{"minute":10},"unit":"minute"},"siriSkip":{"amount":1,"amounts":{"paragraph":1},"unit":"paragraph"},"skip":{"amount":3,"amounts":{"second":45,"sentence":3},"unit":"sentence"}}"#,
        ])
        let read = try await database.settings.value(for: ListeningSettings.steps)
        #expect(read == mine)
        #expect(read.skip.amounts == [.second: 45, .sentence: 3])
        #expect(read.bigSkip.kind == .bigSkip)
        #expect(read.bigSkip.amount(in: .sentence) == 10)
        #expect(read.siriSkip.kind == .siriSkip)
        #expect(read.siriBigSkip.kind == .siriBigSkip)
        #expect(read.siriBigSkip.amount(in: .paragraph) == 3)
    }

    struct EarlierSteps: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var text: String
        var skip: SkipStep
        var bigSkip: SkipStep
        /// Siri's Jump step as read: a copy of the buttons' when the row holds one.
        var siriBigSkip: SkipStep? = nil
    }

    /// Rows of builds before requests-9 (with `track`, without Siri's steps), one per line of
    /// design §2.6's table.
    static let earlierStepRows: [EarlierSteps] = [
        EarlierSteps(
            testDescription: "the defaults with a paragraph for Previous / Next",
            text: #"{"bigSkip":{"amount":5,"amounts":{},"unit":"minute"},"skip":{"amount":30,"amounts":{},"unit":"second"},"track":"paragraph"}"#,
            // The old defaults' units were written out; an amount left unset is today's.
            skip: SkipStep(.skip, unit: .second), bigSkip: StepSettings.defaultBigSkip),
        EarlierSteps(
            testDescription: "chosen steps with a chapter for Previous / Next",
            text: #"{"bigSkip":{"amount":3,"amounts":{"paragraph":3},"unit":"paragraph"},"skip":{"amount":2,"amounts":{"sentence":2},"unit":"sentence"},"track":"chapter"}"#,
            skip: SkipStep(amount: 2, unit: .sentence), bigSkip: SkipStep(amount: 3, unit: .paragraph, kind: .bigSkip)),
        EarlierSteps(
            testDescription: "build 1's row",
            text: #"{"skip":{"amount":30,"unit":"sentence"}}"#,
            skip: SkipStep(.skip, unit: .sentence), bigSkip: StepSettings.defaultBigSkip,
            siriBigSkip: StepSettings.defaultSiriBigSkip),
    ]

    /// requests-9: a row without Siri's steps gives Siri the buttons' steps as read, so
    /// Siri moves as it did; `track` is ignored. Writing the value back stores all four
    /// steps, and no `track`.
    @Test(arguments: earlierStepRows)
    func aRowWithoutSiriStepsGivesSiriTheButtonsSteps(_ row: EarlierSteps) async throws {
        let (database, _) = try makeDatabase()
        try database.execute("INSERT INTO settings (key, value) VALUES ('listening.steps', '\(row.text)')")
        let read = try await database.settings.value(for: ListeningSettings.steps)
        #expect(read.skip == row.skip)
        #expect(read.bigSkip == row.bigSkip)
        #expect(read.siriSkip == row.skip)
        #expect(read.siriBigSkip == (row.siriBigSkip ?? row.bigSkip))
        #expect(read.siriSkip.kind == .siriSkip)
        #expect(read.siriBigSkip.kind == .siriBigSkip)

        // The copy is frozen by the first write: a later change of the buttons leaves Siri.
        var changed = read
        changed.skip = SkipStep(amount: 4, unit: .paragraph)
        try await database.settings.set(changed, for: ListeningSettings.steps)
        let text = try #require(try database.strings(Self.stepsRow).first ?? nil)
        #expect(!text.contains("track"))
        for member in ["\"skip\"", "\"bigSkip\"", "\"siriSkip\"", "\"siriBigSkip\""] {
            #expect(text.contains(member), "\(member)")
        }
        let again = try await database.settings.value(for: ListeningSettings.steps)
        #expect(again == changed)
        #expect(again.siriSkip == row.skip)
    }

    /// A Siri step this version cannot read is the buttons' step, and takes nothing else
    /// with it.
    @Test(arguments: [
        #"{"skip":{"amount":2,"unit":"sentence"},"siriSkip":[1],"siriBigSkip":{"amount":9,"unit":"minute"}}"#,
        #"{"skip":{"amount":2,"unit":"sentence"},"siriSkip":{"amount":2,"unit":"word"},"siriBigSkip":{"amount":9,"unit":"minute"}}"#,
    ])
    func anUnreadableSiriStepIsTheButtonsStep(_ text: String) async throws {
        let (database, _) = try makeDatabase()
        try database.execute("INSERT INTO settings (key, value) VALUES ('listening.steps', '\(text)')")
        let read = try await database.settings.value(for: ListeningSettings.steps)
        #expect(read.skip == SkipStep(amount: 2, unit: .sentence))
        #expect(read.siriSkip == SkipStep(amount: 2, unit: .sentence))
        #expect(read.bigSkip == StepSettings.defaultBigSkip)
        #expect(read.siriBigSkip == SkipStep(amount: 9, unit: .minute, kind: .siriBigSkip))
    }

    /// The shape build 1 wrote (amount and unit only) is read with design-2 §3's
    /// migration: an amount equal to the old default under another unit was carried over by
    /// the bug, so that unit shows its default. Siri's step is a copy of the migrated one.
    @Test(arguments: [
        ("skip", #"{"amount":30,"unit":"sentence"}"#, SkipUnit.sentence, 1, [SkipUnit: Int]()),
        ("skip", #"{"amount":30,"unit":"minute"}"#, .minute, 1, [:]),
        ("skip", #"{"amount":30,"unit":"second"}"#, .second, 30, [.second: 30]),
        ("skip", #"{"amount":45,"unit":"second"}"#, .second, 45, [.second: 45]),
        ("skip", #"{"amount":3,"unit":"paragraph"}"#, .paragraph, 3, [.paragraph: 3]),
        ("bigSkip", #"{"amount":5,"unit":"sentence"}"#, .sentence, 10, [:]),
        ("bigSkip", #"{"amount":5,"unit":"second"}"#, .second, 120, [:]),
        ("bigSkip", #"{"amount":10,"unit":"minute"}"#, .minute, 10, [.minute: 10]),
    ])
    func aBuildOneStepIsMigrated(
        _ member: String, _ text: String, _ unit: SkipUnit, _ amount: Int, _ amounts: [SkipUnit: Int]
    ) async throws {
        let (database, _) = try makeDatabase()
        try database.execute("INSERT INTO settings (key, value) VALUES ('listening.steps', '{\"\(member)\":\(text)}')")
        let settings = try await database.settings.value(for: ListeningSettings.steps)
        let step = member == "skip" ? settings.skip : settings.bigSkip
        #expect(step.kind == (member == "skip" ? .skip : .bigSkip))
        #expect(step.unit == unit)
        #expect(step.amount == amount)
        #expect(step.amounts == amounts)
        // Seconds are remembered as 30 / 120 either way: the old default or the unit's.
        #expect(step.amount(in: .second) == (member == "skip" ? (amounts[.second] ?? 30) : (amounts[.second] ?? 120)))
        // The other step is its default.
        #expect((member == "skip" ? settings.bigSkip : settings.skip) == (member == "skip" ? StepSettings.defaultBigSkip : StepSettings.defaultSkip))
        // Siri's step is the buttons' as read; the other is Siri's default.
        #expect((member == "skip" ? settings.siriSkip : settings.siriBigSkip) == step)
        #expect(
            (member == "skip" ? settings.siriBigSkip : settings.siriSkip)
                == (member == "skip" ? StepSettings.defaultSiriBigSkip : StepSettings.defaultSiriSkip))
    }

    struct ForeignSteps: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var text: String
        var expected: StepSettings
    }

    static let foreignStepRows: [ForeignSteps] = [
        ForeignSteps(
            testDescription: "a unit this version does not know",
            text: #"{"skip":{"amount":2,"unit":"word"},"bigSkip":{"amount":10,"unit":"minute"},"track":"chapter"}"#,
            expected: copied(bigSkip: SkipStep(amount: 10, unit: .minute, kind: .bigSkip))),
        ForeignSteps(
            testDescription: "an amount without its unit",
            text: #"{"skip":{"amount":2},"track":"sentence"}"#, expected: StepSettings()),
        ForeignSteps(
            testDescription: "an amount out of range",
            text: #"{"skip":{"amount":0,"unit":"character"}}"#,
            expected: copied(skip: SkipStep(amount: 1, unit: .character))),
        ForeignSteps(
            testDescription: "a track step, which this version ignores",
            text: #"{"track":"volume","skip":{"amount":45,"unit":"second"}}"#,
            expected: copied(skip: SkipStep(amount: 45, unit: .second))),
        ForeignSteps(testDescription: "not an object", text: "[30]", expected: StepSettings()),
        ForeignSteps(
            testDescription: "amounts with a unit this version does not know and a value that is no number",
            text: #"{"skip":{"amount":4,"unit":"sentence","amounts":{"sentence":4,"word":9,"second":"lots","character":5000}}}"#,
            expected: copied(skip: SkipStep(.skip, unit: .sentence, amounts: [.sentence: 4, .character: 1_000]))),
        ForeignSteps(
            testDescription: "amounts with a unit this version does not know as the current one",
            text: #"{"bigSkip":{"amount":4,"unit":"word","amounts":{"sentence":4}}}"#,
            expected: copied(bigSkip: SkipStep(.bigSkip, unit: .minute, amounts: [.sentence: 4]))),
        ForeignSteps(
            testDescription: "amounts that are not an object",
            text: #"{"skip":{"amount":30,"unit":"sentence","amounts":[1,2]}}"#,
            expected: copied(skip: SkipStep(.skip, unit: .sentence))),
        ForeignSteps(
            testDescription: "a Siri member of a later version beside the four",
            text: #"{"skip":{"amount":3,"unit":"sentence"},"siriSkip":{"amount":1,"unit":"paragraph"},"siriJump":{"amount":9}}"#,
            expected: StepSettings(
                skip: SkipStep(amount: 3, unit: .sentence), siriSkip: SkipStep(amount: 1, unit: .paragraph, kind: .siriSkip))),
    ]

    @Test(arguments: foreignStepRows)
    func aStepsRowOfAnotherVersionIsReadStepByStep(_ row: ForeignSteps) async throws {
        let (database, _) = try makeDatabase()
        try database.execute("INSERT INTO settings (key, value) VALUES ('listening.steps', '\(row.text)')")
        #expect(try await database.settings.value(for: ListeningSettings.steps) == row.expected)
    }

    @Test func aStepIsAtLeastOneAndTimesAreSeconds() {
        #expect(SkipStep(amount: -4, unit: .second).amount == 1)
        #expect(SkipStep(amount: 5_000, unit: .minute).amount == SkipStep.amountRange.upperBound)
        #expect(SkipStep(amount: 30, unit: .second).seconds == 30)
        #expect(SkipStep(amount: 5, unit: .minute).seconds == 300)
        #expect(SkipStep(amount: 2, unit: .paragraph).seconds == nil)
        #expect(SkipStep(amount: 7, unit: .character).request(.backward) == SeekRequest(amount: 7, unit: .character, direction: .backward))
    }

    // MARK: - Chapter hashes

    @Test func theChapterHashesAreObservedThroughAReimport() async throws {
        let (database, _) = try makeDatabase()
        let (book, chapters) = Sample.book(chapterCount: 3)
        try database.books.insert(book, chapters: chapters)
        var hashes = database.books.observeChapterHashes(bookID: book.id).makeAsyncIterator()
        #expect(await hashes.next() == chapters.map(\.textHash))

        var shorter = book
        shorter.chapterCount = 2
        try database.books.replaceContents(of: shorter, chapters: Array(chapters.prefix(2)))
        #expect(await hashes.next() == chapters.prefix(2).map(\.textHash))
        var unknown = database.books.observeChapterHashes(bookID: "nobody").makeAsyncIterator()
        #expect(await unknown.next() == [])
    }
}
