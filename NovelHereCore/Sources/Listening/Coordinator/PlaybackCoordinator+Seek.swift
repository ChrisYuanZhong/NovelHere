import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// Seeks, taps and track steps (PLAN 6.9, 6.11), and the remote previous / next they back.
extension PlaybackCoordinator {
    /// `SeekUnits` gives a sentence start; audio is entered only where a unit begins (PLAN
    /// 6.4 rule 3), so the seek lands at the start of the unit that holds it, or for a seek
    /// forward at the start of the next unit: a forward seek lands after the sentence
    /// playing. Sentence steps count units: each step goes from the unit the last one
    /// landed on.
    func performSeek(_ request: SeekRequest) async throws(PlaybackError) {
        guard book != nil else { throw .noBookOpen }
        // The steps count from the playhead's sentence, so its chapter is read first when a
        // change of the book's rules let go of it. That also places a playhead the change
        // left counting in the old sentences (`placeTextAnchor(in:)`, decision 121). A
        // chapter that still cannot be read leaves the playhead as it is.
        _ = await preparedChapter(playhead.chapterIndex)
        // A book with no listening position sits where the reader is (decision 68, C13): a
        // step or a chapter button moves from the place read to, wherever the reader went
        // since the playhead was last put there.
        await performPlaceAtReadingPlace()
        if request.unit == .chapter, request.amount != 0, let navigation = book?.outline.pdfNavigation,
           let place = book?.storedPosition(of: playhead)?.position {
            let steps = Int(clamping: request.amount.magnitude)
            let forward = Self.isForward(request)
            if let entry = navigation.entry(at: place, step: forward ? steps : -steps) {
                try await performSeek(to: entry.position)
                return
            }
            // Match the usual chapter-step boundaries without falling back to
            // the physical bookmarks when the detected list runs out.
            if forward {
                if let last = navigation.entries.last, last.position > place {
                    try await performSeek(to: last.position)
                }
            } else if let first = navigation.entries.first, place >= first.position {
                try await performSeek(to: first.position)
            }
            return
        }
        if lifecycle.phase == .playing {
            openTrace(.seek)
            await follow()
        }
        // Time steps are listening time: stored audio is made at the speed, and text not
        // stored is estimated at the pace at the speed (design-2 §1.7). Sentence and paragraph
        // steps back, and Repeat Sentence, pass over short ones (decision 92).
        let units = SeekUnits(
            speed: currentSpeed, secondsPerCharacter: audioSecondsPerCharacter(), shortUnits: preferences.shortUnits)
        let forward = Self.isForward(request)
        let isSentenceStep = request.unit == .sentence && request.amount != 0
        let steps = isSentenceStep ? Int(clamping: request.amount.magnitude) : 1
        let step = isSentenceStep ? SeekRequest(amount: 1, unit: .sentence, direction: forward ? .forward : .backward) : request
        var target = playhead
        var origin = isSentenceStep ? unitStartPosition() : currentTextPosition()
        var text: PreparedSeekText?
        for index in 0..<steps {
            let result = try await seekResult(for: step, units: units, from: origin, text: &text)
            var next = try await sentence(at: result.position, passingOverFrontMatter: true)
            // The last step lands in `move`, on the chapter's audio as it is then.
            if index + 1 < steps { next = await landing(for: next, forward: forward) }
            guard next != target || index == 0 else { break }
            target = next
            guard result.boundary == nil, let start = book?.textPosition(of: next) else { break }
            origin = start
        }
        previousSentenceRequested = Self.isPreviousSentence(request)
        record(.seeked)
        await move(to: target, forward: forward)
    }

    /// A tap ("从这里朗读") is a request to hear that text: front matter included. `position`
    /// is in the stored text (decision 121).
    func performSeek(to position: TextPosition) async throws(PlaybackError) {
        guard book != nil else { throw .noBookOpen }
        if lifecycle.phase == .playing { openTrace(.seek) }
        let target = try await sentence(atStored: position)
        previousSentenceRequested = false
        record(.seeked)
        await move(to: target, forward: false)
    }

    /// One Previous / Next step: the remote previous / next track and the end of a remote
    /// fast-forward or rewind (decision 59). Previous / Next does the buttons' Go Back / Go
    /// Forward step (requests-9), never Siri's.
    func performTrack(forward: Bool) async throws(PlaybackError) {
        let action: NavigateAction = forward ? .goForward : .goBack
        try await performSeek(action.request(with: preferences.steps, from: .buttons))
    }

    /// The request moves forward: a positive amount forward, a negative one backward. "The
    /// start of the current sentence" (0) is not.
    static func isForward(_ request: SeekRequest) -> Bool {
        request.amount != 0 && (request.direction == .forward) == (request.amount > 0)
    }

    /// "上一句": the request that also asks for back-fill (PLAN 6.2).
    static func isPreviousSentence(_ request: SeekRequest) -> Bool {
        guard request.unit == .sentence, request.amount.magnitude == 1 else { return false }
        return (request.direction == .backward) == (request.amount > 0)
    }

    /// `SeekUnits` over the prepared chapters, loading each chapter it reaches that is not
    /// loaded yet and asking again. `text` is the seek's text source: made again only when
    /// the book's chapters or audio changed since (a chapter loaded, audio read), so the
    /// steps of one seek share it.
    private func seekResult(
        for request: SeekRequest, units: SeekUnits, from origin: TextPosition, text: inout PreparedSeekText?
    ) async throws(PlaybackError) -> SeekResult {
        while true {
            guard let book else { throw .noBookOpen }
            let source: PreparedSeekText
            if let text, text.contentRevision == book.contentRevision {
                source = text
            } else {
                source = PreparedSeekText(
                    outline: book.outline, chapters: book.chapters, audio: book.audio, contentRevision: book.contentRevision,
                    currentChapter: playhead.chapterIndex, skippingFrontMatter: preferences.skipsFrontMatter,
                    speaksTitles: preferences.speaksChapterTitles)
                text = source
            }
            let result = units.target(for: request, from: origin, in: source)
            guard let missing = source.missingChapter else { return result }
            _ = try await loadChapter(missing)
        }
    }

    /// The sentence that holds the STORED position `position` (decision 121): a place the
    /// reader or a store handed in (a tap, the reader's place, Stop's reading progress).
    /// Front matter is not passed over: these ask for that very text.
    func sentence(atStored position: TextPosition) async throws(PlaybackError) -> SentencePosition {
        guard let outline = book?.outline else { throw .noBookOpen }
        guard outline.chapters.indices.contains(position.chapterIndex) else {
            throw .bookUnavailable(.chapterOutOfRange(position.chapterIndex))
        }
        let chapter = try await loadChapter(position.chapterIndex)
        let index = chapter.sentenceIndex(containingStored: position.utf16Offset) ?? 0
        return SentencePosition(chapterIndex: position.chapterIndex, sentenceIndex: index)
    }

    /// The sentence that holds `position`, a place in the SHOWN text as `SeekUnits` gives
    /// it (decision 121: the seek units count in the text the coordinator holds; a place from
    /// outside goes through `sentence(atStored:)`). With `passingOverFrontMatter` (a seek by units,
    /// which passes over front matter as continuous playback does, PLAN 6.11), a chapter of
    /// front matter other than the playhead's lands on the next chapter to listen to.
    func sentence(
        at position: TextPosition, passingOverFrontMatter: Bool
    ) async throws(PlaybackError) -> SentencePosition {
        guard let outline = book?.outline else { throw .noBookOpen }
        guard outline.chapters.indices.contains(position.chapterIndex) else {
            throw .bookUnavailable(.chapterOutOfRange(position.chapterIndex))
        }
        var chapterIndex = position.chapterIndex
        var offset: Int? = position.utf16Offset
        if passingOverFrontMatter, preferences.skipsFrontMatter, outline.chapters[chapterIndex].isFrontMatter,
           chapterIndex != playhead.chapterIndex,
           let next = outline.chapterToListen(after: chapterIndex, skippingFrontMatter: true) {
            chapterIndex = next
            offset = nil
        }
        let chapter = try await loadChapter(chapterIndex)
        let index = offset.flatMap { chapter.sentenceIndex(containing: $0) } ?? 0
        return SentencePosition(chapterIndex: chapterIndex, sentenceIndex: index)
    }

    /// The playhead as a text position, inside its unit as far as it has been heard: the
    /// time units of `SeekUnits` count from there.
    private func currentTextPosition() -> TextPosition {
        guard let chapter = book?.chapters[playhead.chapterIndex],
              chapter.sentences.indices.contains(playhead.sentenceIndex) else {
            return TextPosition(chapterIndex: playhead.chapterIndex)
        }
        var index = playhead.sentenceIndex
        var heard = playedSecondsInSentence
        let last = min(unitLastSentence, chapter.sentences.count - 1)
        while index < last {
            let duration = sentenceDuration(at: SentencePosition(chapterIndex: playhead.chapterIndex, sentenceIndex: index))
            guard heard >= duration else { break }
            heard -= duration
            index += 1
        }
        let range = chapter.sentences[index].sentence.range
        let duration = sentenceDuration(at: SentencePosition(chapterIndex: playhead.chapterIndex, sentenceIndex: index))
        let fraction = duration > 0 ? min(max(heard / duration, 0), 0.99) : 0
        return TextPosition(chapterIndex: playhead.chapterIndex, utf16Offset: range.lowerBound + Int(Double(range.count) * fraction))
    }

    /// The start of the playhead's unit in the shown text: sentence steps count from there,
    /// so a step back from inside a unit goes to the unit before it.
    private func unitStartPosition() -> TextPosition {
        book?.textPosition(of: playhead) ?? TextPosition(chapterIndex: playhead.chapterIndex)
    }

    /// Moves playback to `target` (a seek, a tap, a track step), or where audio can be
    /// entered for it (`landing(for:forward:)`): what was queued is thrown away and assembly
    /// starts there; it plays on if it was playing. A move is a deliberate move of the
    /// listening position (decision 39): it is written (`submits`), so a book with none has
    /// one from here (decision 68), except for a play's move to the reader's place, which
    /// writes it once audio starts. Every move is the listener's command (decision 84): a
    /// wait it lands in is the command's (`commandAwaitsFirstAudio`) and starts at the move,
    /// a wait under way ends, and so does a hand-off: the cloud voice gets the command's
    /// wait at the new place.
    func move(to target: SentencePosition, forward: Bool, submits: Bool = true) async {
        await cancelFade()
        await dropQueue()
        hasEnded = false
        clearWaiting()
        isHandedOff = false
        commandAwaitsFirstAudio = true
        await refreshAudio(chapter: target.chapterIndex)
        let landing = await landing(for: target, forward: forward)
        if landing.chapterIndex != target.chapterIndex {
            _ = await preparedChapter(landing.chapterIndex)
            await refreshAudio(chapter: landing.chapterIndex)
        }
        // The listener chose a place: the one a change of the text kept is let go (decision 121).
        heldTextAnchor = nil
        resetPlayback(at: landing)
        seekGeneration &+= 1
        stayed.reset(now: now)
        // A seek starts the seek ladder (design-2 §2.2).
        lastRestart = nil
        ramp = .seek(anchor: landing)
        traceStage(.chapterReady)
        if submits { submitPosition() }
        trimChapters()
        await fillQueue()
        await afterFill()
        await publishNowPlaying(force: true)
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }
}
