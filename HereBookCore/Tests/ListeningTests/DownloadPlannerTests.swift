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
/// gate's rule skipping quota states, Fixed Speed at 1x, the billing (S0) warning, and the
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
            configID: id, displayName: id.capitalized, azure: AzureVoiceConfig(region: "westus", voice: voice),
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
        let voice = DownloadPlanner.frozenVoice(configID: "d", displayName: "Dragon", azure: dragon, speedSetting: 1.5)
        #expect(voice.isFixedSpeed)
        #expect(voice.synthesis.serverRate == nil)
        #expect(voice.fingerprint.serverRate == nil)
        #expect(DownloadPace.speed(setting: 1.5, isFixedSpeed: voice.isFixedSpeed) == 1)
        // Any other voice at the setting on the 0.05 grid, with its prosody rate.
        let neural = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural", serverRate: "0.80")
        let frozen = DownloadPlanner.frozenVoice(configID: "x", displayName: "Xiaoxiao", azure: neural, speedSetting: 1.333)
        #expect(!frozen.isFixedSpeed)
        #expect(frozen.synthesis.serverRate == "1.35")
        #expect(frozen.fingerprint == neural.atSpeed(1.35).fingerprint)
        #expect(DownloadPlanner.frozenVoice(configID: "x", displayName: "X", azure: neural, speedSetting: 1).synthesis.serverRate
            == nil)
    }

    // MARK: - Failover and the billing warning (design-3 §3.4, §6.5)

    @Test func aBilledFailoverVoiceIsWarnedAboutUpFront() {
        let configs = [
            Self.candidate("start"), Self.candidate("same-key"), Self.candidate("dragon", voice: "zh-CN-X:DragonHDLatestNeural", key: "key-d"),
            Self.candidate("english", voice: "en-US-AvaNeural", key: "key-e"),
            Self.candidate("paid", voice: "zh-CN-YunxiNeural", key: "key-s0", tier: .s0),
        ]
        let failover = DownloadPlanner.failoverCandidates(
            configs, jobSpeed: 1.25, failedConfigIDs: ["start"], tried: ["start"], bookLanguage: "zh-Hans")
        // Not the starting key, not a Fixed Speed voice at 1.25x, not another language.
        #expect(failover.map(\.configID) == ["paid"])
        #expect(DownloadFailover.firstBilled(in: failover)?.displayName == "Paid")
        let plan = Self.plan(failover: failover)
        #expect(plan.billedFailoverVoice?.configID == "paid")
        let estimate = DownloadEstimate(DownloadEstimate.Inputs(
            requestedSeconds: 3600, restOfBookCharacters: 100_000, holeCharacters: 18_000, pace: plan.pace,
            countedRatio: 2, requestSize: 1_000, billedFailoverVoice: plan.billedFailoverVoice?.displayName,
            canFailOver: true))
        #expect(estimate.warnings.contains(.failoverBilled(voice: "Paid")))
        // With no billed voice there is no such warning.
        #expect(Self.plan(failover: []).billedFailoverVoice == nil)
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
        #expect(plan.countedRatio > 1.5)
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

    /// The sheet's "used this month" counts the period the usage meter counts: a key's reset
    /// day is that of the first of its configs that sets one, here only the second.
    @Test func usedThisMonthCountsTheMetersPeriod() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let sameKey = try String(contentsOf: TestContent.configFile, encoding: .utf8)
            .replacingOccurrences(of: TestContent.configID, with: "same-key")
        try await rig.services.commitConfigImport(try rig.services.previewConfigImport(json: Data(sameKey.utf8)))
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
        let meter = try #require(await ConfigImportTests.next(of: &iterator) { $0.first?.totals.committed == 1_000 }?.first)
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
            voice: DownloadPlanner.frozenVoice(configID: "start", displayName: "Start", azure: azure, speedSetting: 1),
            failoverCandidates: failover, speed: 1,
            book: DownloadBook(chapters: [], speaksChapterTitles: true, skipsFrontMatter: true),
            pace: DownloadPace(secondsPerCharacter: 0.2, source: .cjkSeed, speed: 1), countedRatio: 2, markupPerRequest: 0,
            requestSize: 1_000, monthlyAllowance: 500_000, usedThisMonth: 0, bytesPerSecond: 6_000,
            background: BackgroundAvailability(), downloadsAhead: 0, isOnDeviceVoiceChosen: false)
    }
}
