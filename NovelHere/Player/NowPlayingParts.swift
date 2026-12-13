import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Observation
import SwiftUI

/// The snapshot (`AppModel.nowPlaying`) in parts that are observed one by one, each assigned
/// only when it changes. The coordinator publishes a snapshot after every scheduler event,
/// about once a second while playing (the buffer moves), and at every sentence; a view that
/// reads one part follows that part only: the root and the mini player follow the book and
/// the state, not the buffer.
@Observable
final class NowPlayingParts {
    /// The speed control's values (requests-6 decision 49): the speed of the voice playing
    /// now or the current voice while paused, whose it is, every voice's own, and what the
    /// voice in use can make.
    struct Speed: Equatable {
        var rate = PlaybackRate.normal
        var voice: SpeedVoice?
        var speeds = VoiceSpeeds()
        var support = SpeedSupport.full
    }

    /// Where listening is in the open book: the sentence read aloud, or where it resumes
    /// (`NowPlayingSnapshot.sentence`), and whether the book has a listening position
    /// (`hasListeningPosition`). The reader marks and follows it, so it changes at each
    /// sentence, not with the buffer or the clock.
    struct Listening: Equatable {
        var sentence: HighlightedSentence?
        var hasPosition = false
    }

    /// The chapter clock (PLAN 6.9 "Book time"): book time at 1x as the coordinator last
    /// published it, the speed it moves on at while audio plays, and when it was received.
    struct Timing: Equatable {
        var elapsed: TimeInterval = 0
        var duration: TimeInterval?
        /// The speed of the audio heard (`NowPlayingSnapshot.audibleSpeed`).
        var speed = PlaybackRate.normal
        var isAdvancing = false
        /// When the elapsed time, the speed or the state last changed.
        var received = Date.distantPast

        /// The elapsed time at `date`: moved on from `elapsed` at `speed` while audio plays
        /// (the coordinator publishes it at sentence boundaries, seconds apart), at most the
        /// duration.
        func elapsed(at date: Date) -> TimeInterval {
            var elapsed = elapsed
            if isAdvancing { elapsed += max(date.timeIntervalSince(received), 0) * speed }
            if let duration { elapsed = min(elapsed, duration) }
            return elapsed
        }
    }

    private(set) var book: OpenBook?
    private(set) var chapterIndex: Int?
    private(set) var chapterTitle: String?
    /// The sentence read aloud, or where play resumes, on one line: the full player's fake
    /// lyric under the chapter (decision 75). Changes at each sentence.
    private(set) var sentenceText: String?
    /// The line of `sentenceText` being read: what the compact header shows of a long one,
    /// a line at a time (`LyricLines`).
    private(set) var sentenceLine: String?
    private(set) var state = PlayState.idle
    private(set) var listening = Listening()
    private(set) var voice: VoiceInUse?
    private(set) var speed = Speed()
    private(set) var timing = Timing()
    private(set) var buffer = BufferLevel.empty
    private(set) var link = LinkStatus.initial
    /// A minutes sleep timer's time on the wall clock: counting down to when it ends, or
    /// held at its time left (Count Only Listening Time while nothing is heard, decision 119).
    enum SleepTimerClock: Equatable {
        case counting(until: Date)
        case held(secondsLeft: TimeInterval)
    }

    /// The sleep timer's setting and the chapter ends left; the minutes' time left is
    /// `sleepTimerClock` (`secondsLeft` is always nil here, `isCounting` always true).
    private(set) var sleepTimer: SleepTimerStatus?
    /// A minutes sleep timer's time: while it counts, when it ends on the wall clock, the
    /// snapshot's seconds left counted from when it arrived. Snapshots come at changes only,
    /// so while paused the figure in the last one can be long out of date; this stays right.
    /// Moved only when the deadline moves by more than a second, so the countdown is not
    /// rebuilt at every snapshot. While held, the seconds left as they stand.
    private(set) var sleepTimerClock: SleepTimerClock?
    private(set) var lastError: PlaybackError?
    private(set) var source: PlayingSource?
    private(set) var notice: SourceNotice?
    /// The notice whose time ran out while still true (`NowPlayingSnapshot.expiredNoticeID`).
    private(set) var expiredNoticeID: UInt64?
    /// The open book has a listening position (its listening progress): the players' Stop
    /// shows (decision 68).
    private(set) var hasListeningPosition = false
    /// The open book is being listened to: its listening is the active listening progress
    /// (decision 91), audio for it is heard or on its way, or it has just ended (the players
    /// show it finished). The mini player and 听书's card show only then (decision 68): not
    /// for a book stopped, or only opened to read.
    private(set) var isListened = false
    /// The book whose listening is the active listening progress (decision 91): what the
    /// reader's Play, Pause and Stop act on in any book. Nil when none is.
    private(set) var activeBookID: String?
    /// The chapter the listener waits to hear something from
    /// (`NowPlayingSnapshot.chapterWait`): of the open book, or of one being opened. The
    /// coordinator sets it only for a read somebody waits for (an open, a play, a move, the
    /// next chapter while playing), so the players show it as it comes, with no check of
    /// their own for a command under way.
    private(set) var chapterWait: ChapterWait?
    /// `chapterWait` when it is the open book's: what the players, which show that book,
    /// say in place of the play state (`PlayerStateText.word`).
    var openBookWait: ChapterWait? {
        guard let chapterWait, chapterWait.bookID == book?.bookID else { return nil }
        return chapterWait
    }
    /// What the players say of the wait now (`PlayerStateText.waitWord`); nil with no wait
    /// of the open book's, and for a short one while audio is heard.
    var waitWord: String? {
        openBookWait.flatMap { PlayerStateText.waitWord($0, state: state) }
    }
    /// The error the players show: `lastError`, but not while they word a wait. The error
    /// is of a command before the one that waits now (it stays until a command succeeds),
    /// and most often says the very thing the wait does: that the chapter's replacements
    /// are not done. What the wait ends in says the rest: a failure brings its own error,
    /// and with no command an error from before shows again.
    var shownError: PlaybackError? {
        waitWord == nil ? lastError : nil
    }

    /// How far the deadline may drift (the snapshot's delivery delay) before it is moved.
    static let deadlineTolerance: TimeInterval = 1

    /// Takes a snapshot received at `now`.
    func update(_ snapshot: NowPlayingSnapshot, now: Date = .now) {
        set(\.book, snapshot.book)
        set(\.chapterIndex, snapshot.chapterIndex)
        set(\.chapterTitle, snapshot.chapterTitle)
        set(\.sentenceText, snapshot.sentenceText)
        set(\.sentenceLine, snapshot.sentenceLine)
        set(\.state, snapshot.state)
        set(\.listening, Listening(sentence: snapshot.sentence, hasPosition: snapshot.hasListeningPosition))
        set(\.voice, snapshot.voice)
        set(\.speed, Speed(
            rate: snapshot.rate, voice: snapshot.speedVoice, speeds: snapshot.speeds, support: snapshot.speedSupport))
        var timing = timing
        let isAdvancing = snapshot.state == .playing || snapshot.state == .onDeviceVoice
        if snapshot.chapterElapsedSeconds != timing.elapsed || snapshot.audibleSpeed != timing.speed
            || isAdvancing != timing.isAdvancing {
            timing.elapsed = snapshot.chapterElapsedSeconds
            timing.speed = snapshot.audibleSpeed
            timing.isAdvancing = isAdvancing
            timing.received = now
        }
        timing.duration = snapshot.chapterDurationSeconds
        set(\.timing, timing)
        set(\.buffer, snapshot.buffer)
        set(\.link, snapshot.link)
        set(\.sleepTimer, snapshot.sleepTimer.map {
            SleepTimerStatus(setting: $0.setting, chapterEndsLeft: $0.chapterEndsLeft)
        })
        let clock = snapshot.sleepTimer.flatMap { status in
            status.secondsLeft.map { left in
                status.isCounting ? SleepTimerClock.counting(until: now.addingTimeInterval(left)) : .held(secondsLeft: left)
            }
        }
        if case .counting(let deadline)? = clock, case .counting(let current)? = sleepTimerClock,
           abs(deadline.timeIntervalSince(current)) <= Self.deadlineTolerance {
            // The same deadline, late by the delivery delay.
        } else {
            set(\.sleepTimerClock, clock)
        }
        if let error = snapshot.lastError, error != lastError {
            // The message shows away from the control that failed (under the full player's
            // controls, in the mini player's second line): VoiceOver hears each new failure
            // once, here.
            AccessibilityNotification.Announcement(error.message).post()
        }
        set(\.lastError, snapshot.lastError)
        set(\.source, snapshot.source)
        set(\.notice, snapshot.notice)
        set(\.expiredNoticeID, snapshot.expiredNoticeID)
        let hasPosition = snapshot.book != nil && snapshot.hasListeningPosition
        set(\.hasListeningPosition, hasPosition)
        let isActive = snapshot.book != nil && snapshot.book?.bookID == snapshot.activeBookID
        set(\.isListened, isActive || (snapshot.book != nil && (AppModel.isAudible(snapshot.state) || snapshot.state == .ended)))
        set(\.activeBookID, snapshot.activeBookID)
        set(\.chapterWait, snapshot.chapterWait)
    }

    /// Assigns only a new value, so observers of an unchanged part are not told.
    private func set<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<NowPlayingParts, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
}
