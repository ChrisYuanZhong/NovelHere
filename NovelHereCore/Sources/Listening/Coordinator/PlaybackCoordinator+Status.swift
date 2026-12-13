import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

/// Where listening is in the open book, as PLAN 8's `GetReadingStatus` tells it: how far
/// into the book, and the listening time left at the current speed.
public struct ListeningProgress: Sendable, Equatable {
    public var bookID: String
    public var chapterIndex: Int
    /// The share of the book's display text before the playhead's sentence, 0...1.
    public var bookFraction: Double
    /// Listening seconds at the current speed left in the playhead's chapter.
    public var chapterSecondsLeft: TimeInterval
    /// The same for the rest of the book: this chapter and every chapter continuous
    /// playback goes on to (front matter passed over as the setting says).
    public var bookSecondsLeft: TimeInterval

    public init(
        bookID: String, chapterIndex: Int, bookFraction: Double, chapterSecondsLeft: TimeInterval,
        bookSecondsLeft: TimeInterval
    ) {
        self.bookID = bookID
        self.chapterIndex = chapterIndex
        self.bookFraction = bookFraction
        self.chapterSecondsLeft = chapterSecondsLeft
        self.bookSecondsLeft = bookSecondsLeft
    }
}

// What App Intents ask besides the commands (PLAN 8 `Navigate`, `GetStatus`,
// `GetCurrentSentence`), and the on-device voice the player names before anything plays.
extension PlaybackCoordinator {
    /// A named move by `source`'s steps (`NavigateAction.request(with:from:)`), as `seek`
    /// makes it: Siri's for PLAN 8 `Navigate`, the buttons' for the full player's go-back
    /// and go-forward buttons (requests-9). Keeps playing if it was.
    public func navigate(_ action: NavigateAction, from source: StepSource) async throws(PlaybackError) {
        try await command { () async throws(PlaybackError) in
            try await self.performSeek(action.request(with: self.preferences.steps, from: source))
        }
    }

    /// Where listening is in the open book; nil when no book is open. Read inside the gate,
    /// so a command halfway through does not show; while a play waits for its chapter, as
    /// it stands (`known`): a question does not end what the listener asked for.
    public func listeningProgress() async -> ListeningProgress? {
        await known { self.makeProgress() }
    }

    /// The text of the sentence being read, or that play will start at: the highlighted
    /// unit (PLAN 6.4 rule 3) of the display text, as the players show it
    /// (`shownPlayheadText`). Nil when no book is open. Read as `listeningProgress` is.
    public func currentSentenceText() async -> String? {
        await known { self.shownPlayheadText() }
    }

    // MARK: - Inside the gate

    func makeProgress() -> ListeningProgress? {
        guard let book else { return nil }
        let chapters = book.outline.chapters
        let total = chapters.reduce(0) { $0 + $1.utf16Length }
        let before = chapters.prefix { $0.index < playhead.chapterIndex }.reduce(0) { $0 + $1.utf16Length }
        let offset = storedPosition(at: playhead)?.position.utf16Offset ?? 0
        let fraction = total > 0 ? min(max(Double(before + offset) / Double(total), 0), 1) : 0
        let timing = chapterTiming()
        let chapterLeft = max((timing.duration ?? 0) - timing.elapsed, 0)
        var laterCharacters = 0
        var next = book.outline.chapterToListen(after: playhead.chapterIndex, skippingFrontMatter: preferences.skipsFrontMatter)
        while let index = next {
            laterCharacters += chapters[index].utf16Length
            next = book.outline.chapterToListen(after: index, skippingFrontMatter: preferences.skipsFrontMatter)
        }
        // Listening seconds (design-2 §1.7): the audio is made at the speed, and the pace of
        // what is not stored is the pace at the speed. The pace is per character of SHOWN
        // text and the outline's lengths are of the STORED text (decision 121), so the later
        // chapters are taken to be changed by the book's text replacements in the measure the
        // playhead's chapter is: a rule that takes an ad block out of every chapter then does
        // not leave its length in the time left. A chapter emptied says nothing about the rest.
        var shownShare = 1.0
        if let offsets = book.shown(playhead.chapterIndex)?.offsets, !offsets.isIdentity,
           offsets.shownLength > 0, offsets.storedLength > 0 {
            shownShare = Double(offsets.shownLength) / Double(offsets.storedLength)
        }
        let laterSeconds = Double(laterCharacters) * shownShare * audioSecondsPerCharacter()
        return ListeningProgress(
            bookID: book.bookID, chapterIndex: playhead.chapterIndex, bookFraction: fraction,
            chapterSecondsLeft: chapterLeft, bookSecondsLeft: chapterLeft + laterSeconds)
    }

    func playheadText() -> String? {
        guard let chapter = book?.shown(playhead.chapterIndex),
              chapter.sentences.indices.contains(playhead.sentenceIndex) else { return nil }
        let last = min(max(unitLastSentence, playhead.sentenceIndex), chapter.sentences.count - 1)
        let range = chapter.sentences[playhead.sentenceIndex].sentence.range.lowerBound
            ..< chapter.sentences[last].sentence.range.upperBound
        let utf16 = chapter.text.utf16
        guard range.upperBound <= utf16.count,
              let start = utf16.index(utf16.startIndex, offsetBy: range.lowerBound, limitedBy: utf16.endIndex),
              let end = utf16.index(start, offsetBy: range.count, limitedBy: utf16.endIndex) else { return nil }
        return String(chapter.text[start..<end])
    }

    // MARK: - The voice to come

    /// Lists the installed on-device voices (`speech.installedVoices`) and looks up which
    /// would speak the open book (`speech.expectedVoice`), outside the gate: the system's
    /// voice list can take a moment, and an open at launch does not wait for it. The voice
    /// is published if the book is still the one asked for.
    func refreshExpectedVoice() {
        guard let book else {
            speech.expectedVoice = nil
            return
        }
        let bookID = book.bookID
        let language = book.outline.metadata.language
        let preferredID = preferences.localVoiceID
        let excluded = speech.excludedVoices
        let voices = dependencies.localVoices
        track { [weak self] in
            let installed = await voices.installedVoices()
            let voice = LocalVoiceSelection.candidates(
                installed: installed, preferredID: preferredID, language: language, excluding: excluded
            ).first
            guard let self else { return }
            await self.gate.run {
                self.speech.installedVoices = installed
                guard self.book?.bookID == bookID else { return }
                self.speech.expectedVoice = voice
                self.publishSnapshot()
            }
        }
    }

    /// Voices that produced no audio (PLAN 6.8 watchdog) are tried again: at a Play and on
    /// return to the foreground, not only at the next launch. The voice the player names
    /// is looked up again when one was left out.
    func forgetFailedLocalVoices() {
        guard !speech.excludedVoices.isEmpty else { return }
        speech.excludedVoices = []
        refreshExpectedVoice()
    }

    /// The installed on-device voices as last listed; listed now when they never were (or
    /// none were installed then).
    func installedLocalVoices() async -> [LocalVoice] {
        if let known = speech.installedVoices, !known.isEmpty { return known }
        let listed = await dependencies.localVoices.installedVoices()
        speech.installedVoices = listed
        return listed
    }
}
