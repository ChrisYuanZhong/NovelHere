import CoreModel
import Foundation
import Testing
import TTSPlanning
@testable import Storage

/// The reader's appearance (PLAN 4.5) and the step settings (PLAN 8, 跳转步长): one row each
/// in a stored form of Storage's own, read member by member; and the chapter hashes the
/// bookmarks are found again by (PLAN 4.1).
@Suite struct ReaderAndStepSettingsTests {
    static let appearanceRow = "SELECT value FROM settings WHERE key = 'reader.appearance'"
    static let stepsRow = "SELECT value FROM settings WHERE key = 'listening.steps'"

    // MARK: - Appearance

    @Test func theDefaultsAreChosenForChineseText() {
        let appearance = ReaderAppearance()
        #expect(appearance.theme == nil)
        #expect(appearance.resolvedTheme(systemIsDark: false) == .paper)
        #expect(appearance.resolvedTheme(systemIsDark: true) == .dark)
        #expect(appearance.font == .system)
        #expect(appearance.fontSize == 19)
        #expect(appearance.indentsFirstLine)
        #expect(appearance.justifies)
        #expect(!appearance.keepsScreenOn)
        #expect(appearance.pageTurn == .slide)
    }

    /// The row's text is what another version of the app will have to read.
    @Test func theStoredShapeOfTheAppearanceIsFrozen() async throws {
        let (database, _) = try makeDatabase()
        try await database.settings.set(ReaderAppearance(), for: ReaderSettings.appearance)
        #expect(try database.strings(Self.appearanceRow) == [
            #"{"font":"system","fontSize":19,"horizontalMargin":20,"indentsFirstLine":true,"justifies":true,"keepsScreenOn":false,"lineSpacing":0.45,"pageTurn":"slide","paragraphSpacing":0.75}"#,
        ])
        let mine = ReaderAppearance(
            theme: .image(ThemeImage(fileName: "a.jpg", averageColor: ReaderColor(red: 0.5, green: 0.25, blue: 1))),
            font: .imported(postScriptName: "LXGWWenKai-Regular"), fontSize: 22, lineSpacing: 0.6, paragraphSpacing: 1,
            horizontalMargin: 32, indentsFirstLine: false, justifies: false, keepsScreenOn: true, pageTurn: .curl)
        try await database.settings.set(mine, for: ReaderSettings.appearance)
        #expect(try database.strings(Self.appearanceRow) == [
            #"{"font":"imported","fontName":"LXGWWenKai-Regular","fontSize":22,"horizontalMargin":32,"indentsFirstLine":false,"justifies":false,"keepsScreenOn":true,"lineSpacing":0.6,"pageTurn":"curl","paragraphSpacing":1,"theme":"image","themeColor":{"blue":1,"green":0.25,"red":0.5},"themeImage":"a.jpg"}"#,
        ])
        #expect(try await database.settings.value(for: ReaderSettings.appearance) == mine)
    }

    /// Scroll (Infinite), the whole book as one scroll, is one more page turn in the same
    /// member, not a member of its own.
    @Test func theInfiniteScrollPageTurnIsStoredAsAPageTurn() async throws {
        let (database, _) = try makeDatabase()
        let infinite = ReaderAppearance(pageTurn: .infiniteScroll)
        try await database.settings.set(infinite, for: ReaderSettings.appearance)
        #expect(try database.strings(Self.appearanceRow) == [
            #"{"font":"system","fontSize":19,"horizontalMargin":20,"indentsFirstLine":true,"justifies":true,"keepsScreenOn":false,"lineSpacing":0.45,"pageTurn":"infiniteScroll","paragraphSpacing":0.75}"#,
        ])
        #expect(try await database.settings.value(for: ReaderSettings.appearance) == infinite)
    }

    @Test(arguments: [
        ReaderTheme.paper, .parchment, .eyeCareGreen, .dark, .black, .color(ReaderColor(hex: 0x336699)),
        .image(ThemeImage(fileName: "b.jpg", averageColor: ReaderColor(hex: 0x102030))),
    ])
    func everyThemeRoundTrips(_ theme: ReaderTheme) async throws {
        let (database, _) = try makeDatabase()
        let mine = ReaderAppearance(theme: theme, font: .family("Songti SC"))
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
            expected: ReaderAppearance(theme: .black, fontSize: 24)),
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
            text: #"{"fontSize":21,"pageTurn":"continuous"}"#, expected: ReaderAppearance(fontSize: 21, pageTurn: .slide)),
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

    @Test func aRemovedFontFallsBackToTheSystemFont() {
        let imported = ReaderAppearance(font: .imported(postScriptName: "Gone-Regular"), fontSize: 25)
        #expect(imported.withoutFonts(["Gone-Regular"]) == ReaderAppearance(fontSize: 25))
        #expect(imported.withoutFonts(["Other"]) == imported)
        let family = ReaderAppearance(font: .family("Gone-Regular"))
        #expect(family.withoutFonts(["Gone-Regular"]) == family)
    }

    /// Text on a custom background is dark on light colors and light on dark ones.
    @Test func aCustomThemeSetsTextToSuitItsBackground() {
        #expect(ReaderTheme.color(ReaderColor(hex: 0xFFF5CC)).palette.text == ReaderTheme.paper.palette.text)
        #expect(ReaderTheme.color(ReaderColor(hex: 0x203040)).palette.text == ReaderTheme.dark.palette.text)
        #expect(ReaderTheme.color(ReaderColor(hex: 0x203040)).palette.isDark)
        #expect(!ReaderTheme.paper.palette.isDark)
        #expect(ReaderTheme.black.palette.isDark)
        #expect(ReaderTheme.dark.palette.isDark)
        let photo = ThemeImage(fileName: "c.jpg", averageColor: ReaderColor(hex: 0x101010))
        #expect(ReaderTheme.image(photo).palette.background == photo.averageColor)
        #expect(ReaderTheme.image(photo).palette.isDark)
    }

    /// Mid-tone backgrounds, where neither theme text color reaches WCAG AA, get pure black
    /// or white; every background gets at least 4.5:1.
    @Test func aCustomThemesTextAlwaysReachesAAContrast() {
        let midGray = ReaderColor(red: 0.47, green: 0.47, blue: 0.47)  // luminance about 0.19
        #expect((0.1...0.24).contains(midGray.luminance))
        let palette = ReaderTheme.color(midGray).palette
        #expect([ReaderColor(hex: 0x000000), ReaderColor(hex: 0xFFFFFF)].contains(palette.text))
        #expect(ReaderPalette.contrast(palette.text, midGray) >= 4.5)
        #expect(palette.isDark == (palette.text.luminance > midGray.luminance))
        for step in 0...64 {
            let value = Double(step) / 64
            for color in [
                ReaderColor(red: value, green: value, blue: value), ReaderColor(red: value, green: 0.2, blue: 1 - value),
                ReaderColor(red: 1 - value, green: value, blue: 0.1),
            ] {
                let text = ReaderTheme.color(color).palette.text
                #expect(ReaderPalette.contrast(text, color) >= 4.5, "background \(color)")
            }
        }
        #expect(ReaderTheme.named.allSatisfy { ReaderPalette.contrast($0.palette.text, $0.palette.background) >= 4.5 })
    }

    // MARK: - Steps

    @Test func theStoredShapeOfTheStepsIsFrozen() async throws {
        let (database, _) = try makeDatabase()
        #expect(try await database.settings.value(for: ListeningSettings.steps) == StepSettings())
        try await database.settings.set(StepSettings(), for: ListeningSettings.steps)
        #expect(try database.strings(Self.stepsRow) == [
            #"{"bigSkip":{"amount":5,"unit":"minute"},"skip":{"amount":30,"unit":"second"},"track":"paragraph"}"#,
        ])
        let mine = StepSettings(
            skip: SkipStep(amount: 3, unit: .sentence), bigSkip: SkipStep(amount: 2, unit: .paragraph), track: .skipStep)
        try await database.settings.set(mine, for: ListeningSettings.steps)
        #expect(try database.strings(Self.stepsRow) == [
            #"{"bigSkip":{"amount":2,"unit":"paragraph"},"skip":{"amount":3,"unit":"sentence"},"track":"skipStep"}"#,
        ])
        #expect(try await database.settings.value(for: ListeningSettings.steps) == mine)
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
            expected: StepSettings(bigSkip: SkipStep(amount: 10, unit: .minute), track: .chapter)),
        ForeignSteps(
            testDescription: "an amount without its unit",
            text: #"{"skip":{"amount":2},"track":"sentence"}"#, expected: StepSettings(track: .sentence)),
        ForeignSteps(
            testDescription: "an amount out of range",
            text: #"{"skip":{"amount":0,"unit":"character"}}"#,
            expected: StepSettings(skip: SkipStep(amount: 1, unit: .character))),
        ForeignSteps(
            testDescription: "a track step this version does not know",
            text: #"{"track":"volume","skip":{"amount":45,"unit":"second"}}"#,
            expected: StepSettings(skip: SkipStep(amount: 45, unit: .second))),
        ForeignSteps(testDescription: "not an object", text: "[30]", expected: StepSettings()),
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
