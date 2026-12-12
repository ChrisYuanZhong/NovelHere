import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import TTSControl

/// What PLAN 8's status intents report, from the facade's `ReadingStatus`: the book, the
/// chapter, how far, the time left at the current speed, and, while a cloud voice is in
/// use, the buffer and this month's usage. `GetReadingStatus` says it as one short
/// sentence; `GetStatus` hands the figures to a shortcut.
nonisolated struct StatusSummary: Equatable {
    var bookTitle: String
    /// The chapter by its title and the number that title gives (`ChapterNaming`), not by its
    /// place in the book's files, which counts the cover and front matter.
    var chapter: ChapterNaming
    /// The share of the book before the sentence being read, 0...1.
    var bookFraction: Double
    /// Listening time at the current speed, in whole minutes (a part of one counts as one).
    var chapterTimeLeft: Duration
    var bookTimeLeft: Duration
    var isPlaying: Bool
    var speed: Double
    /// Nil while no cloud config is in use (the on-device voice reads): then nothing is
    /// buffered from the cloud and the usage says nothing about this listening.
    var cloud: Cloud?

    struct Cloud: Equatable {
        /// Cloud audio stored ahead of the playhead, in whole listening minutes (rounded down:
        /// what is surely there).
        var bufferedAhead: Duration
        /// Counted characters this month (received, lost and in flight, as 听书 counts
        /// them), and the allowance; nil when the key's meter is unknown.
        var charactersUsed: Int?
        var monthlyAllowance: Int?

        /// The share of the allowance used, 0...; nil without a meter or an allowance.
        var usedFraction: Double? {
            guard let charactersUsed, let monthlyAllowance, monthlyAllowance > 0 else { return nil }
            return Double(charactersUsed) / Double(monthlyAllowance)
        }
    }

    /// On the main actor for `AppModel.isAudible`, the app's one rule for "audio is heard".
    @MainActor
    init(_ status: ReadingStatus) {
        bookTitle = status.bookTitle
        chapter = ChapterNaming(index: status.chapterIndex, title: status.chapterTitle ?? "")
        bookFraction = min(max(status.bookProgress, 0), 1)
        chapterTimeLeft = Self.wholeMinutes(roundingUp: status.chapterSecondsLeft)
        bookTimeLeft = Self.wholeMinutes(roundingUp: status.bookSecondsLeft)
        isPlaying = AppModel.isAudible(status.state)
        speed = status.rate
        if status.link.activeConfigID != nil {
            let totals = status.usage?.totals
            cloud = Cloud(
                bufferedAhead: .seconds(Int(max(status.bufferedSecondsAhead, 0) / 60) * 60),
                charactersUsed: totals.map { $0.committed + $0.lost + $0.pending },
                monthlyAllowance: status.usage?.monthlyAllowance)
        }
    }

    /// The spoken answer to "Audiobook where am I" / "听书读到哪了": the chapter by its title
    /// ("第1章 开场"). The chapter's name, percentages and times are written out here, in the
    /// request's locale: a format style inside a
    /// `LocalizedStringResource` does not survive the trip to Siri or the Shortcuts app (the
    /// reply fails to decode there, measured on iOS 27.2), plain text does.
    func sentence(in locale: Locale) -> LocalizedStringResource {
        let name = chapter.spoken(in: locale)
        let progress = Self.percent(bookFraction, in: locale)
        let left = Self.minutes(chapterTimeLeft, in: locale)
        guard let cloud else {
            return "You're at \(name) in \(bookTitle), \(progress) through. About \(left) left in this chapter."
        }
        let buffered = Self.minutes(cloud.bufferedAhead, in: locale)
        guard let used = cloud.usedFraction.map({ Self.percent($0, in: locale) }) else {
            return "You're at \(name) in \(bookTitle), \(progress) through. About \(left) left in this chapter. \(buffered) of server audio is ready."
        }
        return "You're at \(name) in \(bookTitle), \(progress) through. About \(left) left in this chapter. \(buffered) of server audio is ready, and \(used) of this month's allowance is used."
    }

    /// "3%", whole percent.
    static func percent(_ fraction: Double, in locale: Locale) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    /// "12 minutes", "1 hour, 5 minutes" / "12分钟".
    static func minutes(_ duration: Duration, in locale: Locale) -> String {
        duration.formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(locale))
    }

    /// At least a minute while anything is left, so "about 0 minutes" is never said of a
    /// chapter that is still playing.
    static func wholeMinutes(roundingUp seconds: TimeInterval) -> Duration {
        guard seconds.isFinite, seconds > 0 else { return .zero }
        return .seconds(Int((seconds / 60).rounded(.up)) * 60)
    }
}
