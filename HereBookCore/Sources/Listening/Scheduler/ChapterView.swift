import CoreModel
import Foundation
import ListeningShared
import TTSPlanning

/// One chapter as the scheduler sees it at one moment: its sentences, the stored audio of
/// every voice playback may use, and what is on its way. `SynthesisScheduler` builds it
/// from `ChapterPlans` and its requests in flight; `PlanningPass` reads it to decide what
/// to buy, and `chapterAudio` turns it into what playback may play. Pure.
struct ChapterView: Sendable {
    struct Voice: Sendable {
        let configID: String
        let fingerprint: VoiceFingerprint
        let coverage: CoverageMap
        /// What this voice gave nothing usable for (`AudioStore.excludedSentenceRanges`).
        let excluded: RangeSet<Int>
    }

    let chapter: ChapterKey
    let sentences: [TTSSentence]
    /// In `ChapterAudio.voices` order.
    let voices: [Voice]
    /// On its way for any voice: unsettled sinks (`AudioStore.unsettledSentenceRanges`)
    /// and requests that were sent and whose response has not started. Counts as covered
    /// for every planner (PLAN 6.7 rule 5).
    let inFlight: RangeSet<Int>
    /// `LocalRequestFailure.nothingToSay`: no cloud voice is asked for these.
    let nothingToSay: RangeSet<Int>
    /// No cloud voice will be asked for anything: none is usable, or the on-device voice
    /// was chosen.
    let isLocalOnly: Bool

    var everything: RangeSet<Int> { RangeSet(0..<sentences.count) }

    /// Sentences voice `index` has stored audio for.
    func covered(byVoiceAt index: Int) -> RangeSet<Int> {
        let coverage = voices[index].coverage
        return RangeSet(sentences.indices.filter { coverage.isCovered($0) }, within: sentences)
    }

    /// What the config of voice `index` must not be asked for (`AheadPlanner.Demand.excluded`):
    /// its own exclusions, the nothing-to-say ranges, and what any other voice has stored,
    /// which playback plays instead, so it is never bought again.
    func excluded(forVoiceAt index: Int) -> RangeSet<Int> {
        var result = voices[index].excluded.union(nothingToSay)
        for other in voices.indices where other != index {
            result.formUnion(covered(byVoiceAt: other))
        }
        return result
    }

    /// The ranges every voice before `index` gave nothing usable for and this one did not:
    /// they go to this voice (PLAN 6.7: "the range goes to the next config").
    func handedOn(toVoiceAt index: Int) -> RangeSet<Int> {
        guard index > 0 else { return RangeSet() }
        var result = everything
        for earlier in 0..<index { result.formIntersection(voices[earlier].excluded) }
        return result.subtracting(voices[index].excluded).subtracting(nothingToSay)
    }

    /// `ChapterAudio.localOnly`: what no cloud voice will be asked for.
    var localOnly: RangeSet<Int> {
        guard !isLocalOnly, !voices.isEmpty else { return everything }
        var result = everything
        for voice in voices { result.formIntersection(voice.excluded) }
        return result.union(nothingToSay)
    }
}
