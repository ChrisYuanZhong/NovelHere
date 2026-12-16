import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSControl
import TTSPlanning
@testable import Storage

@Suite struct ReplacementRuleTests {
    private func makeLibrary() throws -> StorageDatabase {
        let (database, _) = try makeDatabase()
        for id in ["book-1", "book-2"] {
            let sample = Sample.book(id: id, chapterCount: 1)
            try database.books.insert(sample.book, chapters: sample.chapters)
        }
        return database
    }

    @Test func rulesRoundTripInTheOrderTheyWereAdded() async throws {
        let database = try makeLibrary()
        let rules = [
            ReplacementRule(pattern: "重庆", replacement: "chóng庆"),
            ReplacementRule(pattern: #"第(\d+)卷"#, replacement: "卷$1", isRegex: true, scope: .displayAndTTS, isEnabled: false),
            ReplacementRule(pattern: "行", replacement: "háng", bookID: "book-1"),
        ]
        for rule in rules {
            try await database.replacementRules.save(rule)
        }
        #expect(try await database.replacementRules.all() == rules)
    }

    @Test func savingARuleAgainChangesItInPlace() async throws {
        let database = try makeLibrary()
        var first = ReplacementRule(pattern: "a", replacement: "1")
        let second = ReplacementRule(pattern: "b", replacement: "2")
        try await database.replacementRules.save(first)
        try await database.replacementRules.save(second)
        first.replacement = "one"
        first.scope = .displayAndTTS
        first.bookID = "book-2"
        try await database.replacementRules.save(first)
        #expect(try await database.replacementRules.all() == [first, second])
    }

    /// Decision 121: the named rules change places among themselves; a rule not named keeps
    /// its place.
    @Test func rulesCanBeReorderedAndRemoved() async throws {
        let database = try makeLibrary()
        let rules = ["a", "b", "c"].map { ReplacementRule(pattern: $0, replacement: "x") }
        for rule in rules {
            try await database.replacementRules.save(rule)
        }
        try await database.replacementRules.reorder([rules[2].id, UUID(), rules[0].id])
        #expect(try await database.replacementRules.all().map(\.pattern) == ["c", "b", "a"])
        try await database.replacementRules.reorder([rules[1].id, rules[2].id, rules[0].id, rules[1].id])
        #expect(try await database.replacementRules.all().map(\.pattern) == ["b", "c", "a"])
        try await database.replacementRules.remove(id: rules[0].id)
        try await database.replacementRules.remove(id: UUID())
        #expect(try await database.replacementRules.all().map(\.pattern) == ["b", "c"])
        // A new rule goes last, also after a reorder.
        try await database.replacementRules.save(ReplacementRule(pattern: "d", replacement: "x"))
        #expect(try await database.replacementRules.all().map(\.pattern) == ["b", "c", "d"])
        // One rule, or none that exists, has no one to change places with.
        try await database.replacementRules.reorder([rules[2].id])
        try await database.replacementRules.reorder([UUID()])
        try await database.replacementRules.reorder([])
        #expect(try await database.replacementRules.all().map(\.pattern) == ["b", "c", "d"])
    }

    /// Decision 121: a book's rules are arranged in the places they hold; the rules for
    /// every book and another book's rules stay where they are, before and between them.
    @Test func reorderInBookPermutesOnlyItsSlots() async throws {
        let database = try makeLibrary()
        let rules = [
            ReplacementRule(pattern: "g1", replacement: "x"),
            ReplacementRule(pattern: "one-a", replacement: "x", bookID: "book-1"),
            ReplacementRule(pattern: "two-a", replacement: "x", bookID: "book-2"),
            ReplacementRule(pattern: "one-b", replacement: "x", scope: .displayAndTTS, bookID: "book-1"),
            ReplacementRule(pattern: "g2", replacement: "x"),
            ReplacementRule(pattern: "one-c", replacement: "x", bookID: "book-1"),
        ]
        for rule in rules {
            try await database.replacementRules.save(rule)
        }
        try await database.replacementRules.reorder([rules[5].id, rules[1].id, rules[3].id])
        #expect(try await database.replacementRules.all().map(\.pattern) == ["g1", "one-c", "two-a", "one-a", "g2", "one-b"])
        #expect(
            try await database.replacementRules.rules(forBook: "book-2").map(\.pattern) == ["g1", "two-a", "g2"])
        // A part of the book's rules (one section of its page): only those change places.
        try await database.replacementRules.reorder([rules[1].id, rules[5].id])
        #expect(try await database.replacementRules.all().map(\.pattern) == ["g1", "one-a", "two-a", "one-c", "g2", "one-b"])
        // The rule itself is as it was saved.
        #expect(try await database.replacementRules.all()[5] == rules[3])
    }

    /// Rows that share a `sortOrder` (written by hand, or by an older build) each hold a
    /// place of their own once the rules are arranged.
    @Test func reorderGivesRowsThatShareAPlaceOneEach() async throws {
        let database = try makeLibrary()
        let rules = ["a", "b", "c"].map { ReplacementRule(pattern: $0, replacement: "x") }
        for rule in rules {
            try await database.replacementRules.save(rule)
        }
        try database.execute("UPDATE replacementRule SET sortOrder = 7")
        #expect(try await database.replacementRules.all().map(\.pattern) == ["a", "b", "c"])
        try await database.replacementRules.reorder([rules[1].id, rules[0].id])
        #expect(try await database.replacementRules.all().map(\.pattern) == ["b", "a", "c"])
    }

    /// Decision 121: a book's Replacements page follows its own rules only.
    @Test func observeOwnedByIgnoresOtherBooks() async throws {
        let database = try makeLibrary()
        var own = database.replacementRules.observe(ownedBy: "book-1").makeAsyncIterator()
        #expect(await own.next() == [])
        let first = ReplacementRule(pattern: "a", replacement: "x", bookID: "book-1")
        let second = ReplacementRule(pattern: "b", replacement: "", scope: .displayAndTTS, bookID: "book-1")
        try await database.replacementRules.save(first)
        #expect(await own.next() == [first])
        // A rule for every book and another book's rule are not the book's own.
        try await database.replacementRules.save(ReplacementRule(pattern: "g", replacement: "x"))
        try await database.replacementRules.save(ReplacementRule(pattern: "o", replacement: "x", bookID: "book-2"))
        try await database.replacementRules.save(second)
        #expect(await own.next() == [first, second])
        try await database.replacementRules.reorder([second.id, first.id])
        #expect(await own.next() == [second, first])
        try await database.replacementRules.remove(id: first.id)
        #expect(await own.next() == [second])
    }

    @Test func aBookGetsTheGlobalRulesAndItsOwn() async throws {
        let database = try makeLibrary()
        let global = ReplacementRule(pattern: "g", replacement: "x")
        let forOne = ReplacementRule(pattern: "one", replacement: "x", bookID: "book-1")
        let forTwo = ReplacementRule(pattern: "two", replacement: "x", bookID: "book-2")
        let lateGlobal = ReplacementRule(pattern: "g2", replacement: "x")
        for rule in [forOne, global, forTwo, lateGlobal] {
            try await database.replacementRules.save(rule)
        }
        #expect(try await database.replacementRules.rules(forBook: "book-1") == [forOne, global, lateGlobal])
        #expect(try await database.replacementRules.rules(forBook: "book-2") == [global, forTwo, lateGlobal])
        #expect(try await database.replacementRules.rules(forBook: "book-3") == [global, lateGlobal])
    }

    @Test func aRuleForABookWithoutARowIsRefused() async throws {
        let database = try makeLibrary()
        await #expect(throws: StorageError.unknownBook) {
            try await database.replacementRules.save(ReplacementRule(pattern: "a", replacement: "b", bookID: "nope"))
        }
        #expect(try await database.replacementRules.all().isEmpty)
    }
}

// The offline job cases moved to `DownloadRepositoryTests`: schema v4 replaced the
// `offlineJob` table, which nothing wrote, with `download` and `downloadVoice`.

@Suite struct SettingsTests {
    static let flag = SettingKey("test.flag", default: false)
    static let size = SettingKey("test.size", default: 300)
    static let name = SettingKey<String?>("test.name", default: "preset")

    @Test func aSettingIsItsDefaultUntilItIsSet() async throws {
        let (database, _) = try makeDatabase()
        #expect(try await database.settings.value(for: Self.flag) == false)
        #expect(try await database.settings.value(for: Self.size) == 300)
        #expect(try await database.settings.value(for: Self.name) == "preset")

        try await database.settings.set(true, for: Self.flag)
        try await database.settings.set(700, for: Self.size)
        try await database.settings.set(650, for: Self.size)
        #expect(try await database.settings.value(for: Self.flag) == true)
        #expect(try await database.settings.value(for: Self.size) == 650)
        #expect(try database.rowCount("settings") == 2)

        try await database.settings.reset(Self.size)
        #expect(try await database.settings.value(for: Self.size) == 300)
    }

    @Test func nilIsAValueAndNotTheDefault() async throws {
        let (database, _) = try makeDatabase()
        try await database.settings.set(nil, for: Self.name)
        #expect(try await database.settings.value(for: Self.name) == nil)
        try await database.settings.set("mine", for: Self.name)
        #expect(try await database.settings.value(for: Self.name) == "mine")
    }

    @Test func aStoredValueOfAnotherTypeGivesTheDefault() async throws {
        let (database, _) = try makeDatabase()
        try await database.settings.set("three hundred", for: SettingKey("test.size", default: ""))
        #expect(try await database.settings.value(for: Self.size) == 300)
    }

    @Test func aValueThatCannotBeWrittenIsRefused() async throws {
        let (database, _) = try makeDatabase()
        let ratio = SettingKey("test.ratio", default: 1.0)
        await #expect(throws: StorageError.invalidValue) {
            try await database.settings.set(.nan, for: ratio)
        }
        #expect(try await database.settings.value(for: ratio) == 1.0)
    }

    /// The defaults are the ones the package and the plan already define.
    @Test func theListeningSettingsStartAtThePackagesDefaults() async throws {
        let (database, _) = try makeDatabase()
        #expect(try await database.settings.value(for: ListeningSettings.buffer) == BufferSettings())
        #expect(try await database.settings.value(for: ListeningSettings.localVoiceGrace) == .seconds4)
        #expect(try await database.settings.value(for: ListeningSettings.playStartGrace) == .seconds10)
        #expect(try await database.settings.value(for: ListeningSettings.playbackRate) == PlaybackRate.normal)
        #expect(try await database.settings.value(for: ListeningSettings.localVoiceID) == nil)
        #expect(try await database.settings.value(for: ListeningSettings.downloadsOnWiFiOnly) == false)
        #expect(try await database.settings.value(for: ListeningSettings.speaksChapterTitles) == true)
        // decision 123: front matter is read aloud unless Skip Front Matter is turned on.
        #expect(try await database.settings.value(for: ListeningSettings.skipsFrontMatter) == false)
        // PLAN 6.6: the reminder "is off by default".
        #expect(try await database.settings.value(for: ListeningSettings.usageReminderPercent) == nil)
        // requests-6 decision 51: Play First is Current, Short-term Buffer, Downloads;
        // design-3 §5.7: download notifications are on. Decision 49: the on-device voice's
        // own speed is 1×.
        #expect(try await database.settings.value(for: ListeningSettings.playFirst) == .current)
        #expect(try await database.settings.value(for: ListeningSettings.playFirstOrder) == .default)
        #expect(PlayFirstOrder.default.sources == [.current, .buffer, .downloads])
        #expect(try await database.settings.value(for: ListeningSettings.onDeviceSpeed) == PlaybackRate.normal)
        #expect(try await database.settings.value(for: ListeningSettings.downloadNotifications) == true)
        // requests-10 decision 66: the player's Go Back / Go Forward pair is drawn as arrows.
        #expect(try await database.settings.value(for: ListeningSettings.stepButtonStyle) == .arrows)
        // Decision 75: the players and Now Playing show the sentence as a lyric.
        #expect(try await database.settings.value(for: ListeningSettings.showsSentenceLyrics) == true)
    }

    /// Button Style (requests-10 decision 66) is stored by the choice's raw value under
    /// `player.stepButtonStyle`; one this version does not know reads as the default.
    @Test func stepButtonStyleRoundTripsAndAnUnknownValueIsTheDefault() async throws {
        let (database, _) = try makeDatabase()
        try await database.settings.set(.circularArrows, for: ListeningSettings.stepButtonStyle)
        #expect(try await database.settings.value(for: ListeningSettings.stepButtonStyle) == .circularArrows)
        #expect(try database.strings("SELECT value FROM settings WHERE key = 'player.stepButtonStyle'") == [#""circularArrows""#])
        try await database.settings.set(.arrows, for: ListeningSettings.stepButtonStyle)
        #expect(try await database.settings.value(for: ListeningSettings.stepButtonStyle) == .arrows)
        for text in [#""circles""#, #""Arrows""#, "1", "true", #"["arrows"]"#, "circularArrows"] {
            try database.execute("UPDATE settings SET value = '\(text)' WHERE key = 'player.stepButtonStyle'")
            #expect(try await database.settings.value(for: ListeningSettings.stepButtonStyle) == .arrows, "\(text)")
        }
    }

    /// Play First is stored by the choice's raw value; one this version does not know (an
    /// earlier design's ordered list among them) reads as the default.
    @Test func playFirstRoundTripsAndAnUnknownValueIsTheDefault() async throws {
        let (database, _) = try makeDatabase()
        try await database.settings.set(.downloads, for: ListeningSettings.playFirst)
        #expect(try await database.settings.value(for: ListeningSettings.playFirst) == .downloads)
        #expect(try database.strings("SELECT value FROM settings WHERE key = 'listening.playFirst'") == [#""downloads""#])
        for text in [#""online""#, #"["online","buffer","downloads"]"#, #"["downloads","downloads"]"#, "3", "current"] {
            try database.execute("UPDATE settings SET value = '\(text)' WHERE key = 'listening.playFirst'")
            #expect(try await database.settings.value(for: ListeningSettings.playFirst) == .current, "\(text)")
        }
        try await database.settings.set(false, for: ListeningSettings.downloadNotifications)
        #expect(try await database.settings.value(for: ListeningSettings.downloadNotifications) == false)
        #expect(try database.strings("SELECT key FROM settings ORDER BY key") == ["downloads.notifications", "listening.playFirst"])
    }

    /// requests-6 decision 51: the order is stored as an array of raw values, each read by
    /// itself: an unknown one or a duplicate is dropped, a missing one appended in the
    /// default order; a row that is no array reads as the default.
    @Test func playFirstOrderRoundTripsAndReadsLeniently() async throws {
        let (database, _) = try makeDatabase()
        let order = PlayFirstOrder([.downloads, .current, .buffer])
        try await database.settings.set(order, for: ListeningSettings.playFirstOrder)
        #expect(try await database.settings.value(for: ListeningSettings.playFirstOrder) == order)
        #expect(try database.strings("SELECT value FROM settings WHERE key = 'listening.playFirstOrder'")
            == [#"["downloads","current","buffer"]"#])
        let cases: [(String, [PlaybackSource])] = [
            (#"["buffer","online","current","downloads"]"#, [.buffer, .current, .downloads]),
            (#"["downloads","downloads","buffer"]"#, [.downloads, .buffer, .current]),
            (#"["buffer"]"#, [.buffer, .current, .downloads]),
            (#"[3,"downloads",null]"#, [.downloads, .current, .buffer]),
            (#"[{"source":"current"},["buffer"],true,"buffer"]"#, [.buffer, .current, .downloads]),
            (#"[]"#, [.current, .buffer, .downloads]),
            (#""downloads""#, [.current, .buffer, .downloads]),
            ("3", [.current, .buffer, .downloads]),
        ]
        for (text, expected) in cases {
            try database.execute("UPDATE settings SET value = '\(text)' WHERE key = 'listening.playFirstOrder'")
            #expect(try await database.settings.value(for: ListeningSettings.playFirstOrder).sources == expected, "\(text)")
        }
    }

    /// The order's pure parts: normalization, ranks, moves.
    @Test func playFirstOrderNormalizesAndMoves() {
        #expect(PlayFirstOrder([.buffer, .buffer]).sources == [.buffer, .current, .downloads])
        #expect(PlayFirstOrder(legacy: .downloads).sources == [.downloads, .current, .buffer])
        #expect(PlayFirstOrder(legacy: .current) == .default)
        let order = PlayFirstOrder([.buffer, .current, .downloads])
        #expect(order.ranks(.buffer, above: .current) && !order.ranks(.downloads, above: .current))
        #expect(order.above(.current) == [.buffer] && order.below(.current) == [.downloads])
        #expect(!order.playsDownloadsFirst && PlayFirstOrder([.downloads, .buffer, .current]).playsDownloadsFirst)
        // `onMove`'s offsets: Downloads to the top, then Current to the end.
        let moved = PlayFirstOrder.default.moved(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(moved.sources == [.downloads, .current, .buffer])
        #expect(moved.moved(fromOffsets: IndexSet(integer: 1), toOffset: 3).sources == [.downloads, .buffer, .current])
        #expect(PlayFirstOrder.default.moving(.current, up: true) == .default)
        #expect(PlayFirstOrder.default.moving(.current, up: false).sources == [.buffer, .current, .downloads])
        #expect(PlayFirstOrder.default.moving(.downloads, up: false) == .default)
    }

    @Test func theListeningSettingsRoundTrip() async throws {
        let (database, _) = try makeDatabase()
        let buffer = BufferSettings(aheadMinutes: 30, behind: .keepAll, sizeCapBytes: 2_000_000_000, resumeReserveSeconds: 240)
        try await database.settings.set(buffer, for: ListeningSettings.buffer)
        try await database.settings.set(.never, for: ListeningSettings.localVoiceGrace)
        try await database.settings.set(1.75, for: ListeningSettings.playbackRate)
        try await database.settings.set("com.apple.voice.compact.zh-CN.Tingting", for: ListeningSettings.localVoiceID)

        #expect(try await database.settings.value(for: ListeningSettings.buffer) == buffer)
        // "Never use the on-device voice" is stored, and is not the default of 4 s.
        #expect(try await database.settings.value(for: ListeningSettings.localVoiceGrace) == .never)
        #expect(try await database.settings.value(for: ListeningSettings.playbackRate) == 1.75)
        #expect(try await database.settings.value(for: ListeningSettings.localVoiceID)
            == "com.apple.voice.compact.zh-CN.Tingting")
        for grace in LocalVoiceGrace.allCases {
            try await database.settings.set(grace, for: ListeningSettings.localVoiceGrace)
            #expect(try await database.settings.value(for: ListeningSettings.localVoiceGrace) == grace)
        }
        // The row holds the choice's raw value.
        try await database.settings.set(.minutes3, for: ListeningSettings.localVoiceGrace)
        #expect(try database.strings("SELECT value FROM settings WHERE key = 'listening.localVoiceGrace'") == [#""minutes3""#])
        // When You Play or Jump (decision 84) is a row of its own: setting it leaves the buffer's alone.
        for grace in LocalVoiceGrace.allCases {
            try await database.settings.set(grace, for: ListeningSettings.playStartGrace)
            #expect(try await database.settings.value(for: ListeningSettings.playStartGrace) == grace)
        }
        try await database.settings.set(.seconds30, for: ListeningSettings.playStartGrace)
        #expect(try database.strings("SELECT value FROM settings WHERE key = 'listening.playStartGrace'") == [#""seconds30""#])
        #expect(try await database.settings.value(for: ListeningSettings.localVoiceGrace) == .minutes3)

        try await database.settings.set(false, for: ListeningSettings.skipsFrontMatter)
        try await database.settings.set(80, for: ListeningSettings.usageReminderPercent)
        #expect(try await database.settings.value(for: ListeningSettings.skipsFrontMatter) == false)
        #expect(try await database.settings.value(for: ListeningSettings.usageReminderPercent) == 80)
    }

    // MARK: - The buffer settings: a stored form of Storage's own

    static let bufferRow = "SELECT value FROM settings WHERE key = 'listening.buffer'"

    /// The row's text is what another version of the app will have to read: it changes
    /// only together with a way to read the old one.
    @Test func theStoredShapeOfTheBufferSettingsIsFrozen() async throws {
        let (database, _) = try makeDatabase()
        try await database.settings.set(BufferSettings(), for: ListeningSettings.buffer)
        #expect(try database.strings(Self.bufferRow) == [
            #"{"aheadMinutes":10,"behind":"audioMinutes","behindMinutes":15,"resumeReserveSeconds":180,"sizeCapBytes":500000000}"#,
        ])
        let unlimited = BufferSettings(sizeCapBytes: BufferSettings.unlimitedStorage)
        try await database.settings.set(unlimited, for: ListeningSettings.buffer)
        #expect(try await database.settings.value(for: ListeningSettings.buffer) == unlimited)
        let mine = BufferSettings(aheadMinutes: 30, behind: .keepAll, sizeCapBytes: 5_000_000_000, resumeReserveSeconds: 240.5)
        try await database.settings.set(mine, for: ListeningSettings.buffer)
        #expect(try database.strings(Self.bufferRow) == [
            #"{"aheadMinutes":30,"behind":"keepAll","resumeReserveSeconds":240.5,"sizeCapBytes":5000000000}"#,
        ])
        try await database.settings.set(BufferSettings(behind: .chapter), for: ListeningSettings.buffer)
        #expect(try database.strings(Self.bufferRow) == [
            #"{"aheadMinutes":10,"behind":"chapter","resumeReserveSeconds":180,"sizeCapBytes":500000000}"#,
        ])
    }

    @Test(arguments: [
        BufferSettings.Behind.audioMinutes(0), .audioMinutes(30), .chapter, .keepAll,
    ])
    func everyBehindRuleRoundTrips(_ behind: BufferSettings.Behind) async throws {
        let (database, _) = try makeDatabase()
        let mine = BufferSettings(aheadMinutes: 60, behind: behind, sizeCapBytes: 1, resumeReserveSeconds: 0)
        try await database.settings.set(mine, for: ListeningSettings.buffer)
        #expect(try await database.settings.value(for: ListeningSettings.buffer) == mine)
    }

    struct ForeignRow: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var text: String
        var expected: BufferSettings
    }

    /// Rows this version did not write. Each member is read by itself: what is missing or
    /// unreadable is that member's default and takes nothing else with it. The size cap
    /// is the one that matters most, because retention deletes audio down to it.
    static let foreignRows: [ForeignRow] = [
        ForeignRow(
            testDescription: "a member this version does not know",
            text: #"{"aheadMinutes":30,"behind":"keepAll","sizeCapBytes":5000000000,"resumeReserveSeconds":240,"cellularCapBytes":1}"#,
            expected: BufferSettings(aheadMinutes: 30, behind: .keepAll, sizeCapBytes: 5_000_000_000, resumeReserveSeconds: 240)),
        ForeignRow(
            testDescription: "only the size cap",
            text: #"{"sizeCapBytes":5000000000}"#,
            expected: BufferSettings(sizeCapBytes: 5_000_000_000)),
        ForeignRow(
            testDescription: "a behind rule this version does not know",
            text: #"{"aheadMinutes":30,"behind":"wholeBook","behindMinutes":5,"sizeCapBytes":5000000000}"#,
            expected: BufferSettings(aheadMinutes: 30, sizeCapBytes: 5_000_000_000)),
        ForeignRow(
            testDescription: "minutes without their number",
            text: #"{"behind":"audioMinutes","sizeCapBytes":5000000000}"#,
            expected: BufferSettings(sizeCapBytes: 5_000_000_000)),
        ForeignRow(
            testDescription: "members of another type",
            text: #"{"aheadMinutes":"thirty","behind":7,"sizeCapBytes":5000000000,"resumeReserveSeconds":true}"#,
            expected: BufferSettings(sizeCapBytes: 5_000_000_000)),
        ForeignRow(
            testDescription: "the synthesized coding of BufferSettings",
            text: #"{"aheadMinutes":30,"behind":{"keepAll":{}},"resumeReserveSeconds":240,"sizeCapBytes":5000000000}"#,
            expected: BufferSettings(aheadMinutes: 30, sizeCapBytes: 5_000_000_000, resumeReserveSeconds: 240)),
        ForeignRow(testDescription: "an empty object", text: "{}", expected: BufferSettings()),
        ForeignRow(testDescription: "not an object", text: "[1,2]", expected: BufferSettings()),
        ForeignRow(testDescription: "not JSON", text: "5 GB", expected: BufferSettings()),
    ]

    @Test(arguments: foreignRows)
    func aBufferRowOfAnotherVersionIsReadMemberByMember(_ row: ForeignRow) async throws {
        let (database, _) = try makeDatabase()
        try database.execute("INSERT INTO settings (key, value) VALUES ('listening.buffer', '\(row.text)')")
        #expect(try database.strings(Self.bufferRow) == [row.text])
        #expect(try await database.settings.value(for: ListeningSettings.buffer) == row.expected)
    }
}
