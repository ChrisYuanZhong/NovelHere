import Foundation
import ListeningShared
import TTSPlanning

// The fake lyric's lines (decision 75): a sentence too long for one line is shown a line
// at a time (`LyricLines`), each from the time the voice is estimated to reach it, by its
// share of the sentence's characters in the sentence's audio. Battery first: no word
// timings and no timer of its own; the boundary timer, which already wakes at each
// sentence while audio plays, also wakes at the next line's start (`follow`), and nothing
// runs while paused or stalled. The estimate can be a beat early or late.
extension PlaybackCoordinator {
    struct LyricLine: Equatable {
        var text: String
        /// Seconds into the unit at which the next line starts; nil on the last line.
        var nextLineStart: TimeInterval?
    }

    /// The line of the playhead's unit (`shownPlayheadText`) the voice is in, from
    /// `playedSecondsInSentence` as last read. Nil when there is no text.
    ///
    /// While the playhead's chapter is not held and nothing playing says how long the unit
    /// is, the line that was shown (`ShownPlace`: how far into the unit the voice was), as
    /// the time shown is the one of then; nothing is due in it.
    func lyricLine() -> LyricLine? {
        guard let text = NowPlayingLine.make(shownPlayheadText()) else { return nil }
        let width = min(max(preferences.lyricLineWidth, LyricLines.widths.lowerBound), LyricLines.widths.upperBound)
        let lines = LyricLines.split(text, width: width)
        var unit = playheadUnitSeconds()
        var played = playedSecondsInSentence
        var isLive = true
        if unit <= 0, let shown = heldShownPlace {
            unit = shown.unitSeconds
            played = shown.playedSeconds
            isLive = false
        }
        guard lines.count > 1, unit > 0 else { return LyricLine(text: lines.first ?? text, nextLineStart: nil) }
        let total = Double(lines.reduce(0) { $0 + $1.count })
        var before = 0
        for (index, line) in lines.enumerated() {
            before += line.count
            guard index < lines.count - 1 else { break }
            let end = unit * Double(before) / total
            // A position read a hair before the next line's start counts as there, as a
            // boundary does (`minimumBoundaryWait`).
            if played + Self.minimumBoundaryWait < end { return LyricLine(text: line, nextLineStart: isLive ? end : nil) }
        }
        return LyricLine(text: lines[lines.count - 1], nextLineStart: nil)
    }

    /// Seconds of the playhead's unit: from the playing item's audio where it has them,
    /// else the listening seconds of its sentences as far as they are known.
    func playheadUnitSeconds() -> TimeInterval {
        if let item = playingItem {
            switch item.content {
            case .local(let local) where local.position == playhead:
                return local.duration
            case .cloud(let run) where run.chapterIndex == playhead.chapterIndex && !run.plan.sentences.isEmpty:
                let runIndex = min(item.reached ?? 0, run.plan.sentences.count - 1)
                let starts = run.layout.entryStarts
                let first = run.plan.firstEntry + runIndex
                if run.plan.sentences[runIndex] == playhead.sentenceIndex,
                   let next = CloudItemPlanner.nextUnitIndex(after: runIndex, plan: run.plan, layout: run.layout),
                   starts.indices.contains(first), starts.indices.contains(run.plan.firstEntry + next) {
                    return starts[run.plan.firstEntry + next] - starts[first]
                }
            default:
                break
            }
        }
        let last = max(unitLastSentence, playhead.sentenceIndex)
        return (playhead.sentenceIndex...last).reduce(0) {
            $0 + sentenceDuration(at: SentencePosition(chapterIndex: playhead.chapterIndex, sentenceIndex: $1))
        }
    }
}
