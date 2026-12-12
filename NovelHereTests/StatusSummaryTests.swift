import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import Testing
import TTSControl
@testable import NovelHere

/// What PLAN 8's status intents say and return (`StatusSummary`).
@MainActor
struct StatusSummaryTests {
    private func status(
        chapterIndex: Int = 4, chapterTitle: String? = "第1章 开场", progress: Double = 0.034, chapterSecondsLeft: TimeInterval = 11 * 60 + 5,
        buffered: TimeInterval = 0, state: PlayState = .paused, activeConfigID: String? = nil, usage: UsageMeter? = nil
    ) -> ReadingStatus {
        ReadingStatus(
            bookID: "b", bookTitle: "故乡", author: "鲁迅", chapterTitle: chapterTitle, chapterIndex: chapterIndex,
            chapterCount: 576, bookProgress: progress, chapterSecondsLeft: chapterSecondsLeft,
            bookSecondsLeft: 3 * 3600 + 59, bufferedSecondsAhead: buffered, state: state, rate: 1.25,
            link: LinkStatus(activeConfigID: activeConfigID, outlook: activeConfigID == nil ? .unavailable(.noConfig) : .expected),
            usage: usage)
    }

    private func meter(used: Int, allowance: Int) -> UsageMeter {
        UsageMeter(
            id: "k", configIDs: ["c"], period: UsagePeriod.containing(Date(timeIntervalSince1970: 0), resetDay: 1),
            totals: UsageTotals(committed: used - 300, lost: 200, pending: 100), monthlyAllowance: allowance,
            hoursLeft: nil)
    }

    private func english(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "en_US")
        return String(localized: resource)
    }

    @Test func timeLeftIsWholeMinutesRoundedUp() {
        #expect(StatusSummary.wholeMinutes(roundingUp: 0) == .zero)
        #expect(StatusSummary.wholeMinutes(roundingUp: -3) == .zero)
        #expect(StatusSummary.wholeMinutes(roundingUp: .nan) == .zero)
        #expect(StatusSummary.wholeMinutes(roundingUp: 1) == .seconds(60))
        #expect(StatusSummary.wholeMinutes(roundingUp: 60) == .seconds(60))
        #expect(StatusSummary.wholeMinutes(roundingUp: 61) == .seconds(120))
    }

    @Test func theFiguresComeFromTheFacadesStatus() {
        let summary = StatusSummary(status(state: .onDeviceVoice))
        #expect(summary.bookTitle == "故乡")
        #expect(summary.chapter == ChapterNaming(index: 4, title: "第1章 开场"))
        #expect(summary.chapterTimeLeft == .seconds(12 * 60))
        #expect(summary.bookTimeLeft == .seconds(181 * 60))
        #expect(summary.isPlaying)
        #expect(summary.speed == 1.25)
        #expect(!StatusSummary(status(state: .paused)).isPlaying)
    }

    /// With the on-device voice reading, the cloud's buffer and usage say nothing about this
    /// listening and are left out.
    @Test func withoutACloudVoiceTheSentenceIsBookChapterProgressAndTimeLeft() {
        let summary = StatusSummary(status(buffered: 300, usage: meter(used: 1000, allowance: 500_000)))
        #expect(summary.cloud == nil)
        #expect(english(summary.sentence(in: Locale(identifier: "en_US")))
            == "You're at 第1章 开场 in 故乡, 3% through. About 12 minutes left in this chapter.")
    }

    /// The chapter is named by its title, never by its place among the book's files (the
    /// test book's 第1章 is its fifth); one without a title is "Chapter N", as the shelf says.
    @Test func theChapterIsSaidByItsTitle() {
        let untitled = StatusSummary(status(chapterIndex: 2, chapterTitle: nil))
        #expect(english(untitled.sentence(in: Locale(identifier: "en_US")))
            == "You're at Chapter 3 in 故乡, 3% through. About 12 minutes left in this chapter.")
    }

    @Test func withACloudVoiceTheBufferAndUsageAreSaidToo() {
        let summary = StatusSummary(status(buffered: 8 * 60 + 59, activeConfigID: "c", usage: meter(used: 60_000, allowance: 500_000)))
        let cloud = summary.cloud
        #expect(cloud?.bufferedAhead == .seconds(8 * 60))
        #expect(cloud?.charactersUsed == 60_000)
        #expect(cloud?.monthlyAllowance == 500_000)
        #expect(english(summary.sentence(in: Locale(identifier: "en_US")))
            == "You're at 第1章 开场 in 故乡, 3% through. About 12 minutes left in this chapter. 8 minutes of server audio is ready, and 12% of this month's allowance is used.")
    }

    @Test func withACloudVoiceButNoMeterOnlyTheBufferIsSaid() {
        let summary = StatusSummary(status(buffered: 120, activeConfigID: "c"))
        #expect(summary.cloud?.usedFraction == nil)
        #expect(english(summary.sentence(in: Locale(identifier: "en_US")))
            == "You're at 第1章 开场 in 故乡, 3% through. About 12 minutes left in this chapter. 2 minutes of server audio is ready.")
    }

    @Test func theStatusEntityCarriesTheFigures() {
        let summary = StatusSummary(status(buffered: 600, activeConfigID: "c", usage: meter(used: 1000, allowance: 2000)))
        let english = Locale(identifier: "en_US")
        let entity = ListeningStatusEntity(
            summary, book: BookEntity(id: "b", title: "故乡", author: "鲁迅", coverURL: nil), locale: english)
        #expect(entity.book?.id == "b")
        #expect(entity.chapterTitle == "第1章 开场")
        #expect(entity.chapterNumber == 1)
        #expect(entity.percentComplete == 3)
        #expect(entity.chapterTimeLeft == Measurement(value: 12, unit: .minutes))
        #expect(entity.cloudAudioReady == Measurement(value: 10, unit: .minutes))
        #expect(entity.charactersUsed == 1000)
        #expect(entity.monthlyAllowance == 2000)
        let local = ListeningStatusEntity(StatusSummary(status()), book: nil, locale: english)
        #expect(local.cloudAudioReady == nil)
        #expect(local.charactersUsed == nil)
        let volume = ListeningStatusEntity(StatusSummary(status(chapterIndex: 3, chapterTitle: "第一卷 《黄雀》")), book: nil, locale: english)
        #expect(volume.chapterNumber == nil)
    }
}

/// The figures are written in the request's language before they reach the dialog.
@MainActor
struct StatusFormattingTests {
    @Test func percentAndMinutesFollowTheLocale() {
        let chinese = Locale(identifier: "zh-Hans")
        #expect(StatusSummary.percent(0.034, in: Locale(identifier: "en_US")) == "3%")
        #expect(StatusSummary.minutes(.seconds(12 * 60), in: Locale(identifier: "en_US")) == "12 minutes")
        #expect(StatusSummary.minutes(.seconds(65 * 60), in: Locale(identifier: "en_US")) == "1 hour, 5 minutes")
        #expect(StatusSummary.minutes(.seconds(12 * 60), in: chinese).contains("12"))
        #expect(StatusSummary.minutes(.seconds(12 * 60), in: chinese).contains("分钟"))
    }
}
