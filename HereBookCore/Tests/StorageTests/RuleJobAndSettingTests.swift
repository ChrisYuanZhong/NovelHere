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

    @Test func rulesCanBeReorderedAndRemoved() async throws {
        let database = try makeLibrary()
        let rules = ["a", "b", "c"].map { ReplacementRule(pattern: $0, replacement: "x") }
        for rule in rules {
            try await database.replacementRules.save(rule)
        }
        try await database.replacementRules.reorder([rules[2].id, UUID(), rules[0].id])
        #expect(try await database.replacementRules.all().map(\.pattern) == ["c", "a", "b"])
        try await database.replacementRules.remove(id: rules[0].id)
        try await database.replacementRules.remove(id: UUID())
        #expect(try await database.replacementRules.all().map(\.pattern) == ["c", "b"])
        // A new rule goes last, also after a reorder.
        try await database.replacementRules.save(ReplacementRule(pattern: "d", replacement: "x"))
        #expect(try await database.replacementRules.all().map(\.pattern) == ["c", "b", "d"])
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

@Suite struct OfflineJobTests {
    private func makeLibrary() throws -> (database: StorageDatabase, dates: ManualDateSource) {
        let (database, dates) = try makeDatabase()
        for id in ["book-1", "book-2"] {
            let sample = Sample.book(id: id)
            try database.books.insert(sample.book, chapters: sample.chapters)
        }
        return (database, dates)
    }

    @Test func aNewJobIsWaitingAndStamped() async throws {
        let (database, _) = try makeLibrary()
        let job = try await database.offlineJobs.create(bookID: "book-1", chapters: 1..<3, totalCharacters: 4_200)
        #expect(job.state == .waiting)
        #expect(job.chapters == 1..<3)
        #expect(job.totalCharacters == 4_200)
        #expect(job.completedCharacters == 0)
        #expect(job.createdAt == Sample.now)
        #expect(job.updatedAt == Sample.now)
        #expect(try await database.offlineJobs.jobs() == [job])
    }

    @Test func aCheckpointIsWrittenAndStamped() async throws {
        let (database, dates) = try makeLibrary()
        var job = try await database.offlineJobs.create(bookID: "book-1", chapters: 0..<3, totalCharacters: 900)
        dates.advance(by: 45)
        job.state = .running
        job.completedCharacters = 300
        job.chapters = 0..<2
        job.totalCharacters = 600
        let written = try await database.offlineJobs.update(job)
        job.updatedAt = Sample.now.addingTimeInterval(45)
        #expect(written == job)
        #expect(try await database.offlineJobs.jobs(bookID: "book-1") == [job])
    }

    @Test(arguments: OfflineJob.State.allCases)
    func everyStateCanBeStored(_ state: OfflineJob.State) async throws {
        let (database, _) = try makeLibrary()
        var job = try await database.offlineJobs.create(bookID: "book-1", chapters: 0..<1, totalCharacters: 1)
        job.state = state
        #expect(try await database.offlineJobs.update(job).state == state)
    }

    @Test func jobsAreListedOldestFirstForOneBookOrAll() async throws {
        let (database, dates) = try makeLibrary()
        let first = try await database.offlineJobs.create(bookID: "book-2", chapters: 0..<1, totalCharacters: 10)
        dates.advance(by: 1)
        let second = try await database.offlineJobs.create(bookID: "book-1", chapters: 0..<3, totalCharacters: 30)
        dates.advance(by: 1)
        let third = try await database.offlineJobs.create(bookID: "book-2", chapters: 1..<3, totalCharacters: 20)
        #expect(try await database.offlineJobs.jobs() == [first, second, third])
        #expect(try await database.offlineJobs.jobs(bookID: "book-2") == [first, third])

        try await database.offlineJobs.remove(id: first.id)
        try await database.offlineJobs.remove(id: UUID())
        #expect(try await database.offlineJobs.jobs() == [second, third])
    }

    @Test func aJobThatIsGoneOrHasNoBookIsRefused() async throws {
        let (database, _) = try makeLibrary()
        await #expect(throws: StorageError.unknownBook) {
            _ = try await database.offlineJobs.create(bookID: "nope", chapters: 0..<1, totalCharacters: 1)
        }
        let job = try await database.offlineJobs.create(bookID: "book-1", chapters: 0..<1, totalCharacters: 1)
        try await database.offlineJobs.remove(id: job.id)
        await #expect(throws: StorageError.notFound) {
            try await database.offlineJobs.update(job)
        }
        #expect(try await database.offlineJobs.jobs().isEmpty)
    }
}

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
        #expect(try await database.settings.value(for: ListeningSettings.playbackRate) == PlaybackRate.normal)
        #expect(try await database.settings.value(for: ListeningSettings.localVoiceID) == nil)
        #expect(try await database.settings.value(for: ListeningSettings.downloadsOnWiFiOnly) == true)
        #expect(try await database.settings.value(for: ListeningSettings.speaksChapterTitles) == true)
        // PLAN 6.11: front matter "is skipped when listening from the start".
        #expect(try await database.settings.value(for: ListeningSettings.skipsFrontMatter) == true)
        // PLAN 6.6: the reminder "is off by default".
        #expect(try await database.settings.value(for: ListeningSettings.usageReminderPercent) == nil)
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
