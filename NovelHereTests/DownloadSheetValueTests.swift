import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import Testing
import TTSConfig
import TTSPlanning
@testable import NovelHere

/// The Download sheet's listening time (design-3 §3.2, §3.6, §11): the slider's 0.5 h snap
/// and top, typed hours parsed on every change in the region's format, the cap at the rest
/// of the book in `Double`, Download reading the text, and the remembered value and cellular
/// choice.
@MainActor
struct DownloadSheetValueTests {
    private static let english = Locale(identifier: "en_US")

    static func start(
        _ kind: DownloadPlan.Start.Kind = .listening, rest hours: Double = 37 + 1.0 / 3, chapter: Int = 11,
        updatedAt: Date? = Date(timeIntervalSince1970: 1_000)
    ) -> DownloadPlan.Start {
        DownloadPlan.Start(
            kind: kind, position: TextPosition(chapterIndex: chapter), chapterTitle: "第\(chapter + 1)章",
            updatedAt: kind == .beginning ? nil : updatedAt, restOfBookCharacters: hours * 3600 / 0.2,
            restOfBookSeconds: hours * 3600)
    }

    static func plan(
        rest hours: Double = 37 + 1.0 / 3, starts: [DownloadPlan.Start]? = nil, defaultStart: DownloadPlan.Start.Kind = .listening
    ) -> DownloadPlan {
        let config = AzureVoiceConfig(region: "eastasia", voice: "zh-CN-XiaoxiaoNeural", serverRate: "1.2")
        return DownloadPlan(
            bookID: "b", bookTitle: "Book", starts: starts ?? [start(rest: hours)], defaultStart: defaultStart,
            voice: DownloadPlan.Voice(
                configID: "c", displayName: "Xiaoxiao", synthesis: .azure(config),
                fingerprint: VoiceFingerprint(serviceFamily: "azure", voice: config.voice, outputFormat: config.outputFormat, serverRate: "1.2"),
                isFixedSpeed: false),
            failoverCandidates: [], speed: 1.2,
            book: DownloadBook(chapters: [], speaksChapterTitles: false, skipsFrontMatter: true),
            pace: DownloadPace(secondsPerCharacter: 0.2, source: .cjkSeed, speed: 1.2), countedRatio: 2, markupPerRequest: 31,
            requestSize: 300, monthlyAllowance: 500_000, usedThisMonth: 0, bytesPerSecond: 6_000,
            background: BackgroundAvailability(), downloadsAhead: 0, isOnDeviceVoiceChosen: false)
    }

    private func freshDefaults() -> UserDefaults {
        let name = "DownloadSheetValueTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func model(
        _ plan: DownloadPlan = plan(), defaults: UserDefaults? = nil, locale: Locale = english,
        estimator: DownloadSheetModel.Estimator? = nil
    ) -> DownloadSheetModel {
        DownloadSheetModel(plan: plan, defaults: defaults ?? freshDefaults(), locale: locale, estimator: estimator)
    }

    // MARK: The slider

    @Test(arguments: [(3.3, 3.5, "3.5"), (3.2, 3.0, "3"), (0.1, 0.5, "0.5"), (25, 20, "20"), (19.76, 20, "20")])
    func sliderSnapsToHalfHoursAndWritesTheText(raw: Double, snapped: Double, text: String) {
        let sheet = model()
        sheet.slide(to: raw)
        #expect(sheet.sliderValue == snapped)
        #expect(sheet.hoursText == text)
        #expect(sheet.typedHours == snapped)
    }

    @Test func theTopIsTwentyHoursOrTheRestRoundedUp() {
        #expect(model(Self.plan(rest: 37)).sliderUpper == 20)
        #expect(model(Self.plan(rest: 6.2)).sliderUpper == 6.5)
        #expect(model(Self.plan(rest: 6.5)).sliderUpper == 6.5)
        #expect(model(Self.plan(rest: 0.7)).sliderUpper == 1)
    }

    /// Half an hour or less left: no slider (no degenerate 0.5...0.5 range); the field and
    /// Rest of Book remain, and Download fetches the rest.
    @Test func aShortRestHidesTheSlider() {
        let sheet = model(Self.plan(rest: 28.0 / 60))
        #expect(sheet.sliderUpper == nil)
        sheet.slide(to: 3)
        #expect(sheet.hoursText == "0.5")
        #expect(sheet.reachesEndOfBook)
        #expect(sheet.request()?.hours == nil)
    }

    // MARK: Typed hours

    @Test(arguments: [
        ("1.5", "en_US", 1.5), ("1.5", "zh_Hans_CN", 1.5), ("1,5", "fr_FR", 1.5), (" 2 ", "en_US", 2.0), ("1.26", "en_US", 1.3),
        ("15", "zh_Hans_CN", 15.0),
    ])
    func typedHoursFollowTheRegion(text: String, locale: String, hours: Double) {
        let sheet = model(locale: Locale(identifier: locale))
        sheet.hoursText = text
        #expect(sheet.typedHours == hours)
        #expect(sheet.canDownload)
    }

    @Test(arguments: ["abc", "0", "-2", "", "  ", "0.0"])
    func invalidTextDisablesDownload(text: String) {
        let sheet = model()
        sheet.hoursText = text
        #expect(sheet.typedHours == nil)
        #expect(!sheet.canDownload)
        #expect(sheet.request() == nil)
    }

    /// Typing moves the slider, capped at its top, and leaves the text as typed.
    @Test func typingMovesTheSlider() {
        let sheet = model(Self.plan(rest: 100))
        sheet.hoursText = "7.5"
        #expect(sheet.sliderValue == 7.5)
        sheet.hoursText = "37"
        #expect(sheet.sliderValue == 20)
        #expect(sheet.hoursText == "37")
        #expect(sheet.typedHours == 37)
        #expect(!sheet.reachesEndOfBook)
        #expect(sheet.request()?.hours == 37)
    }

    /// More than the book has left is kept as typed; the value is the rest of the book.
    @Test(arguments: ["37.4", "500", "1e20", String(repeating: "9", count: 40), String(repeating: "9", count: 400)])
    func moreThanTheBookIsTheRestOfTheBook(text: String) {
        let sheet = model(Self.plan(rest: 37 + 1.0 / 3))
        sheet.hoursText = text
        #expect(sheet.hoursText == text)
        #expect(sheet.reachesEndOfBook)
        #expect(sheet.effectiveSeconds == (37 + 1.0 / 3) * 3600)
        #expect(sheet.sliderValue == 20)
        #expect(sheet.request()?.hours == nil)
    }

    /// Download while the field still has the focus: the text typed so far is used, not the
    /// last committed value (type "15", no Done, Download: 15 h, not the 5 h default).
    @Test func downloadReadsTheTypedText() {
        let sheet = model()
        #expect(sheet.hoursText == "5")
        sheet.hoursText = "15"
        let request = sheet.request()
        #expect(request?.hours == 15)
        #expect(request?.start == .listening)
    }

    @Test func restOfBookFillsTheValue() {
        let sheet = model(Self.plan(rest: 6.2))
        sheet.chooseRestOfBook()
        #expect(sheet.hoursText == "6.2")
        #expect(sheet.reachesEndOfBook)
        #expect(sheet.request()?.hours == nil)
    }

    // MARK: Remembered values

    @Test func theFirstValueIsFiveHoursThenTheLastOneCapped() {
        let defaults = freshDefaults()
        #expect(model(defaults: defaults).hoursText == "5")
        defaults.set(12.0, forKey: DownloadSheetModel.lastHoursKey)
        #expect(model(defaults: defaults).hoursText == "12")
        #expect(model(Self.plan(rest: 6.2), defaults: defaults).hoursText == "6.5")
        let sheet = model(defaults: defaults)
        sheet.hoursText = "7.5"
        _ = sheet.request()
        #expect(defaults.double(forKey: DownloadSheetModel.lastHoursKey) == 7.5)
        #expect(model(defaults: defaults).hoursText == "7.5")
    }

    /// Use Cellular Data: on the first time (owner, 2026-11-30), then the last choice.
    @Test func cellularIsOnFirstThenTheLastChoice() {
        let defaults = freshDefaults()
        let first = model(defaults: defaults)
        #expect(first.allowsCellular)
        first.allowsCellular = false
        #expect(first.request()?.allowsCellular == false)
        #expect(!model(defaults: defaults).allowsCellular)
        let flipped = model(defaults: defaults)
        flipped.allowsCellular = true
        _ = flipped.request()
        #expect(model(defaults: defaults).allowsCellular)
        let third = model(defaults: defaults)
        third.allowsCellular = false
        _ = third.request()
        #expect(!model(defaults: defaults).allowsCellular)
    }

    /// Test build 3 saved its untouched default (off) on every Download, under the old key:
    /// that is no choice, so the sheet never reads it and starts on (decision 35), and the
    /// launch drops it (`forgetBuildThreeChoice`).
    @Test func testBuildThreesSavedDefaultIsNotAChoice() {
        let defaults = freshDefaults()
        defaults.set(false, forKey: "downloads.lastAllowsCellular")
        #expect(model(defaults: defaults).allowsCellular)
        DownloadSheetModel.forgetBuildThreeChoice(in: defaults)
        #expect(defaults.object(forKey: "downloads.lastAllowsCellular") == nil)
        #expect(model(defaults: defaults).allowsCellular)
    }

    /// Only a change made in the sheet is saved: a Download with the switch as it opened
    /// writes nothing, so a later default still applies.
    @Test func anUntouchedSwitchSavesNothing() {
        let defaults = freshDefaults()
        _ = model(defaults: defaults).request()
        #expect(defaults.object(forKey: DownloadSheetModel.allowsCellularChoiceKey) == nil)
        let changed = model(defaults: defaults)
        changed.allowsCellular = false
        _ = changed.request()
        #expect(defaults.object(forKey: DownloadSheetModel.allowsCellularChoiceKey) as? Bool == false)
    }

    // MARK: The start

    @Test func bothPositionsGiveAMenuWithThePlansDefault() {
        let listening = Self.start(.listening, rest: 30, chapter: 11)
        let reading = Self.start(.reading, rest: 10, chapter: 40)
        let sheet = model(Self.plan(starts: [listening, reading], defaultStart: .reading))
        #expect(sheet.plan.starts.count == 2)
        #expect(sheet.start == .reading)
        #expect(sheet.sliderUpper == 10)
        sheet.hoursText = "15"
        #expect(sheet.reachesEndOfBook)
        sheet.start = .listening
        #expect(sheet.sliderUpper == 20)
        #expect(!sheet.reachesEndOfBook)
        #expect(sheet.request()?.start == .listening)
        #expect(sheet.request()?.hours == 15)
    }

    @Test func oneStartIsPlain() {
        let sheet = model(Self.plan(starts: [Self.start(.beginning, rest: 8)], defaultStart: .beginning))
        #expect(sheet.plan.starts.count == 1)
        #expect(sheet.start == .beginning)
    }

    // MARK: The estimate

    /// Every change asks for the fast estimate at once and the exact one after a rest.
    @Test func typingUpdatesTheEstimate() async {
        let asked = Recorder()
        let sheet = model(estimator: { plan, start, hours, exact in
            asked.append(hours, exact)
            return nil
        })
        sheet.hoursText = "2"
        try? await Task.sleep(for: .milliseconds(450))
        #expect(asked.calls.contains { $0.hours == 2 && !$0.exact })
        #expect(asked.calls.contains { $0.hours == 2 && $0.exact })
        sheet.hoursText = "abc"
        #expect(sheet.estimate == nil)
    }

    @MainActor
    final class Recorder {
        var calls: [(hours: Double?, exact: Bool)] = []
        func append(_ hours: Double?, _ exact: Bool) { calls.append((hours, exact)) }
    }
}
