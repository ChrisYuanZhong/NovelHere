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
    ///
    /// The wait for the chapter is published while the listener waits for it (`readChapter`):
    /// for the open they asked for; for the open nobody asked for, of a book the library
    /// replaced, only while the old text still plays.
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
            chapter = try await readChapter(bookID: bookID, index: place.chapter)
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
        heldTextAnchor = nil
        // Every start place is in stored coordinates (decision 121).
        let sentence = place.offset.flatMap { chapter.sentenceIndex(containingStored: $0) } ?? 0
        resetPlayback(at: SentencePosition(chapterIndex: chapter.index, sentenceIndex: sentence))
        if start == .resume || start == .readingProgress {
            // Only a book that has a listening position resumes one (decision 68).
            let resumedAt = place.isListeningPosition ? book?.storedPosition(of: playhead) : nil
            book?.resumedAt = resumedAt
        } else {
            // A place chosen (a chapter, a place in the text, the start): the listening
            // position at once, so the row, the library and a relaunch agree with what the
            // player and the reader show (decision 68).
            submitPosition()
        }
        isHandedOff = false
        hasEnded = false
        clearWaiting()
        speech.discardAhead()
        speech.nothingToSay = []
        clearRetune()
        notice = nil
        noticeDeadline = nil
        expiredNoticeID = nil
        seekGeneration &+= 1
        previousSentenceRequested = false
        stayed.reset(now: now)
        await refreshAudio(chapter: chapter.index)
        _ = lifecycle.handle(.open, now: now, keepReadySeconds: preferences.keepReadySeconds)
        // Only the active listening progress is on the lock screen (decisions 68, 91): a book
        // with no listening position, or one opened to read whose listening is not the one
        // listened to; what the book before it published goes, and a play shows it.
        showsNowPlaying = isOpenBookActive
        if !showsNowPlaying, publishedNowPlaying != nil {
            publishedNowPlaying = nil
            await dependencies.nowPlaying.clear()
        }
        refreshExpectedVoice()
        await publishNowPlaying(force: true)
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    /// The chapter `start` names and, for a place inside it, the offset in its STORED text
    /// (nil: the chapter's start; decision 121: a stored row, the reader's place and `.text`
    /// are all stored); and whether that is a listening position (`BookSession
    /// .hasListeningPosition`): every start but a resume with no listening position, which
    /// sits at the reading progress (decision 68: the reader's place in this book, else the
    /// stored reading position, else the first chapter to listen to), and `.readingProgress`,
    /// which sits there whatever listening position the book has.
    private func startPlace(
        for start: OpenPosition, in outline: BookOutline
    ) async throws(PlaybackError) -> (chapter: Int, offset: Int?, isListeningPosition: Bool) {
        guard !outline.chapters.isEmpty else { throw .bookUnavailable(.chapterOutOfRange(0)) }
        let chapters = outline.chapters.indices
        let first = outline.firstChapterToListen(skippingFrontMatter: preferences.skipsFrontMatter) ?? 0
        switch start {
        case .resume:
            guard let stored = try await storedPosition(bookID: outline.bookID) else {
                let place = await readingProgress(in: outline) ?? (first, nil)
                return (place.chapter, place.offset, false)
            }
            let place = Self.resumePlace(of: stored, in: outline) ?? (first, nil)
            return (place.chapter, place.offset, true)
        case .readingProgress:
            let place = await readingProgress(in: outline) ?? (first, nil)
            return (place.chapter, place.offset, false)
        case .chapterStart:
            let stored = try await storedPosition(bookID: outline.bookID)
            var place = stored.flatMap { Self.resumePlace(of: $0, in: outline) }
            if place == nil { place = await readingProgress(in: outline) }
            guard let place else { return (first, nil, true) }
            let position = TextPosition(chapterIndex: place.chapter, utf16Offset: place.offset ?? 0)
            if let entry = outline.pdfNavigation?.entry(at: position) {
                return (entry.chapterIndex, entry.utf16Offset, true)
            }
            return (place.chapter, nil, true)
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

    /// Where a book with no listening position sits once opened (decision 68): the reader's
    /// place in it (`setReadingPlace`), else its stored reading position, resolved as a
    /// listening one is; nil with neither (or a read that fails: the first chapter is then a
    /// harmless place, nothing being written for it). While a reader shows the book, a play
    /// and the reader's next rest then move it where the reader's Play would start (decision
    /// 118, `unheardStart`).
    private func readingProgress(in outline: BookOutline) async -> (chapter: Int, offset: Int?)? {
        if let place = readingPlace(of: outline.bookID), outline.chapters.indices.contains(place.chapterIndex) {
            return (place.chapterIndex, place.utf16Offset)
        }
        guard let reading = (try? await dependencies.positions.positions(bookID: outline.bookID))?.reading else {
            return nil
        }
        return Self.resumePlace(of: reading.stored, in: outline)
    }

    /// The newest listening position of a book: the one still on its way to the store, or
    /// the stored one; nil when the book has none, or Stop cleared it in this process (the
    /// writer's `.cleared`: not read from the store, where a pending or failed clear may still
    /// show it). A read that fails is `.bookUnavailable(.storage)`, not "none": the open would
    /// start at the book's start and the next boundary would write that over the position.
    func storedPosition(bookID: String) async throws(PlaybackError) -> StoredListeningPosition? {
        switch positionWriter.latest(bookID: bookID) {
        case .position(let latest)?: return latest
        case .cleared?: return nil
        case nil: break
        }
        do {
            return try await dependencies.positions.position(bookID: bookID)
        } catch {
            throw .bookUnavailable(.storage)
        }
    }
}
