import CoreModel
import Foundation
import ListeningCoordinator
import ListeningShared
import Storage
import TTSControl

/// What PLAN 8's `GetReadingStatus` says ("Audiobook where am I"): the book and chapter,
/// how far, the listening time left at the current speed, the buffer, the cloud's state and
/// this month's usage.
public struct ReadingStatus: Sendable, Equatable {
    public var bookID: String
    public var bookTitle: String
    public var author: String?
    public var chapterTitle: String?
    /// 0-based, of `chapterCount`.
    public var chapterIndex: Int
    public var chapterCount: Int
    /// The share of the book before the sentence being read, 0...1.
    public var bookProgress: Double
    /// Listening seconds at the current speed.
    public var chapterSecondsLeft: TimeInterval
    public var bookSecondsLeft: TimeInterval
    /// Cloud audio stored ahead of the playhead, in listening seconds.
    public var bufferedSecondsAhead: TimeInterval
    public var state: PlayState
    public var rate: Double
    public var link: LinkStatus
    /// The meter of the key the active config uses (else of the first key); nil without a
    /// config that has a key.
    public var usage: UsageMeter?

    public init(
        bookID: String, bookTitle: String, author: String?, chapterTitle: String?, chapterIndex: Int, chapterCount: Int,
        bookProgress: Double, chapterSecondsLeft: TimeInterval, bookSecondsLeft: TimeInterval,
        bufferedSecondsAhead: TimeInterval, state: PlayState, rate: Double, link: LinkStatus, usage: UsageMeter?
    ) {
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.author = author
        self.chapterTitle = chapterTitle
        self.chapterIndex = chapterIndex
        self.chapterCount = chapterCount
        self.bookProgress = bookProgress
        self.chapterSecondsLeft = chapterSecondsLeft
        self.bookSecondsLeft = bookSecondsLeft
        self.bufferedSecondsAhead = bufferedSecondsAhead
        self.state = state
        self.rate = rate
        self.link = link
        self.usage = usage
    }
}

// PLAN 8's intents that are not plain coordinator commands: `Navigate` by the step
// settings, `GetStatus`, `GetCurrentSentence`.
extension NovelHereServices {
    /// Siri's moves (`NavigateIntent`, from Siri, the Shortcuts app or the Action button):
    /// `PlaybackCoordinator.navigate` by Siri's steps (跳转步长 → Siri Only, requests-9).
    public func navigate(_ action: NavigateAction) async throws(PlaybackError) {
        try await coordinator.navigate(action, from: .siri)
    }

    /// Where listening is in the open book; nil when no book is open. A book with no
    /// listening position is first placed where a play would start (decision 68: where the
    /// reader showing it would start its own Play, decision 118, else the reader's place).
    public func readingStatus() async -> ReadingStatus? {
        await coordinator.placeAtReadingPlace()
        guard let progress = await coordinator.listeningProgress() else { return nil }
        let snapshot = coordinator.snapshot
        guard let book = snapshot.book, book.bookID == progress.bookID else { return nil }
        return ReadingStatus(
            bookID: book.bookID, bookTitle: book.title, author: book.author, chapterTitle: snapshot.chapterTitle,
            chapterIndex: progress.chapterIndex, chapterCount: book.chapterCount, bookProgress: progress.bookFraction,
            chapterSecondsLeft: progress.chapterSecondsLeft, bookSecondsLeft: progress.bookSecondsLeft,
            bufferedSecondsAhead: snapshot.buffer.storedAheadSeconds, state: snapshot.state, rate: snapshot.rate,
            link: snapshot.link, usage: await currentUsage(activeConfigID: snapshot.link.activeConfigID))
    }

    /// The sentence being read, or that play will start at; nil when no book is open. A book
    /// with no listening position is first placed where a play would start (decision 68: where
    /// the reader showing it would start its own Play, decision 118, else the reader's place).
    public func currentSentenceText() async -> String? {
        await coordinator.placeAtReadingPlace()
        return await coordinator.currentSentenceText()
    }

    /// This period's usage of the key the config uses, read once (as `usage()` shows it).
    private func currentUsage(activeConfigID: String?) async -> UsageMeter? {
        let configs = storedConfigs
        let keys = UsageKey.keys(of: configs)
        let now = environment.dates.now()
        var fold = UsageFold()
        fold.configs = configs
        for key in keys {
            let period = UsagePeriod.containing(now, resetDay: key.resetDay)
            let totals = await UsageKey.totals(
                UsageRecordKey(keyFingerprint: key.fingerprint, period: period), usage: database.usage,
                diagnostics: database.diagnostics)
            fold.figures[key] = await UsageFold.Figures(key, totals: totals ?? UsageTotals(), scheduler: scheduler)
        }
        let meters = fold.meters(now: now) ?? []
        return meters.first { meter in activeConfigID.map(meter.configIDs.contains) ?? false } ?? meters.first
    }
}
