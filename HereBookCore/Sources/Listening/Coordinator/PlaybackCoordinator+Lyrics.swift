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

    /// The line of the playhead's unit (`playheadText`) the voice is in, from
    /// `playedSecondsInSentence` as last read. Nil when there is no text.
    func lyricLine() -> LyricLine? {
        guard let text = NowPlayingLine.make(playheadText()) else { return nil }
        let width = min(max(preferences.lyricLineWidth, LyricLines.widths.lowerBound), LyricLines.widths.upperBound)
        let lines = LyricLines.split(text, width: width)
        let unit = playheadUnitSeconds()
        guard lines.count > 1, unit > 0 else { return LyricLine(text: lines.first ?? text, nextLineStart: nil) }
        let total = Double(lines.reduce(0) { $0 + $1.count })
        var before = 0
        for (index, line) in lines.enumerated() {
            before += line.count
            guard index < lines.count - 1 else { break }
            let end = unit * Double(before) / total
            // A position read a hair before the next line's start counts as there, as a
            // boundary does (`minimumBoundaryWait`).
            if playedSecondsInSentence + Self.minimumBoundaryWait < end { return LyricLine(text: line, nextLineStart: end) }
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
