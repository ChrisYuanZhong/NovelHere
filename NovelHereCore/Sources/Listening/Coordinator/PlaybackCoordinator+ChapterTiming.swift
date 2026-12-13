import CoreModel
import Foundation
import ListeningShared
import TTSPlanning

/// The listening seconds of one chapter's sentences, summed in order: `starts[i]` is the
/// time before sentence `i`, `starts.last` the chapter's. Made once for what `key` names,
/// and read by the timing of every boundary and every output refresh after it.
final class ChapterTimeline {
    struct Key: Equatable {
        /// `BookSession.contentRevision`: the chapter's text and audio it was made from.
        var contentRevision: UInt64
        var chapterIndex: Int
        var speaksTitles: Bool
        /// `PlaybackCoordinator.defaultPace`: what a sentence with no stored audio takes.
        var pace: Double
    }

    let key: Key
    let starts: [TimeInterval]

    init(key: Key, starts: [TimeInterval]) {
        self.key = key
        self.starts = starts
    }
}

// How long the playhead's chapter is, and how much of it was heard, in listening time.
extension PlaybackCoordinator {
    /// Seconds of the playhead's chapter heard so far, and in all (nil: not known).
    typealias ChapterTime = (elapsed: TimeInterval, duration: TimeInterval?)

    /// Listening seconds of the playhead's chapter at the current speed: heard so far and in
    /// all (design-2 §1.7: the audio is made at the speed, so nothing divides by it). Stored
    /// audio of the current voices says how long a sentence is where there is some;
    /// elsewhere its characters at the default pace at the speed. A chapter let go at a
    /// change of pronunciations is timed from its copy (`BookSession.shown`), wherever the
    /// playhead is in it. While nothing is known of the playhead's chapter (the text
    /// changed and it could not be read again), the times last shown of this place
    /// (`ShownPlace`): the listener is where they were.
    /// Those are kept in book time, so they are listening time at the speed heard now, not
    /// at the speed they were shown at.
    func chapterTiming() -> ChapterTime {
        guard let starts = playheadTimeline()?.starts else {
            if let shown = heldShownPlace {
                let speed = max(audibleSpeed, 0.01)
                return (shown.bookElapsed / speed, shown.bookDuration.map { $0 / speed })
            }
            return (0, nil)
        }
        let before = starts[min(playhead.sentenceIndex, starts.count - 1)]
        return (before + playedSecondsInSentence, starts[starts.count - 1])
    }

    /// The chapter in book time (design-2 §1.7, owner question 11): `chapterTiming` times the
    /// speed of the audio heard (`audibleSpeed`), so that the lock screen and the player,
    /// which move the elapsed time on at the published rate, keep in step with the audio.
    /// Parts not stored are estimated at 1x. While the playhead's chapter is not held, the
    /// book time last shown of this place (`ShownPlace`), whatever the speed is now.
    func bookTiming() -> ChapterTime {
        if playheadTimeline() == nil, let shown = heldShownPlace { return (shown.bookElapsed, shown.bookDuration) }
        let timing = chapterTiming()
        let speed = audibleSpeed
        return (timing.elapsed * speed, timing.duration.map { $0 * speed })
    }

    /// The playhead chapter's timeline, made now when the one kept is for other text, audio
    /// or settings; nil when nothing is known of the chapter (`BookSession.shown`).
    private func playheadTimeline() -> ChapterTimeline? {
        guard let book, let chapter = book.shown(playhead.chapterIndex) else { return nil }
        let key = ChapterTimeline.Key(
            contentRevision: book.contentRevision, chapterIndex: chapter.index,
            speaksTitles: preferences.speaksChapterTitles, pace: defaultPace)
        if let kept = book.timeline, kept.key == key { return kept }
        let audio = book.audio[chapter.index]
        var starts = [TimeInterval](repeating: 0, count: chapter.sentences.count + 1)
        var total: TimeInterval = 0
        for index in chapter.sentences.indices {
            total += Self.duration(ofSentence: index, in: chapter, audio: audio, speaksTitles: key.speaksTitles, pace: key.pace)
            starts[index + 1] = total
        }
        let timeline = ChapterTimeline(key: key, starts: starts)
        self.book?.timeline = timeline
        return timeline
    }

    /// Listening seconds of a sentence as far as it is known.
    func sentenceDuration(at position: SentencePosition) -> TimeInterval {
        guard let chapter = book?.shown(position.chapterIndex),
              chapter.sentences.indices.contains(position.sentenceIndex) else { return 0 }
        return Self.duration(
            ofSentence: position.sentenceIndex, in: chapter, audio: book?.audio[position.chapterIndex],
            speaksTitles: preferences.speaksChapterTitles, pace: defaultPace)
    }

    /// Listening seconds per character of display text in the playhead's chapter, from the
    /// stored audio of the current voices, which is made at the speed
    /// (`SeekUnits.secondsPerCharacter`); without any, the default pace at the speed.
    func audioSecondsPerCharacter() -> Double {
        guard let chapter = book?.shown(playhead.chapterIndex), let audio = book?.audio[playhead.chapterIndex] else {
            return defaultPace
        }
        var seconds: TimeInterval = 0
        var characters = 0
        for index in chapter.sentences.indices {
            for voice in audio.voices {
                if let duration = voice.coverage.duration(ofSentence: index), duration > 0 {
                    seconds += duration
                    characters += chapter.sentences[index].sentence.range.count
                    break
                }
            }
        }
        return characters > 0 ? seconds / Double(characters) : defaultPace
    }

    /// The default pace at the speed the voice in use speaks at: listening seconds per
    /// character of text not stored (design-2 §1.7: the 1x seed divided by the speed).
    var defaultPace: Double {
        BufferPolicy.defaultSecondsPerCharacter / max(currentSpeed, 0.01)
    }

    /// Listening seconds of sentence `index` of `chapter`: none when playback skips it, else
    /// its stored audio's length, else its characters at `pace`.
    private static func duration(
        ofSentence index: Int, in chapter: PreparedChapter, audio: ChapterAudio?, speaksTitles: Bool, pace: Double
    ) -> TimeInterval {
        guard !chapter.isSkipped(index, speakingTitle: speaksTitles) else { return 0 }
        for voice in audio?.voices ?? [] {
            if let duration = voice.coverage.duration(ofSentence: index) { return duration }
        }
        return Double(chapter.sentences[index].characterCount) * pace
    }
}

extension PreparedChapter {
    /// Sentence `index` is skipped as playback reads it, `sentences(speakingTitle:)[index]
    /// .isSkipped`, without copying the sentences: nothing to say, or a title not spoken.
    func isSkipped(_ index: Int, speakingTitle: Bool) -> Bool {
        sentences[index].isSkipped || (!speakingTitle && titleSentences.contains(index))
    }
}
