import Foundation
import ListeningShared

// Skip units (PLAN 6.4 rule 3): sentences of a stored piece with no detected silence between
// them are one unit, and audio is entered only where a unit begins. Seeks and taps land on
// a unit's start, so that what plays from there is what the highlight shows. No unit of a
// stored piece lasts more than two sentences (`PieceLayout.boundedUnits`, decision 81), so
// a landing moves at most one sentence from its target.
extension PlaybackCoordinator {
    /// Where a seek to `target` lands: `target` itself where audio can be entered (or where
    /// there is no cloud audio to enter: the on-device voice or the wait starts there);
    /// otherwise the start of the unit that holds it, or with `forward` the start of the unit
    /// after it, so that a forward seek never plays anything before `target`.
    func landing(for target: SentencePosition, forward: Bool) async -> SentencePosition {
        forward ? await nextUnitStart(atOrAfter: target) : await unitStart(of: target)
    }

    /// The first sentence of the unit `target` is in: where a cloud item made for it starts
    /// (`CloudItemPlanner` backs up to it). Inside a response whose stream has not reached
    /// `target` yet, `target` itself: playback waits there (`CloudItemPlanner.awaitsArrival`).
    private func unitStart(of target: SentencePosition) async -> SentencePosition {
        guard let audio = await audio(ofChapter: target.chapterIndex),
              let candidate = cloudCandidate(for: target.sentenceIndex, in: audio) else { return target }
        let input = planInput(for: candidate, in: audio, record: nil, entry: .unitStart)
        guard !CloudItemPlanner.awaitsArrival(input), let plan = CloudItemPlanner.plan(input),
              let first = plan.sentences.first else { return target }
        return SentencePosition(chapterIndex: target.chapterIndex, sentenceIndex: first)
    }

    /// The first sentence from `target` on that begins a unit; past the chapter's last one,
    /// the start of the next chapter to listen to (or the end of the book).
    private func nextUnitStart(atOrAfter target: SentencePosition) async -> SentencePosition {
        guard let audio = await audio(ofChapter: target.chapterIndex) else { return target }
        var index = target.sentenceIndex
        while index < audio.sentences.count {
            switch audio.source(forSentence: index) {
            case .skipped:
                index += 1
            case .stored, .arriving:
                // A unit starts here, or a response's stream has not reached it yet: playback
                // waits here rather than passing over text still arriving (decision 85).
                guard let candidate = cloudCandidate(for: index, in: audio),
                      !candidate.layout.entryPoints[candidate.entryIndex],
                      !CloudItemPlanner.awaitsArrival(planInput(for: candidate, in: audio, record: nil, entry: .unitStart))
                else {
                    return SentencePosition(chapterIndex: target.chapterIndex, sentenceIndex: index)
                }
                index += 1
            case .localOnly, .missing:
                return SentencePosition(chapterIndex: target.chapterIndex, sentenceIndex: index)
            }
        }
        guard index > target.sentenceIndex,
              let next = book?.outline.chapterToListen(after: target.chapterIndex, skippingFrontMatter: preferences.skipsFrontMatter)
        else { return SentencePosition(chapterIndex: target.chapterIndex, sentenceIndex: index) }
        return SentencePosition(chapterIndex: next, sentenceIndex: 0)
    }

    /// The chapter's audio, asked for when the coordinator has none of it yet.
    private func audio(ofChapter chapter: Int) async -> ChapterAudio? {
        if book?.audio[chapter] == nil { await refreshAudio(chapter: chapter) }
        return book?.audio[chapter]
    }
}
