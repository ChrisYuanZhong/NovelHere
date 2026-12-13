import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Storage
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import Listening

/// The Download sheet's plan (design-3 §3.3-3.5, §9): the start choice, the voice by the
/// gate's rule skipping quota states, Fixed Speed at 1x, failover with no warning, and the
/// exact path ending at a sentence end; and the record's note by Play First.
@MainActor @Suite struct DownloadPlannerTests {
    static let early = Date(timeIntervalSince1970: 1_800_000_000)
    static let late = early.addingTimeInterval(60)

    static func placed(_ kind: DownloadPlan.Start.Kind, _ offset: Int, _ date: Date?) -> DownloadPlanner.Placed {
        DownloadPlanner.Placed(kind: kind, position: TextPosition(chapterIndex: 2, utf16Offset: offset), updatedAt: date)
    }

    static let beginning = DownloadPlanner.Placed(kind: .beginning, position: TextPosition(chapterIndex: 1), updatedAt: nil)

    static func candidate(
        _ id: String, voice: String = "zh-CN-XiaoxiaoNeural", key: String = "key-a", tier: ConfigTier = .f0,
        state: LinkState? = .healthy, usable: Bool = true
    ) -> DownloadPlanner.VoiceCandidate {
        DownloadPlanner.VoiceCandidate(
            configID: id, displayName: id.capitalized, voice: .azure(AzureVoiceConfig(region: "westus", voice: voice)),
            keyFingerprint: key, tier: tier, monthlyAllowance: 500_000, requestSize: 1_000, state: state, isUsable: usable)
    }

    // MARK: - Where it starts (design-3 §3.3)

    @Test func withNoPositionTheDownloadStartsAtTheBeginning() {
        let choice = DownloadPlanner.starts(listening: nil, reading: nil, beginning: Self.beginning)
        #expect(choice.starts == [Self.beginning])
        #expect(choice.defaultKind == .beginning)
    }

    /// Decision 68: a book with a listening position opens and plays there, so the
    /// listening position is the default whenever the book has one; the reading position
    /// stays in the menu.
    @Test func oneTheOtherOrBothPositionsAndTheListeningOneIsTheDefault() {
        let listening = Self.placed(.listening, 10, Self.early)
        let reading = Self.placed(.reading, 500, Self.late)
        #expect(DownloadPlanner.starts(listening: listening, reading: nil, beginning: Self.beginning).starts == [listening])
        #expect(DownloadPlanner.starts(listening: nil, reading: reading, beginning: Self.beginning).defaultKind == .reading)
        // Both, on different sentences: a menu, the listening one chosen however newer the
        // reading one is.
        let both = DownloadPlanner.starts(listening: listening, reading: reading, beginning: Self.beginning)
        #expect(both.starts == [listening, reading])
        #expect(both.defaultKind == .listening)
        let readEarlier = Self.placed(.reading, 500, Self.early.addingTimeInterval(-60))
        #expect(DownloadPlanner.starts(listening: listening, reading: readEarlier, beginning: Self.beginning).defaultKind
            == .listening)
    }

    @Test func bothOnTheSameSentenceIsOneStartNamedByTheListeningOne() {
        let listening = Self.placed(.listening, 10, Self.early)
        let reading = Self.placed(.reading, 10, Self.late)
        let choice = DownloadPlanner.starts(listening: listening, reading: reading, beginning: Self.beginning)
        #expect(choice.starts == [listening])
        #expect(choice.defaultKind == .listening)
    }

    // MARK: - The voice (design-3 §3.4)

    @Test func theVoiceIsTheActiveOneUnlessItIsOut() {
        let configs = [Self.candidate("a"), Self.candidate("b", key: "key-b")]
        #expect(DownloadPlanner.chooseVoice(configs, activeConfigID: "b")?.candidate.configID == "b")
        #expect(DownloadPlanner.chooseVoice(configs, activeConfigID: nil)?.candidate.configID == "a")
    }

    @Test func quotaKeyAndConfigStatesAreSkipped() {
        for state in [LinkState.quotaSuspected, .quotaExhausted, .authFailed, .configError] {
            let configs = [Self.candidate("a", state: state), Self.candidate("b", key: "key-b", state: .healthy)]
            let chosen = DownloadPlanner.chooseVoice(configs, activeConfigID: "a")
            #expect(chosen?.candidate.configID == "b", "\(state)")
            #expect(chosen?.mayBeOut == false)
        }
        // Not usable (off, no key): never chosen.
        let off = [Self.candidate("a", usable: false), Self.candidate("b", key: "key-b")]
        #expect(DownloadPlanner.chooseVoice(off, activeConfigID: "a")?.candidate.configID == "b")
        #expect(DownloadPlanner.chooseVoice([Self.candidate("a", usable: false)], activeConfigID: "a") == nil)
    }

    @Test func everyVoiceOutTakesTheFirstUsableWithTheWarning() {
        let configs = [
            Self.candidate("a", usable: false), Self.candidate("b", state: .quotaSuspected),
            Self.candidate("c", key: "key-c", state: .quotaExhausted),
        ]
        let chosen = DownloadPlanner.chooseVoice(configs, activeConfigID: "c")
        #expect(chosen?.candidate.configID == "b")
        #expect(chosen?.mayBeOut == true)
    }

    @Test func aFixedSpeedVoiceIsMadeAndEstimatedAtOneX() {
        let dragon = AzureVoiceConfig(region: "westus", voice: "zh-CN-Xiaoxiao:DragonHDLatestNeural")
        let voice = DownloadPlanner.frozenVoice(configID: "d", displayName: "Dragon", voice: .azure(dragon), speedSetting: 1.5)
        #expect(voice.isFixedSpeed)
        #expect(voice.synthesis.serverRate == nil)
        #expect(voice.fingerprint.serverRate == nil)
        #expect(DownloadPace.speed(setting: 1.5, isFixedSpeed: voice.isFixedSpeed, range: voice.synthesis.speedRange) == 1)
        // Any other voice at the setting on the 0.05 grid, with its prosody rate.
        let neural = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural", serverRate: "0.80")
        let frozen = DownloadPlanner.frozenVoice(configID: "x", displayName: "Xiaoxiao", voice: .azure(neural), speedSetting: 1.333)
        #expect(!frozen.isFixedSpeed)
        #expect(frozen.synthesis.serverRate == "1.35")
        #expect(frozen.fingerprint == neural.atSpeed(1.35).fingerprint)
        #expect(DownloadPlanner.frozenVoice(configID: "x", displayName: "X", voice: .azure(neural), speedSetting: 1).synthesis.serverRate
            == nil)
    }

    /// A download is made within its voice's range: an OpenAI-compatible voice up to 4x,
    /// an Azure voice up to 2x (its prosody rate).
    @Test func eachVoiceIsFrozenWithinItsRange() {
        let server = CloudVoiceConfig.openAICompatible(Self.server)
        let fast = DownloadPlanner.frozenVoice(configID: "o", displayName: "Alloy", voice: server, speedSetting: 3)
        #expect(!fast.isFixedSpeed)
        #expect(fast.synthesis.serverRate == "3.00")
        #expect(fast.fingerprint.serverRate == "3.00")
        #expect(DownloadPlanner.frozenVoice(configID: "o", displayName: "Alloy", voice: server, speedSetting: 9)
            .fingerprint.serverRate == "4.00")
        #expect(DownloadPlanner.frozenVoice(configID: "o", displayName: "Alloy", voice: server, speedSetting: 0.1)
            .fingerprint.serverRate == "0.25")
        let azure = CloudVoiceConfig.azure(AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural"))
        #expect(DownloadPlanner.frozenVoice(configID: "a", displayName: "A", voice: azure, speedSetting: 3)
            .fingerprint.serverRate == "2.00")
    }

    // MARK: - Failover (design-3 §3.4, §6.5)

    static let server = OpenAICompatibleVoiceConfig(baseURL: "http://tts.example:8000/v1", model: "tts-1", voice: "alloy")

    /// An OpenAI-compatible config as a candidate: its server takes a key or not.
    static func serverCandidate(
        _ id: String, usesKey: Bool = true, key: String = "key-o", tier: ConfigTier = .f0
    ) -> DownloadPlanner.VoiceCandidate {
        var server = Self.server
        server.usesKey = usesKey
        return DownloadPlanner.VoiceCandidate(
            configID: id, displayName: id.capitalized, voice: .openAICompatible(server), keyFingerprint: key, tier: tier,
            monthlyAllowance: 500_000, requestSize: 500, state: .healthy, isUsable: true)
    }

    /// A download at 3x moves only to a voice that makes 3x: an OpenAI-compatible one,
    /// not an Azure one (0.5x-2x).
    @Test func aFailoverPastTwoXGoesOnlyToAVoiceThatMakesIt() {
        let configs = [
            Self.serverCandidate("start", key: "key-start"), Self.candidate("azure", key: "key-b"),
            Self.serverCandidate("other", key: "key-other"),
        ]
        let failover = DownloadPlanner.failoverCandidates(
            configs, jobSpeed: 3, failedConfigIDs: ["start"], tried: ["start"], bookLanguage: "zh-Hans")
        #expect(failover.map(\.configID) == ["other"])
        #expect(failover.first?.speedRange == 0.25...4)
        #expect(DownloadPlanner.failoverCandidates(
            configs, jobSpeed: 2, failedConfigIDs: ["start"], tried: ["start"], bookLanguage: "zh-Hans").map(\.configID)
            == ["azure", "other"])
    }

    /// A voice with no monthly allowance (Standard S0, or the allowance off) takes over
    /// like any other, and the sheet says nothing about billing (owner, 2026-12-07).
    @Test func aVoiceWithNoAllowanceTakesOverWithoutAWarning() {
        let configs = [
            Self.candidate("start"), Self.candidate("same-key"), Self.candidate("dragon", voice: "zh-CN-X:DragonHDLatestNeural", key: "key-d"),
            Self.candidate("english", voice: "en-US-AvaNeural", key: "key-e"),
            Self.candidate("paid", voice: "zh-CN-YunxiNeural", key: "key-s0", tier: .s0),
            Self.serverCandidate("keyless", usesKey: false, key: "key-keyless", tier: .s0),
        ]
        let failover = DownloadPlanner.failoverCandidates(
            configs, jobSpeed: 1.25, failedConfigIDs: ["start"], tried: ["start"], bookLanguage: "zh-Hans")
        // Not the starting key, not a Fixed Speed voice at 1.25x, not another language.
        #expect(failover.map(\.configID) == ["paid", "keyless"])
        let plan = Self.plan(failover: failover)
        let estimate = DownloadEstimate(DownloadEstimate.Inputs(
            requestedSeconds: 3600, restOfBookCharacters: 100_000, holeCharacters: 18_000, pace: plan.pace,
            countedRatio: 2, requestSize: 1_000, canFailOver: true))
        #expect(estimate.warnings.isEmpty)
    }

    @Test func theBackgroundLinesFollowTheAvailability() {
        #expect(BackgroundAvailability().downloadLines.isEmpty)
        #expect(BackgroundAvailability(refresh: .denied, isLowPowerModeEnabled: true, isTaskUnavailable: true).downloadLines
            == [.refreshOff, .lowPowerMode])
        #expect(BackgroundAvailability(isLowDataMode: true, isTaskUnavailable: true).downloadLines
            == [.keepsGoingWhileOpen, .lowDataMode])
    }

    // MARK: - The record's note (FINAL v4)

    @Test func theRecordsNoteFollowsPlayFirst() {
        #expect(DownloadRecords.playbackNote(matchesCurrentSettings: false, order: .default)
            == .whenSettingsMatchOrCloudCannotPlay)
        #expect(DownloadRecords.playbackNote(matchesCurrentSettings: false, order: PlayFirstOrder([.buffer, .current, .downloads]))
            == .whenSettingsMatchOrCloudCannotPlay)
        #expect(DownloadRecords.playbackNote(matchesCurrentSettings: false, order: PlayFirstOrder([.downloads, .current, .buffer]))
            == .playsFirst)
        #expect(DownloadRecords.playbackNote(matchesCurrentSettings: false, order: PlayFirstOrder([.buffer, .downloads, .current]))
            == .playsFirst)
        for order in [PlayFirstOrder.default, PlayFirstOrder([.downloads, .current, .buffer])] {
            #expect(DownloadRecords.playbackNote(matchesCurrentSettings: true, order: order) == nil)
        }
        #expect(DownloadRecords.holes(
            state: .finished, doneCharacters: 90, totalCharacters: 100, startTextHash: "a", startChapterHash: "b") == .changed)
        #expect(DownloadRecords.holes(
            state: .finished, doneCharacters: 90, totalCharacters: 100, startTextHash: "a", startChapterHash: "a") == .missing)
        #expect(DownloadRecords.holes(
            state: .active, doneCharacters: 90, totalCharacters: 100, startTextHash: nil, startChapterHash: nil) == nil)
    }

    /// Two voices with one fingerprint (the same settings on another key) split the time:
    /// each piece counts once, for the voice that made its part.
    @Test func voicesWithOneFingerprintShareTheListeningTime() {
        let azure = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural")
        let start = TextPosition(chapterIndex: 0, utf16Offset: 0)
        let switched = TextPosition(chapterIndex: 3, utf16Offset: 0)
        let voices = [
            StoredDownloadVoice(position: 0, configID: "a", displayName: "A", synthesis: azure, from: start, reason: .start),
            StoredDownloadVoice(position: 1, configID: "b", displayName: "B", synthesis: azure, from: switched, reason: .quota),
        ]
        let fingerprint = azure.fingerprint
        let pieces = [
            DownloadRecords.HeldPiece(fingerprint: fingerprint, start: start, duration: 10),
            DownloadRecords.HeldPiece(fingerprint: fingerprint, start: TextPosition(chapterIndex: 2, utf16Offset: 5), duration: 20),
            DownloadRecords.HeldPiece(fingerprint: fingerprint, start: switched, duration: 30),
        ]
        #expect(DownloadRecords.voiceSeconds(voices, pieces: pieces) == [30, 30])
    }

    // MARK: - Through the facade (the exact path)

    @Test func thePlanAndTheExactPathEndAtASentenceEnd() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        guard case .ready(let plan) = await rig.services.makeDownloadPlan(
            bookID: book.id, downloadsAhead: 1, background: BackgroundAvailability(isLowPowerModeEnabled: true)) else {
            Issue.record("a plan")
            return
        }
        #expect(plan.voice.configID == TestContent.configID)
        #expect(plan.starts.map(\.kind) == [.beginning])
        #expect(plan.speed == 1)
        #expect(plan.pace.source == .cjkSeed)
        #expect(abs(plan.countedRatio - 1) < 0.15)      // each character once (decision 98)
        #expect(plan.downloadsAhead == 1)
        #expect(plan.backgroundLines == [.lowPowerMode])
        #expect(plan.playFirstOrder == .default)

        // About 100 characters: the fast end may fall inside a sentence; the exact one is a
        // sentence end of its chapter.
        let hours = 100 * plan.pace.secondsPerCharacter / 3600
        let fast = try #require(await rig.services.makeDownloadEstimate(
            plan, start: .beginning, hours: hours, exact: false, freeBytes: 1_000_000_000))
        let exact = try #require(await rig.services.makeDownloadEstimate(
            plan, start: .beginning, hours: hours, exact: true, freeBytes: 1_000_000_000))
        #expect(!fast.isExact && exact.isExact)
        let chapter = try await rig.chapter(exact.range.end.chapterIndex, of: book.id)
        #expect(chapter.sentences.contains { $0.sentence.range.upperBound == exact.range.end.utf16Offset })
        #expect(exact.range.ttsCharacters >= 100)
        #expect(exact.figures.characters == exact.range.ttsCharacters)
        #expect(exact.figures.warnings.contains(.queued))
        #expect(!exact.endChapterTitle.isEmpty)

        // The range Download writes, capped by the DEBUG cap at a sentence end too.
        let capped = try #require(await rig.services.makeDownloadRange(plan, start: .beginning, hours: nil, capCharacters: 40))
        let first = try await rig.chapter(capped.range.end.chapterIndex, of: book.id)
        #expect(first.sentences.contains { $0.sentence.range.upperBound == capped.range.end.utf16Offset })
        #expect(capped.range.ttsCharacters >= 40)
        #expect(capped.startTextHash == (try await rig.chapter(capped.range.start.chapterIndex, of: book.id)).textHash)
    }

    /// The allowance warning says what happens when the allowance runs out only where
    /// something makes it so (PLAN 6.6: nothing in NovelHere enforces an allowance). An
    /// Azure voice's is Azure's own, which turns the key away (its 429s make the voice
    /// `quotaSuspected`, and the download moves on or waits); an OpenAI-compatible voice's
    /// is a number only NovelHere counts, so the sheet says nothing stops at it.
    @Test func theAllowanceWarningFollowsWhoEnforcesTheAllowance() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        func isAzureWording(_ warning: DownloadEstimate.Warning) -> Bool {
            if case .moreThanLeftThisMonth = warning { true } else { false }
        }

        guard case .ready(var azurePlan) = await rig.services.downloadPlan(bookID: book.id) else {
            Issue.record("an Azure plan")
            return
        }
        #expect(azurePlan.serviceEnforcesAllowance)
        let hours = 1_000 * azurePlan.pace.secondsPerCharacter / 3600
        azurePlan.monthlyAllowance = 1
        let azure = try #require(await rig.services.downloadEstimate(azurePlan, hours: hours, exact: false))
        #expect(azure.figures.warnings.contains(where: isAzureWording))
        #expect(!azure.figures.warnings.contains(.moreThanLeftThisMonthNotEnforced))

        let id = try await rig.services.addOpenAICompatibleVoice(OpenAICompatibleVoiceSetup(
            name: "Alloy", key: "", config: Self.server, monthlyAllowance: .characters(1)))
        try await rig.services.setConfigEnabled(false, id: TestContent.configID)
        await rig.settle()
        guard case .ready(let serverPlan) = await rig.services.downloadPlan(bookID: book.id) else {
            Issue.record("a plan with the server's voice")
            return
        }
        #expect(serverPlan.voice.configID == id)
        #expect(serverPlan.monthlyAllowance == 1)
        #expect(!serverPlan.serviceEnforcesAllowance)
        let server = try #require(await rig.services.downloadEstimate(serverPlan, hours: hours, exact: false))
        #expect(server.figures.warnings.contains(.moreThanLeftThisMonthNotEnforced))
        #expect(!server.figures.warnings.contains(where: isAzureWording))
    }

    /// The sheet's estimate runs at every slider stop: it takes the free space and the
    /// chapter titles from the plan, read when the sheet opened, not from the volume and the
    /// outline again.
    @Test func theEstimateReadsNothingThePlanHolds() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        rig.freeSpace.set(123_456_789)
        guard case .ready(var plan) = await rig.services.downloadPlan(bookID: book.id) else {
            Issue.record("a plan")
            return
        }
        let outline = try await rig.services.library.outline(bookID: book.id)
        #expect(plan.freeBytes == 123_456_789)
        #expect(plan.chapterTitles.count == outline.chapters.count)
        let reads = rig.freeSpace.reads
        let hours = 100 * plan.pace.secondsPerCharacter / 3600
        let first = try #require(await rig.services.downloadEstimate(plan, hours: hours, exact: false))
        plan.chapterTitles[first.range.end.chapterIndex] = "From the plan"
        for _ in 0..<5 {
            let estimate = try #require(await rig.services.downloadEstimate(plan, hours: hours, exact: false))
            #expect(estimate.endChapterTitle == "From the plan")
        }
        #expect(rig.freeSpace.reads == reads)
    }

    /// The sheet's pace is the voice's at the download's speed (design-2 §1.7), as the usage
    /// meter counts it: the pace measured at that speed when there is one, not only the 1×
    /// pace ÷ the speed (here nothing was measured at 1×).
    @Test func thePlanTakesThePaceMeasuredAtItsSpeed() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.database.cloudConfigs.setSpeed(2, id: TestContent.configID)
        await rig.settle()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 20)
        await rig.services.coordinator.pause()
        let config = try #require(try await rig.database.cloudConfigs.config(id: TestContent.configID))
        let azure = try #require(StoredConfigShape(config).azure)
        #expect(await rig.services.scheduler.measuredSecondsPerCharacter(of: azure.atSpeed(1).fingerprint) == nil)
        let atDouble = try #require(
            await rig.services.scheduler.measuredSecondsPerCharacter(of: azure.atSpeed(2).fingerprint))

        guard case .ready(let plan) = await rig.services.downloadPlan(bookID: book.id) else {
            Issue.record("a plan")
            return
        }
        #expect(plan.speed == 2)
        #expect(plan.pace.source == .measured)
        #expect(abs(plan.pace.secondsPerCharacter - atDouble * 2) < 1e-9)
    }

    /// "Continue with" and a failover freeze a voice only at a speed it makes: not an Azure
    /// voice at 3x.
    @Test func aVoiceIsFrozenOnlyAtASpeedItMakes() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        await rig.settle()
        #expect(await rig.services.frozenDownloadVoice(configID: TestContent.configID, speed: 3) == nil)
        #expect(await rig.services.frozenDownloadVoice(configID: TestContent.configID, speed: 0.25) == nil)
        let voice = try #require(await rig.services.frozenDownloadVoice(configID: TestContent.configID, speed: 2))
        #expect(voice.fingerprint.serverRate == "2.00")
    }

    /// The sheet's "used this month" counts the period the usage meter counts: a key's reset
    /// day is that of the first of its configs that sets one, here only the second.
    @Test func usedThisMonthCountsTheMetersPeriod() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        try await rig.importConfig(id: "same-key")
        let now = rig.dates.now()
        let day = try #require((2...28).first {
            UsagePeriod.containing(now, resetDay: $0) != UsagePeriod.containing(now, resetDay: 1)
        })
        var second = try #require(try await rig.database.cloudConfigs.config(id: "same-key"))
        second.usageResetDay = day
        try await rig.database.cloudConfigs.update(second)
        await rig.settle()
        let key = try #require(second.keyFingerprint)
        try rig.database.usage.saveTotals(
            UsageTotals(committed: 1_000), for: UsageRecordKey(keyFingerprint: key, period: UsagePeriod.containing(now, resetDay: day)))

        #expect(await rig.services.usedThisMonth(keyFingerprint: key) == 1_000)
        let meters = rig.services.usage()
        var iterator = meters.makeAsyncIterator()
        let meter = try #require(await ConfigListTests.next(of: &iterator) { $0.first?.totals.committed == 1_000 }?.first)
        #expect(meter.period == UsagePeriod.containing(now, resetDay: day))
    }

    @Test func noConfigOrNoConsentHasNothingToOffer() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch(consenting: false)
        let book = try await rig.importBook()
        #expect(await rig.services.makeDownloadPlan(bookID: book.id, downloadsAhead: 0, background: BackgroundAvailability())
            == .unavailable(.noCloudVoice))
        try await rig.importConfig()
        #expect(await rig.services.makeDownloadPlan(bookID: book.id, downloadsAhead: 0, background: BackgroundAvailability())
            == .unavailable(.noConsent))
    }

    // MARK: - Helpers

    static func plan(failover: [DownloadFailover.Candidate]) -> DownloadPlan {
        let azure = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural")
        return DownloadPlan(
            bookID: "b", bookTitle: "书", starts: [], defaultStart: .beginning,
            voice: DownloadPlanner.frozenVoice(configID: "start", displayName: "Start", voice: .azure(azure), speedSetting: 1),
            failoverCandidates: failover, speed: 1,
            book: DownloadBook(chapters: [], speaksChapterTitles: true, skipsFrontMatter: true),
            pace: DownloadPace(secondsPerCharacter: 0.2, source: .cjkSeed, speed: 1), countedRatio: 2, markupPerRequest: 0,
            requestSize: 1_000, monthlyAllowance: 500_000, usedThisMonth: 0, bytesPerSecond: 6_000,
            background: BackgroundAvailability(), downloadsAhead: 0, isOnDeviceVoiceChosen: false)
    }

    // MARK: - Stored coordinates (decision 121)

    /// A download's start and end are persisted, so the planner reads a chapter's sentences
    /// at their places in the stored text, whatever the text replacements show.
    @Test func thePlannerReadsSentencesAtTheirStoredPlaces() {
        let text = "第一章\n甲句在这里说完了。乙句在这里说完了。\n丙句在这里说完了。丁句在这里说完了。"
        let content = ChapterContent(
            title: "第一章", text: text, styleRuns: [ChapterContent.StyleRun(range: 0..<3, kind: .heading(level: 1))])
        let plain = PreparedChapter(bookID: "book", index: 0, stored: content, textHash: "hash", rules: [])
        let rule = ReplacementRule(pattern: "乙句在这里说完了。", replacement: "", scope: .displayAndTTS, bookID: "book")
        let chapter = PreparedChapter(bookID: "book", index: 0, stored: content, textHash: "hash", rules: [rule])
        #expect(chapter.sentences.count == plain.sentences.count - 1)
        // 丙句 is shown a sentence earlier than it is stored.
        let stored = plain.sentences[3].sentence.range
        #expect(chapter.sentences[2].storedRange == stored)
        #expect(chapter.sentences[2].sentence.range.lowerBound < stored.lowerBound)

        // A saved position inside 丙句 (stored) starts the download at its stored start.
        let saved = TextPosition(chapterIndex: 0, utf16Offset: stored.lowerBound + 3)
        #expect(NovelHereServices.sentenceStart(of: saved, in: chapter) == TextPosition(chapterIndex: 0, utf16Offset: stored.lowerBound))
        // A position inside the deleted sentence is the sentence after it.
        let deleted = TextPosition(chapterIndex: 0, utf16Offset: plain.sentences[2].sentence.range.lowerBound + 1)
        #expect(NovelHereServices.sentenceStart(of: deleted, in: chapter) == TextPosition(chapterIndex: 0, utf16Offset: stored.lowerBound))

        // The exact end is a stored sentence end.
        let exact = DownloadPlanner.exactSentences(chapter, speaksTitles: true)
        #expect(exact.map(\.utf16Range) == chapter.sentences.map(\.storedRange))
        let end = DownloadRange.exactEnd(sentences: exact, entryOffset: stored.lowerBound, wantedInChapter: 1)
        #expect(end.endOffset == stored.upperBound)
        #expect(DownloadPlanner.titleUTF16Length(chapter) == 3)
        // The ratio is per stored unit: it is multiplied with stored lengths.
        let tts = chapter.sentences.reduce(0) { $0 + $1.characterCount }
        #expect(DownloadPlanner.ttsPerDisplayUnit(chapter) == Double(tts) / Double(text.utf16.count))
        #expect(DownloadPlanner.ttsPerDisplayUnit(plain) == Double(plain.sentences.reduce(0) { $0 + $1.characterCount }) / Double(text.utf16.count))
    }
}
