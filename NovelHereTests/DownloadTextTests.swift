import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import Testing
import TTSControl
import TTSPlanning
import UIKit
@testable import NovelHere

/// The Downloads UI's words (design-3 §4.3, §6.6, §8, §10; the record's note by FINAL v4's
/// Play First): every state and wait, the plural forms and VoiceOver's wide durations.
///
/// The English cases read the source strings, which the code holds. The Chinese and plural
/// cases read the string catalog, which gets this lane's entries at integration
/// (`strings-s4-downloads.json`); until then they are skipped.
@MainActor
struct DownloadTextTests {
    static let english = Locale(identifier: "en_US")
    static let chinese = Locale(identifier: "zh-Hans")

    /// The catalog holds this lane's Chinese (after integration's merge).
    nonisolated static var catalogHasLaneStrings: Bool {
        guard let path = Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"),
              let bundle = Bundle(path: path)
        else { return false }
        let missing = "\u{0}"
        return bundle.localizedString(forKey: "Waiting for another download", value: missing, table: nil) != missing
    }

    static func record(
        state: DownloadState = .active, activity: DownloadMachine.Activity? = .running, pause: DownloadPauseReason? = nil,
        detail: DownloadWait? = nil, done: Double = 0.21, requested: TimeInterval? = 15 * 3600, listened: TimeInterval = 3 * 3600 + 600,
        voices: [DownloadRecord.Voice]? = nil, holes: DownloadRecord.Holes? = nil, note: DownloadRecord.PlaybackNote? = nil,
        finishedAt: Date? = nil
    ) -> DownloadRecord {
        DownloadRecord(
            id: DownloadID(rawValue: "d"), bookID: "b", bookTitle: "Book", state: state, pauseReason: pause,
            pauseDetail: detail, activity: state == .active ? activity : nil, sortOrder: 1, requestedSeconds: requested,
            speed: 1.2, allowsCellular: false, start: TextPosition(chapterIndex: 11), end: TextPosition(chapterIndex: 62),
            startChapterTitle: "第十二章", endChapterTitle: "第六十三章", voices: voices ?? [voice("Xiaoxiao")],
            totalCharacters: 100_000, doneCharacters: Int(100_000 * done), countedCharacters: Int(100_000 * done),
            listeningSeconds: listened, byteCount: 324_000_000, holes: holes, matchesCurrentSettings: note == nil,
            createdAt: Date(timeIntervalSince1970: 0), finishedAt: finishedAt, playbackNote: note)
    }

    static func voice(_ name: String, reason: DownloadVoiceReason = .start) -> DownloadRecord.Voice {
        DownloadRecord.Voice(
            configID: name, displayName: name,
            fingerprint: VoiceFingerprint(serviceFamily: "azure", voice: name, outputFormat: "mp3", serverRate: "1.2"),
            from: TextPosition(chapterIndex: 11), reason: reason)
    }

    // MARK: States

    @Test func runningShowsTimeOfTheWhole() {
        #expect(DownloadText.stateLine(Self.record(), locale: Self.english) == "Downloading · 3 hr, 10 min of 15 hr")
        #expect(DownloadText.stateLine(Self.record(), spoken: true, locale: Self.english) == "Downloading, 3 hours, 10 minutes of 15 hours")
    }

    /// The rest of the book has no asked-for time: the whole is extrapolated, or left out
    /// while nothing is done.
    @Test func restOfTheBookExtrapolatesTheWhole() {
        let half = Self.record(done: 0.5, requested: nil, listened: 2 * 3600)
        #expect(DownloadText.stateLine(half, locale: Self.english) == "Downloading · 2 hr of 4 hr")
        let none = Self.record(done: 0, requested: nil, listened: 0)
        #expect(DownloadText.stateLine(none, locale: Self.english) == "Downloading")
    }

    @Test func queuedWaitsForAnother() {
        #expect(DownloadText.stateLine(Self.record(activity: .queued), locale: Self.english) == "Waiting for another download")
    }

    @Test(arguments: [
        (DownloadWait.offline, "Waiting for internet"),
        (.wifi, "Waiting for Wi-Fi"),
        (.cellularDenied, "Cellular data is off for NovelHere in Settings."),
        (.unreliable, "The connection is unreliable. Trying again soon."),
        (.rateLimited, "The service is busy. Trying again soon."),
        (.listeningFirst, "Waiting: listening comes first."),
        (.quota, "The quota may be used up. Trying again later."),
        (.rejected, "Xiaoxiao's key or settings were rejected."),
        (.voiceRemoved, "Xiaoxiao was removed or turned off."),
        (.consentWithdrawn, "Server voices are off."),
        (.locked, "Waiting for the iPhone to be unlocked"),
        (.storage, "Not enough storage"),
        (.satellite, "Waiting for a better connection"),
        (.replacements, "Applying replacements…"),
    ])
    @MainActor
    func eachWaitHasItsLine(wait: DownloadWait, line: String) {
        // The catalog words the locked wait for the device the tests run on (its iPad variation).
        let line = UIDevice.current.userInterfaceIdiom == .pad
            ? line.replacingOccurrences(of: "the iPhone", with: "the iPad") : line
        #expect(DownloadText.stateLine(Self.record(activity: .waiting(wait)), locale: Self.english) == line)
    }

    @Test func everyWaitIsWorded() {
        for wait in DownloadWait.allCases {
            #expect(!DownloadText.waitLine(wait, voiceName: "X", locale: Self.english).isEmpty)
            #expect(!DownloadText.shortReason(wait.shortReason, locale: Self.english).isEmpty)
        }
    }

    @Test(arguments: [
        (DownloadPauseReason.user, DownloadWait?.none, "Paused"),
        (.appClosed, nil, "Paused: NovelHere was closed · Continues when NovelHere opens"),
        (.stoppedInBackground, nil, "Paused in the background · Continues when NovelHere opens"),
        (.stoppedInBackground, .offline, "Paused in the background: No internet · Continues when NovelHere opens"),
        (.stoppedInBackground, .rateLimited, "Paused in the background: Service busy · Continues when NovelHere opens"),
        (.storage, nil, "Paused: not enough storage to save progress"),
        (.failed, nil, "Paused: couldn't save progress"),
    ])
    func eachPauseReasonHasItsLine(reason: DownloadPauseReason, detail: DownloadWait?, line: String) {
        let record = Self.record(state: .paused, pause: reason, detail: detail)
        #expect(DownloadText.stateLine(record, locale: Self.english) == line)
    }

    @Test func finishedSaysWhenOrWhatIsMissing() {
        var components = DateComponents()
        (components.year, components.month, components.day, components.hour) = (2026, 11, 29, 12)
        let date = Calendar.current.date(from: components)!
        #expect(DownloadText.stateLine(Self.record(state: .finished, finishedAt: date), locale: Self.english) == "Downloaded Nov 29")
        #expect(
            DownloadText.stateLine(Self.record(state: .finished, holes: .changed), locale: Self.english)
                == "Some parts changed. Download them again to listen offline.")
        #expect(DownloadText.stateLine(Self.record(state: .finished, holes: .missing), locale: Self.english) == "Some parts are missing.")
    }

    @Test func movedOnNamesBothVoices() {
        let quota = Self.record(voices: [Self.voice("Xiaoxiao"), Self.voice("Yunxi", reason: .quota)])
        #expect(DownloadText.movedOnLine(quota, locale: Self.english) == "Moved on to Yunxi: Xiaoxiao's quota ran out.")
        let busy = Self.record(voices: [Self.voice("Xiaoxiao"), Self.voice("Yunxi", reason: .busy)])
        #expect(DownloadText.movedOnLine(busy, locale: Self.english) == "Moved on to Yunxi: Xiaoxiao was busy.")
        #expect(DownloadText.movedOnLine(Self.record(), locale: Self.english) == nil)
        let finished = Self.record(state: .finished, voices: [Self.voice("Xiaoxiao"), Self.voice("Yunxi", reason: .quota)])
        #expect(DownloadText.movedOnLine(finished, locale: Self.english) == nil)
    }

    // MARK: The note by Play First (FINAL v4)

    @Test func theNoteFollowsPlayFirst() {
        #expect(DownloadText.note(Self.record(), locale: Self.english) == nil)
        let current = Self.record(note: .whenSettingsMatchOrCloudCannotPlay)
        #expect(
            DownloadText.note(current, locale: Self.english)
                == "Made with Xiaoxiao at 1.2×. Plays when your voice and speed match, and whenever the server voice can't play.")
        let first = Self.record(note: .playsFirst)
        #expect(DownloadText.note(first, locale: Self.english) == "Made with Xiaoxiao at 1.2×. Plays first, whatever voice and speed you use.")
        let failover = Self.record(
            voices: [Self.voice("Xiaoxiao"), Self.voice("Yunxi", reason: .quota)], note: .whenSettingsMatchOrCloudCannotPlay)
        #expect(
            DownloadText.note(failover, locale: Self.english)
                == "Made with Xiaoxiao at 1.2× (Yunxi after the quota ran out). Plays when your voice and speed match, and whenever the server voice can't play.")
        // Two voices after the first are listed in the language's own way (audit
        // app-downloads-intents-root-ui#6).
        let twice = Self.record(
            voices: [Self.voice("Xiaoxiao"), Self.voice("Yunxi", reason: .busy), Self.voice("Xiaochen", reason: .busy)],
            note: .playsFirst)
        #expect(
            DownloadText.note(twice, locale: Self.english)
                == "Made with Xiaoxiao at 1.2× (then Yunxi, Xiaochen). Plays first, whatever voice and speed you use.")
    }

    /// No Playback Order, Earlier Audio or Short-term Buffer wording is left (C2).
    @Test func noRemovedTermsRemain() {
        var texts: [String] = []
        for note in DownloadRecord.PlaybackNote.allCases { texts.append(DownloadText.playbackNote(note, locale: Self.english)) }
        for downloadsFirst in [false, true] {
            texts.append(DownloadText.voiceFooter(downloadsFirst: downloadsFirst, isOnDeviceVoiceChosen: true, voiceName: "X", locale: Self.english))
        }
        for text in texts {
            for term in ["Playback Order", "Earlier Audio", "Short-term Buffer"] { #expect(!text.contains(term)) }
        }
    }

    @Test func theVoiceFooterFollowsPlayFirst() {
        let current = DownloadText.voiceFooter(downloadsFirst: false, isOnDeviceVoiceChosen: true, voiceName: "Xiaoxiao", locale: Self.english)
        #expect(current.hasPrefix("Made with the voice and speed you use now."))
        #expect(current.contains("It plays with this voice and speed, and whenever the server voice can't play."))
        #expect(current.hasSuffix("this download plays when you switch to Xiaoxiao."))
        let downloads = DownloadText.voiceFooter(downloadsFirst: true, isOnDeviceVoiceChosen: true, voiceName: "Xiaoxiao", locale: Self.english)
        #expect(downloads.hasSuffix("It plays first, whatever voice and speed you use."))
    }

    // MARK: Durations, accessibility

    @Test func voiceOverHearsWideDurations() {
        #expect(DownloadText.duration(15 * 3600, wide: true, locale: Self.english) == "15 hours")
        #expect(DownloadText.duration(5400, wide: true, locale: Self.english) == "1 hour, 30 minutes")
        #expect(DownloadText.duration(5400, locale: Self.english) == "1 hr, 30 min")
        #expect(DownloadText.duration(20, locale: Self.english) == "0 min")
        #expect(DownloadText.duration(.nan, locale: Self.english) == "0 min")
        #expect(DownloadText.duration(15 * 3600, wide: true, locale: Self.chinese) == "15小时")
        #expect(DownloadText.duration(5400, locale: Self.chinese) == "1小时30分钟")
    }

    @Test func theRingSpeaksItsState() throws {
        let running = try #require(DownloadShelfSummary([Self.record(done: 0.215)]))
        #expect(DownloadText.ring(running, locale: Self.english) == "Downloading for offline, 21 percent")
        let paused = try #require(DownloadShelfSummary([Self.record(state: .paused, pause: .user, done: 0.4)]))
        #expect(DownloadText.ring(paused, locale: Self.english) == "Download paused, 40 percent")
        let waiting = try #require(DownloadShelfSummary([Self.record(activity: .queued, done: 0)]))
        #expect(DownloadText.ring(waiting, locale: Self.english) == "Download waiting, 0 percent")
        let finished = try #require(DownloadShelfSummary([Self.record(state: .finished, done: 1)]))
        #expect(DownloadText.ring(finished, locale: Self.english) == "Downloaded for offline")
        #expect(DownloadShelfSummary([]) == nil)
        // Never 100 before it finished.
        #expect(DownloadShelfSummary([Self.record(done: 0.999)])?.percent == 99)
    }

    @Test func theBarSaysWhereAndHowLong() {
        let record = Self.record(listened: 15 * 3600)
        #expect(
            DownloadText.barValue(record, positionTitle: "第二十章", parts: 3, untitled: nil, locale: Self.english)
                == "From 第十二章 to 第六十三章, 15 hours, you're at 第二十章, In 3 parts")
        #expect(DownloadText.barValue(record, positionTitle: nil, parts: 1, untitled: nil, locale: Self.english) == "From 第十二章 to 第六十三章, 15 hours")
        #expect(DownloadText.barLabel(locale: Self.english) == "Downloaded part of the book")
    }

    /// An untitled chapter (TXT text before its first heading, a PDF without an outline) is
    /// "Part N" numbered as the contents number it, never an empty name (audit
    /// app-downloads-intents-root-ui#1; Q7).
    @Test func untitledChaptersAreNamedAsTheContentsNumberThem() {
        // Chapters 12 and 63 (indices 11 and 62) are the book's only untitled ones.
        var titles = (0..<63).map { "第\($0 + 1)章" }
        titles[11] = ""
        titles[62] = " "
        let untitled = UntitledParts(toc: [], chapterTitles: titles)
        #expect(DownloadText.chapterName("第五章", index: 4, untitled: untitled, locale: Self.english) == "第五章")
        #expect(DownloadText.chapterName("  ", index: 11, untitled: untitled, locale: Self.english) == "Part 1")
        var record = Self.record(listened: 15 * 3600)
        record.startChapterTitle = ""
        record.endChapterTitle = ""
        #expect(DownloadText.startChapter(record, untitled: untitled, locale: Self.english) == "Part 1")
        #expect(DownloadText.endChapter(record, untitled: untitled, locale: Self.english) == "Part 2")
        #expect(
            DownloadText.barValue(record, positionTitle: nil, parts: 1, untitled: untitled, locale: Self.english)
                == "From Part 1 to Part 2, 15 hours")
        // Before the book's outline is read: by place, as the usual untitled parts are numbered.
        #expect(DownloadText.chapterName("", index: 0, untitled: nil, locale: Self.english) == "Part 1")
    }

    @Test func summaryNamesVoicesSpeedLengthAndSize() {
        let record = Self.record(listened: 15 * 3600, voices: [Self.voice("Xiaoxiao"), Self.voice("Yunxi", reason: .quota)])
        #expect(DownloadText.summaryLine(record, locale: Self.english) == "Xiaoxiao + Yunxi · 1.2× · 15 hr · 324 MB")
        #expect(DownloadText.summaryLine(record, spoken: true, locale: Self.english) == "Xiaoxiao + Yunxi, 1.2 times, 15 hours, 324 MB")
    }

    /// Nothing stored yet: no "0 min · Zero KB".
    @Test func anEmptyDownloadShowsVoiceAndSpeedOnly() {
        let record = Self.record(done: 0, listened: 0)
        let empty = DownloadRecord(
            id: record.id, bookID: record.bookID, bookTitle: record.bookTitle, state: record.state, sortOrder: 1,
            requestedSeconds: record.requestedSeconds, speed: 1.2, allowsCellular: false, start: record.start, end: record.end,
            startChapterTitle: "", endChapterTitle: "", voices: record.voices, totalCharacters: 100, doneCharacters: 0,
            countedCharacters: 0, listeningSeconds: 0, byteCount: 0, matchesCurrentSettings: true, createdAt: .now)
        #expect(DownloadText.summaryLine(empty, locale: Self.english) == "Xiaoxiao · 1.2×")
    }

    @Test func sentencesJoinAsEachLanguageDoes() {
        #expect(DownloadText.sentences(["One.", "Two."]) == "One. Two.")
        #expect(DownloadText.sentences(["一。", "二。"]) == "一。二。")
        #expect(DownloadText.sentences(["", "Two."]) == "Two.")
    }

    // MARK: Confirmations

    @Test func confirmationsGiveSizeAndCost() {
        let record = Self.record(listened: 3 * 3600 + 600)
        #expect(DownloadText.cancelMessage(record, locale: Self.english) == "3 hr, 10 min (324 MB) is already downloaded.")
        #expect(
            DownloadText.deleteMessage(seconds: 15 * 3600, bytes: 324_000_000, share: 1.08, locale: Self.english)
                == "15 hr · 324 MB. Downloading it again uses about 108% of the monthly allowance.")
        #expect(DownloadText.deleteMessage(seconds: 15 * 3600, bytes: 324_000_000, share: nil, locale: Self.english) == "15 hr · 324 MB.")
        #expect(DownloadText.deleteMessage(seconds: 65, bytes: 390_000, share: 0.001, locale: Self.english) == "1 min · 390 KB.")
        // 100,000 TTS characters at 1 counted each (decision 98), of 500,000: 20%.
        #expect(DownloadText.redownloadShare([record]) == 0.2)
        #expect(DownloadText.redownloadShare([record], allowance: nil) == nil)
    }

    /// The cost is a share of the starting voice's key's allowance; with none (S0, a removed
    /// voice, two keys) the sentence is left out.
    @Test func redownloadAllowanceIsTheStartingVoicesKeys() {
        func config(_ id: String, tier: ConfigTier) -> ConfigSummary {
            ConfigSummary(
                id: id, name: id, host: nil, voice: nil, isEnabled: true, tier: tier, requestSize: 1000,
                defaultRequestSize: 1000, unsupportedReason: nil, hasKey: true, link: nil)
        }
        func meter(_ key: String, configIDs: [String], allowance: Int) -> UsageMeter {
            UsageMeter(
                id: key, configIDs: configIDs, period: UsagePeriod.containing(Date(timeIntervalSince1970: 0), resetDay: 1),
                totals: UsageTotals(committed: 0, lost: 0, pending: 0), monthlyAllowance: allowance, hoursLeft: nil)
        }
        let configs = [config("Xiaoxiao", tier: .f0), config("Yunxi", tier: .unknown), config("Paid", tier: .s0)]
        let usage = [
            meter("k1", configIDs: ["Xiaoxiao"], allowance: 2_000_000), meter("k2", configIDs: ["Yunxi"], allowance: 500_000),
            meter("k3", configIDs: ["Paid"], allowance: 500_000),
        ]
        let xiaoxiao = Self.record()
        let yunxi = Self.record(voices: [Self.voice("Yunxi")])
        #expect(DownloadText.redownloadAllowance([xiaoxiao], configs: configs, usage: usage) == 2_000_000)
        #expect(DownloadText.redownloadAllowance([xiaoxiao, xiaoxiao], configs: configs, usage: usage) == 2_000_000)
        #expect(DownloadText.redownloadAllowance([yunxi], configs: configs, usage: usage) == 500_000)
        // Nil: billed (S0), a voice that is gone, two keys, nothing to delete.
        #expect(DownloadText.redownloadAllowance([Self.record(voices: [Self.voice("Paid")])], configs: configs, usage: usage) == nil)
        #expect(DownloadText.redownloadAllowance([Self.record(voices: [Self.voice("Gone")])], configs: configs, usage: usage) == nil)
        #expect(DownloadText.redownloadAllowance([xiaoxiao, yunxi], configs: configs, usage: usage) == nil)
        #expect(DownloadText.redownloadAllowance([], configs: configs, usage: usage) == nil)
        // A nil allowance leaves the sentence out.
        let share = DownloadText.redownloadShare([xiaoxiao], allowance: DownloadText.redownloadAllowance(
            [Self.record(voices: [Self.voice("Paid")])], configs: configs, usage: usage))
        #expect(DownloadText.deleteMessage(seconds: 15 * 3600, bytes: 324_000_000, share: share, locale: Self.english) == "15 hr · 324 MB.")
    }

    @Test func voiceReasonsNameThePreviousVoice() {
        #expect(DownloadText.voiceReason(.start, previous: "A", locale: Self.english) == nil)
        #expect(DownloadText.voiceReason(.quota, previous: "A", locale: Self.english) == "after A's quota ran out")
        #expect(DownloadText.voiceReason(.rejected, previous: "A", locale: Self.english) == "after A's key or settings were rejected")
        #expect(DownloadText.voiceReason(.busy, previous: "A", locale: Self.english) == "after A was busy")
        #expect(DownloadText.voiceReason(.manual, previous: "A", locale: Self.english) == "after A was removed")
    }

    @Test func estimateWarningsAreSentences() {
        #expect(
            DownloadText.warning(.largeShare(1.08), locale: Self.english)
                == "This download uses about 108% of the monthly allowance.")
        #expect(DownloadText.warning(.moreThanLeftThisMonth(canFailOver: false), locale: Self.english).hasSuffix("the download waits for next month."))
        // What happens when the allowance runs out, by who enforces it: Azure turns the key
        // away; an OpenAI-compatible voice's allowance only NovelHere counts (PLAN 6.6).
        #expect(
            DownloadText.warning(.moreThanLeftThisMonth(canFailOver: true), locale: Self.english)
                == "That's more than this month has left. When it runs out, the download goes on with the next voice in your list, or waits for next month.")
        #expect(
            DownloadText.warning(.moreThanLeftThisMonthNotEnforced, locale: Self.english)
                == "That's more than this month has left. NovelHere doesn't stop the download when it runs out; the service's own limits apply.")
        #expect(DownloadText.warning(.queued, locale: Self.english) == "Starts after the downloads before it finish.")
        #expect(
            DownloadText.warning(.startingVoiceMayBeOut(voice: "Yunxi"), locale: Self.english)
                == "Yunxi may be out of quota. The download waits, or moves to the next voice.")
    }

    // MARK: After the catalog merge: Chinese and plurals

    @Test(.enabled(if: catalogHasLaneStrings))
    func pluralsInEnglish() {
        #expect(DownloadText.listHeader(count: 1, bytes: 324_000_000, locale: Self.english) == "1 download · 324 MB")
        #expect(DownloadText.listHeader(count: 4, bytes: 324_000_000, locale: Self.english) == "4 downloads · 324 MB")
        #expect(DownloadText.deleteAllTitle(count: 1, locale: Self.english) == "Delete 1 Download?")
        let record = Self.record(listened: 15 * 3600)
        #expect(DownloadText.barValue(record, positionTitle: nil, parts: 1, untitled: nil, locale: Self.english).hasSuffix("15 hours"))
    }

    /// The Estimate's one "Characters" row (decision 102) has its own key: the catalog's
    /// "Characters" is the skip unit 字.
    @Test func theEstimateCharactersRowHasItsOwnKey() {
        #expect(DownloadText.charactersLabel.key == "Download Estimate: Characters")
        var english = DownloadText.charactersLabel
        english.locale = Self.english
        #expect(String(localized: english) == "Characters")
    }

    @Test(.enabled(if: catalogHasLaneStrings))
    func theEstimateCharactersRowInChinese() {
        var chinese = DownloadText.charactersLabel
        chinese.locale = Self.chinese
        #expect(String(localized: chinese) == "字符数")
    }

    /// The allowance warnings in Chinese: one word for the allowance, 额度, and only the
    /// Azure ones say the download moves on or waits.
    @Test(.enabled(if: catalogHasLaneStrings))
    func chineseAllowanceWarnings() {
        #expect(
            DownloadText.warning(.moreThanLeftThisMonth(canFailOver: true), locale: Self.chinese)
                == "这超过了本月剩余额度。额度用完后，会改用列表中的下一个语音继续下载，或等到下个月。")
        #expect(
            DownloadText.warning(.moreThanLeftThisMonth(canFailOver: false), locale: Self.chinese)
                == "这超过了本月剩余额度。额度用完后，下载会等到下个月。")
        #expect(
            DownloadText.warning(.moreThanLeftThisMonthNotEnforced, locale: Self.chinese)
                == "这超过了本月剩余额度。额度用完后，NovelHere 不会停止下载，以服务自身的限制为准。")
    }

    @Test(.enabled(if: catalogHasLaneStrings))
    func chineseStates() {
        #expect(DownloadText.stateLine(Self.record(activity: .queued), locale: Self.chinese) == "排队中")
        #expect(DownloadText.stateLine(Self.record(), locale: Self.chinese) == "正在下载 · 3小时10分钟 / 15小时")
        #expect(DownloadText.stateLine(Self.record(activity: .waiting(.offline)), locale: Self.chinese) == "等待网络")
        #expect(DownloadText.listHeader(count: 4, bytes: 324_000_000, locale: Self.chinese) == "4 个离线下载 · 324 MB")
        #expect(
            DownloadText.note(Self.record(note: .playsFirst), locale: Self.chinese)
                == "使用 Xiaoxiao、1.2× 制作。无论当前语音和语速如何，都会优先播放。")
        // One word for the quota, 额度, on a row that shows both lines.
        let movedOn = [Self.voice("Xiaoxiao"), Self.voice("Yunxi", reason: .quota)]
        #expect(DownloadText.movedOnLine(Self.record(voices: movedOn), locale: Self.chinese) == "Xiaoxiao 的额度已用完，已改用 Yunxi。")
        let note = DownloadText.note(Self.record(voices: movedOn, note: .whenSettingsMatchOrCloudCannotPlay), locale: Self.chinese)
        #expect(note?.hasPrefix("使用 Xiaoxiao、1.2× 制作（额度用完后改用 Yunxi）。") == true)
        let summary = DownloadShelfSummary([Self.record(done: 0.21)])!
        #expect(DownloadText.ring(summary, locale: Self.chinese) == "正在离线下载，21%")
    }
}
