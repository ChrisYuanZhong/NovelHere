import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

/// design-3 §3.2, §3.5, §4.2: hours to characters, the walk, the slider, typed values,
/// the exact end and top-up.
@Suite struct DownloadRangeTests {
    /// Front matter (1,000), then chapters of 10,000, 20,000 and 5,000 display units, each
    /// opening with a 10-unit heading.
    private func book(titles: Bool = true, skipFrontMatter: Bool = true, ratio: Double = 1) -> DownloadBook {
        DownloadBook(
            chapters: [
                .init(index: 0, utf16Length: 1_000, isFrontMatter: true),
                .init(index: 1, utf16Length: 10_000, titleUTF16Length: 10),
                .init(index: 2, utf16Length: 20_000, titleUTF16Length: 10),
                .init(index: 3, utf16Length: 5_000, titleUTF16Length: 10),
            ],
            speaksChapterTitles: titles, skipsFrontMatter: skipFrontMatter, ttsPerDisplayUnit: ratio)
    }

    private let pace = DownloadPace(secondsPerCharacter: 0.2, source: .cjkSeed, speed: 1)

    private func at(_ chapter: Int, _ offset: Int) -> TextPosition {
        TextPosition(chapterIndex: chapter, utf16Offset: offset)
    }

    @Test func hoursToCharactersAtTheSpeedAndPace() {
        #expect(pace.characters(forListeningSeconds: 3_600) == 18_000)
        let fast = DownloadPace(secondsPerCharacter: 0.2, source: .cjkSeed, speed: 1.25)
        #expect(fast.characters(forListeningSeconds: 3_600) == 22_500)
        #expect(fast.listeningSeconds(forCharacters: 22_500) == 3_600)
        let latin = DownloadPace.choose(measuredSecondsPerCharacter: nil, measuredCharacters: 0, script: .other, speed: 1)
        #expect(latin.secondsPerCharacter == 0.065)
        #expect(abs(latin.characters(forListeningSeconds: 3_600) - 55_384.6) < 0.1)
        // The measured pace counts only for CJK books with 200 characters measured.
        #expect(DownloadPace.choose(measuredSecondsPerCharacter: 0.21, measuredCharacters: 200, script: .cjk, speed: 1).source == .measured)
        #expect(DownloadPace.choose(measuredSecondsPerCharacter: 0.21, measuredCharacters: 199, script: .cjk, speed: 1).source == .cjkSeed)
        #expect(DownloadPace.choose(measuredSecondsPerCharacter: 0.21, measuredCharacters: 199, script: .cjk, speed: 1).secondsPerCharacter == 0.2)
    }

    @Test func scriptFromTheBookLanguageOrItsText() {
        #expect(DownloadPace.Script(bookLanguage: "zh-Hans") == .cjk)
        #expect(DownloadPace.Script(bookLanguage: "zh_CN") == .cjk)
        #expect(DownloadPace.Script(bookLanguage: "ja") == .cjk)
        #expect(DownloadPace.Script(bookLanguage: "yue-Hant") == .cjk)
        #expect(DownloadPace.Script(bookLanguage: "zho") == .cjk)
        #expect(DownloadPace.Script(bookLanguage: "kor") == .korean)
        // Any other tag, "und" or a wrong one, leaves it to the text.
        #expect(DownloadPace.Script(bookLanguage: "en-US") == nil)
        #expect(DownloadPace.Script(bookLanguage: "und") == nil)
        #expect(DownloadPace.Script(bookLanguage: nil) == nil)
        #expect(DownloadPace.Script(bookLanguage: " ") == nil)
        #expect(DownloadPace.Script.detect(in: "第一章 天才俱乐部 Chapter 1") == .cjk)
        #expect(DownloadPace.Script.detect(in: "天才 Chapter One") == .other)
        #expect(DownloadPace.Script.detect(in: "The quick brown fox") == .other)
        #expect(DownloadPace.Script.detect(in: "123 …") == .other)
    }

    /// Korean is read at the CJK seed, not the Latin one, and still called an estimate.
    @Test func koreanGetsTheCJKSeedAsAnEstimate() {
        #expect(DownloadPace.Script(bookLanguage: "ko") == .korean)
        #expect(DownloadPace.Script(bookLanguage: "ko-KR") == .korean)
        #expect(DownloadPace.Script.detect(in: "제1장 천재 클럽의 시작 Chapter 1") == .korean)
        #expect(DownloadPace.Script.detect(in: "ㄱㄴㄷ 한국어") == .korean)
        #expect(DownloadPace.Script.detect(in: "第一章 天才 클럽") == .cjk)
        #expect(DownloadPace.Script.detect(in: "천재 Chapter One") == .other)
        let korean = DownloadPace.choose(measuredSecondsPerCharacter: 0.21, measuredCharacters: 5_000, script: .korean, speed: 1)
        #expect(korean.source == .koreanSeed)
        #expect(korean.secondsPerCharacter == SynthesisSeeds.audioSecondsPerCharacter)
        #expect(korean.source.isEstimated)
        #expect(DownloadPace.Source.otherSeed.isEstimated)
        #expect(!DownloadPace.Source.cjkSeed.isEstimated && !DownloadPace.Source.measured.isEstimated)
    }

    @Test func aFixedSpeedVoiceIsMadeAtOneX() {
        let azure = 0.5...2.0
        #expect(DownloadPace.speed(setting: 1.5, isFixedSpeed: true, range: azure) == 1)
        #expect(DownloadPace.speed(setting: 1.333, isFixedSpeed: false, range: azure) == 1.35)
        #expect(DownloadPace.speed(setting: 3, isFixedSpeed: false, range: azure) == 2)
        #expect(DownloadPace.speed(setting: .nan, isFixedSpeed: false, range: azure) == 1)
        let fixed = DownloadPace(
            secondsPerCharacter: 0.2, source: .cjkSeed, speed: DownloadPace.speed(setting: 1.5, isFixedSpeed: true, range: azure))
        let range = DownloadRange.walk(from: at(1, 0), hours: 1, book: book(), pace: fixed)
        #expect(range?.ttsCharacters == 18_000)
    }

    /// A download is made within its voice's range: an OpenAI-compatible voice's 0.25x-4x.
    @Test func theSpeedIsHeldToTheVoicesRange() {
        let openAI = 0.25...4.0
        #expect(DownloadPace.speed(setting: 3, isFixedSpeed: false, range: openAI) == 3)
        #expect(DownloadPace.speed(setting: 3.333, isFixedSpeed: false, range: openAI) == 3.35)
        #expect(DownloadPace.speed(setting: 5, isFixedSpeed: false, range: openAI) == 4)
        #expect(DownloadPace.speed(setting: 0.1, isFixedSpeed: false, range: openAI) == 0.25)
        #expect(DownloadPace.speed(setting: 3, isFixedSpeed: true, range: openAI) == 1)
    }

    @Test func theWalkGoesThroughChaptersInListeningOrder() throws {
        let range = try #require(DownloadRange.walk(from: at(1, 0), hours: 1, book: book(), pace: pace))
        #expect(range.start == at(1, 0))
        #expect(range.end == at(2, 8_000))
        #expect(range.ttsCharacters == 18_000)
        #expect(!range.reachesEndOfBook)

        // Front matter is passed over when skipped, and counted when not.
        let skipping = try #require(DownloadRange.walk(from: at(0, 0), hours: 1, book: book(), pace: pace))
        #expect(skipping.end == at(2, 7_000))
        let notSkipping = try #require(DownloadRange.walk(
            from: at(3, 0), hours: 0.5, book: book(skipFrontMatter: false), pace: pace))
        #expect(notSkipping.end == at(3, 5_000))
        #expect(notSkipping.reachesEndOfBook)
    }

    @Test func aStartMidChapterAndTheTitles() throws {
        let mid = try #require(DownloadRange.walk(from: at(1, 5_000), hours: 1, book: book(), pace: pace))
        #expect(mid.end == at(2, 13_000))
        // Without spoken titles, chapters entered at offset 0 lose their 10-unit heading; a
        // start past the heading loses nothing.
        let silent = book(titles: false)
        #expect(silent.charactersToEnd(from: at(1, 0)) == 9_990 + 19_990 + 4_990)
        let fromStart = try #require(DownloadRange.walk(from: at(1, 0), hours: 1, book: silent, pace: pace))
        #expect(fromStart.end == at(2, 8_020))
        let fromMiddle = try #require(DownloadRange.walk(from: at(1, 5_000), hours: 1, book: silent, pace: pace))
        #expect(fromMiddle.end == at(2, 13_010))
        // Inside the heading of the start chapter.
        #expect(silent.charactersToEnd(from: at(3, 5)) == 4_990)
    }

    @Test func theDisplayRatioLengthensTheRange() throws {
        let range = try #require(DownloadRange.walk(from: at(1, 0), hours: 1, book: book(ratio: 0.9), pace: pace))
        #expect(range.end == at(2, 10_000))
        #expect(range.ttsCharacters == 18_000)
    }

    @Test func theRangeStopsAtTheEndOfTheBook() throws {
        let rest = book().charactersToEnd(from: at(1, 0))
        #expect(rest == 35_000)
        for hours: Double? in [nil, 100, 1_000, 1e20, .infinity] {
            let range = try #require(DownloadRange.walk(from: at(1, 0), hours: hours, book: book(), pace: pace))
            #expect(range.end == at(3, 5_000))
            #expect(range.reachesEndOfBook)
            #expect(range.ttsCharacters == 35_000)
        }
        // NaN, zero and negative hours are invalid.
        for hours in [Double.nan, 0, -1] {
            #expect(DownloadRange.walk(from: at(1, 0), hours: hours, book: book(), pace: pace) == nil)
        }
        // Nothing left: at the very end.
        #expect(DownloadRange.walk(from: at(3, 5_000), hours: 1, book: book(), pace: pace) == nil)
        #expect(DownloadRange.walk(from: at(9, 0), hours: 1, book: book(), pace: pace) == nil)
    }

    @Test func extremeTypedValuesNeverTrap() throws {
        let english = Locale(identifier: "en_US")
        let fortyDigits = String(repeating: "9", count: 40)
        let fourHundredDigits = String(repeating: "9", count: 400)
        for text in [fortyDigits, fourHundredDigits] {
            let hours = try #require(DownloadRange.typedHours(text, locale: english))
            #expect(hours > 20)
            let range = try #require(DownloadRange.walk(from: at(1, 0), hours: hours, book: book(), pace: pace))
            #expect(range.ttsCharacters == 35_000)
            #expect(DownloadRange.effectiveSeconds(hours: hours, restOfBookSeconds: 7_000) == 7_000)
        }
        #expect(DownloadRange.effectiveSeconds(hours: .infinity, restOfBookSeconds: 7_000) == 7_000)
        #expect(DownloadRange.effectiveSeconds(hours: .nan, restOfBookSeconds: 7_000) == nil)
        #expect(DownloadRange.effectiveSeconds(hours: nil, restOfBookSeconds: 7_000) == 7_000)
        #expect(DownloadRange.effectiveSeconds(hours: 1, restOfBookSeconds: 7_000) == 3_600)
        #expect(DownloadRange.effectiveSeconds(hours: 1, restOfBookSeconds: .infinity) == 0)
    }

    @Test func typedHoursFollowTheRegionsNumberFormat() {
        let us = Locale(identifier: "en_US")
        let france = Locale(identifier: "fr_FR")
        let china = Locale(identifier: "zh_Hans_CN")
        #expect(DownloadRange.typedHours("1.5", locale: us) == 1.5)
        #expect(DownloadRange.typedHours("1,5", locale: france) == 1.5)
        #expect(DownloadRange.typedHours("1.5", locale: china) == 1.5)
        #expect(DownloadRange.typedHours(" 15 ", locale: us) == 15)
        #expect(DownloadRange.typedHours("1.26", locale: us) == 1.3)
        #expect(DownloadRange.typedHours("0.01", locale: us) == 0.1)
        for invalid in ["", "abc", "0", "-2", "NaN", "½", "²", "二"] {
            #expect(DownloadRange.typedHours(invalid, locale: us) == nil)
        }
    }

    @Test func theSliderNeverRunsPastTheBook() {
        #expect(DownloadRange.sliderUpperBound(restOfBookSeconds: 37.33 * 3600) == 20)
        #expect(DownloadRange.sliderUpperBound(restOfBookSeconds: 6.2 * 3600) == 6.5)
        #expect(DownloadRange.sliderUpperBound(restOfBookSeconds: 0.6 * 3600) == 1)
        // Half an hour or less left: no slider.
        #expect(DownloadRange.sliderUpperBound(restOfBookSeconds: 0.5 * 3600) == nil)
        #expect(DownloadRange.sliderUpperBound(restOfBookSeconds: 28 * 60) == nil)
        #expect(DownloadRange.sliderUpperBound(restOfBookSeconds: 0) == nil)
        #expect(DownloadRange.sliderUpperBound(restOfBookSeconds: .infinity) == nil)
        #expect(DownloadRange.sliderHours(3.3, upper: 20) == 3.5)
        #expect(DownloadRange.sliderHours(0.1, upper: 20) == 0.5)
        #expect(DownloadRange.sliderHours(25, upper: 6.5) == 6.5)
        #expect(DownloadRange.sliderHours(.infinity, upper: 6.5) == 6.5)
    }

    @Test func theExactEndIsASentenceEnd() {
        let sentences = (0..<200).map { DownloadRange.Sentence(utf16Range: $0 * 150..<($0 + 1) * 150, ttsCharacters: 150) }
        let exact = DownloadRange.exactEnd(sentences: sentences, entryOffset: 0, wantedInChapter: 8_000)
        #expect(exact.endOffset == 8_100)
        #expect(exact.ttsCharacters == 8_100)
        // From a start inside the chapter, and with skipped sentences.
        var skipping = sentences
        skipping[10].ttsCharacters = 0
        let fromMiddle = DownloadRange.exactEnd(sentences: skipping, entryOffset: 1_500, wantedInChapter: 300)
        #expect(fromMiddle.endOffset == 1_950)
        // Wanting more than the chapter has: its last sentence end.
        #expect(DownloadRange.exactEnd(sentences: sentences, entryOffset: 0, wantedInChapter: 1_000_000).endOffset == 30_000)
    }

    @Test func topUpExtendsByTheShortfallAtMostTwice() {
        // 1 hour asked, 56 min 40 s stored from 18,000 characters: 94%.
        let decision = DownloadTopUp.decision(
            requestedSeconds: 3_600, storedSeconds: 3_400, storedCharacters: 18_000, topUps: 0,
            reachesEndOfBook: false, restCharacters: 10_000)
        #expect(decision == .extend(characters: 1_059))
        // At 98% or more it finishes.
        #expect(DownloadTopUp.decision(
            requestedSeconds: 3_600, storedSeconds: 3_528, storedCharacters: 18_000, topUps: 0, reachesEndOfBook: false,
            restCharacters: 10_000) == .finish)
        // Two steps at most; never past the book; never at its end; never for the rest of the book.
        #expect(DownloadTopUp.decision(
            requestedSeconds: 3_600, storedSeconds: 3_400, storedCharacters: 18_000, topUps: 2, reachesEndOfBook: false,
            restCharacters: 10_000) == .finish)
        #expect(DownloadTopUp.decision(
            requestedSeconds: 3_600, storedSeconds: 3_400, storedCharacters: 18_000, topUps: 1, reachesEndOfBook: false,
            restCharacters: 500) == .extend(characters: 500))
        #expect(DownloadTopUp.decision(
            requestedSeconds: 3_600, storedSeconds: 3_400, storedCharacters: 18_000, topUps: 0, reachesEndOfBook: true,
            restCharacters: 10_000) == .finish)
        #expect(DownloadTopUp.decision(
            requestedSeconds: nil, storedSeconds: 3_400, storedCharacters: 18_000, topUps: 0, reachesEndOfBook: false,
            restCharacters: 10_000) == .finish)
        #expect(DownloadTopUp.decision(
            requestedSeconds: 3_600, storedSeconds: 0, storedCharacters: 0, topUps: 0, reachesEndOfBook: false,
            restCharacters: 10_000) == .finish)
    }
}
