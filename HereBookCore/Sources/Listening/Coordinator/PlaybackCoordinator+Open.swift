import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// Opening a book: where it starts, read before the open book is let go (PLAN 4.1, 7).
extension PlaybackCoordinator {
    /// Reads everything the new book starts from before it lets go of the open one, so an
    /// open that fails (a book that cannot be read, a listening position that cannot) leaves
    /// playback as it was and writes nothing over a stored position.
    func performOpen(bookID: String, at start: OpenPosition) async throws(PlaybackError) {
        let outline: BookOutline
        do throws(BookTextError) {
            outline = try await dependencies.bookText.outline(bookID: bookID)
        } catch {
            throw .bookUnavailable(error)
        }
        let place = try await startPlace(for: start, in: outline)
        let chapter: PreparedChapter
        do throws(BookTextError) {
            chapter = try await dependencies.bookText.chapter(bookID: bookID, index: place.chapter)
        } catch {
            throw .bookUnavailable(error)
        }
        // A refused resume of the book that was open is let go (also when the library
        // replaced the book, which is no command).
        await cancelActivationRetry()
        await cancelFade()
        // Opening never plays (PLAN 7), also when an interruption that stopped the open book
        // ends: an open during it counts as a pause the user asked for.
        switch lifecycle.phase {
        case .playing, .interrupted: await enterPausePath()
        case .idle, .stopped, .pausedReady, .pausedCold: break
        }
        if book != nil {
            submitPositionIfMoved()
            await dropQueue()
        }
        var session = BookSession(outline: outline)
        session.chapters[chapter.index] = chapter
        session.hasListeningPosition = place.isListeningPosition
        book = session
        let sentence = place.offset.flatMap { chapter.sentenceIndex(containing: $0) } ?? 0
        resetPlayback(at: SentencePosition(chapterIndex: chapter.index, sentenceIndex: sentence))
        if start == .resume {
            let resumedAt = book?.storedPosition(of: playhead)
            book?.resumedAt = resumedAt
        }
        isHandedOff = false
        hasEnded = false
        clearWaiting()
        speech.discardAhead()
        speech.nothingToSay = []
        clearRetune()
        notice = nil
        noticeDeadline = nil
        seekGeneration &+= 1
        previousSentenceRequested = false
        stayed.reset(now: now)
        await refreshAudio(chapter: chapter.index)
        _ = lifecycle.handle(.open, now: now, keepReadySeconds: preferences.keepReadySeconds)
        showsNowPlaying = true
        refreshExpectedVoice()
        await publishNowPlaying(force: true)
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    /// The chapter `start` names and, for a place inside it, the display-text offset (nil:
    /// the chapter's start); and whether that is a listening position (`BookSession
    /// .hasListeningPosition`): every start but a resume with nothing stored.
    private func startPlace(
        for start: OpenPosition, in outline: BookOutline
    ) async throws(PlaybackError) -> (chapter: Int, offset: Int?, isListeningPosition: Bool) {
        guard !outline.chapters.isEmpty else { throw .bookUnavailable(.chapterOutOfRange(0)) }
        let chapters = outline.chapters.indices
        let first = outline.firstChapterToListen(skippingFrontMatter: preferences.skipsFrontMatter) ?? 0
        switch start {
        case .resume:
            guard let stored = try await storedPosition(bookID: outline.bookID) else { return (first, nil, false) }
            let place = Self.resumePlace(of: stored, in: outline) ?? (first, nil)
            return (place.chapter, place.offset, true)
        case .chapterStart:
            let stored = try await storedPosition(bookID: outline.bookID)
            return (stored.flatMap { Self.resumePlace(of: $0, in: outline)?.chapter } ?? first, nil, true)
        case .bookStart:
            return (first, nil, true)
        case .chapter(let index):
            guard chapters.contains(index) else { throw .bookUnavailable(.chapterOutOfRange(index)) }
            return (index, nil, true)
        case .text(let position):
            guard chapters.contains(position.chapterIndex) else {
                throw .bookUnavailable(.chapterOutOfRange(position.chapterIndex))
            }
            return (position.chapterIndex, position.utf16Offset, true)
        }
    }

    /// Where a stored position resumes after the book may have been re-imported (PLAN 4.1:
    /// a position carries the hash of the chapter text it points into): in its chapter when
    /// that still has the text; else in the one chapter that has it now, at the same offset
    /// (a chapter added in front moved it; the position writer may still hold the index from
    /// before); else at the start of its chapter, whose text changed. Nil when its index is
    /// not in the book any more and no chapter has its text.
    static func resumePlace(
        of stored: StoredListeningPosition, in outline: BookOutline
    ) -> (chapter: Int, offset: Int?)? {
        let index = stored.position.chapterIndex
        let indexHolds = outline.chapters.indices.contains(index)
        if indexHolds, outline.chapters[index].textHash == stored.chapterTextHash {
            return (index, stored.position.utf16Offset)
        }
        let same = outline.chapters.filter { $0.textHash == stored.chapterTextHash }
        if same.count == 1 { return (same[0].index, stored.position.utf16Offset) }
        return indexHolds ? (index, nil) : nil
    }

    /// The newest listening position of a book: the one still on its way to the store, or
    /// the stored one; nil when the book has none. A read that fails is
    /// `.bookUnavailable(.storage)`, not "none": the open would start at the book's start
    /// and the next boundary would write that over the position.
    func storedPosition(bookID: String) async throws(PlaybackError) -> StoredListeningPosition? {
        if let latest = positionWriter.latest(bookID: bookID) { return latest }
        do {
            return try await dependencies.positions.position(bookID: bookID)
        } catch {
            throw .bookUnavailable(.storage)
        }
    }
}
