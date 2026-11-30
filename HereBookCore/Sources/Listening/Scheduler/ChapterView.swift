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
    /// Sinks of these voices that are open or were left unsettled
    /// (`AudioStore.unsettledSentenceRanges`).
    let unsettled: RangeSet<Int>
    /// Requests sent and not settled, per fingerprint, the superseded ones included
    /// (design-2 §1.5; design-3 reads in flight per fingerprint too).
    let inFlightByFingerprint: [VoiceFingerprint: RangeSet<Int>]
    /// `LocalRequestFailure.nothingToSay`: no cloud voice is asked for these.
    let nothingToSay: RangeSet<Int>
    /// No cloud voice will be asked for anything: none is usable, or the on-device voice
    /// was chosen.
    let isLocalOnly: Bool
    /// What a download covers here, while Play First is Downloads (FINAL v4): the download
    /// plays there, online too, so no voice is asked for it. Empty under Current, where a
    /// download is only what plays when the cloud can't.
    let playsFromDownloads: RangeSet<Int>

    init(
        chapter: ChapterKey, sentences: [TTSSentence], voices: [Voice], unsettled: RangeSet<Int> = RangeSet(),
        inFlightByFingerprint: [VoiceFingerprint: RangeSet<Int>] = [:], nothingToSay: RangeSet<Int> = RangeSet(),
        isLocalOnly: Bool = false, playsFromDownloads: RangeSet<Int> = RangeSet()
    ) {
        self.chapter = chapter
        self.sentences = sentences
        self.voices = voices
        self.unsettled = unsettled
        self.inFlightByFingerprint = inFlightByFingerprint
        self.nothingToSay = nothingToSay
        self.isLocalOnly = isLocalOnly
        self.playsFromDownloads = playsFromDownloads
    }

    /// On its way for the current voices (`voices`): their unsettled sinks and their
    /// requests in flight. Counts as covered for every planner (PLAN 6.7 rule 5). A
    /// request of a superseded speed or voice settings does not (design-2 §1.5): the new
    /// settings' first piece is planned at once, and the old request finishes and is
    /// stored under its own fingerprint.
    var inFlight: RangeSet<Int> {
        var result = unsettled
        for voice in voices {
            if let ranges = inFlightByFingerprint[voice.fingerprint] { result.formUnion(ranges) }
        }
        return result
    }

    var everything: RangeSet<Int> { RangeSet(0..<sentences.count) }

    /// Sentences voice `index` has stored audio for.
    func covered(byVoiceAt index: Int) -> RangeSet<Int> {
        let coverage = voices[index].coverage
        return RangeSet(sentences.indices.filter { coverage.isCovered($0) }, within: sentences)
    }

    /// What the config of voice `index` must not be asked for (`AheadPlanner.Demand.excluded`):
    /// its own exclusions, the nothing-to-say ranges, what any other voice has stored,
    /// which playback plays instead, so it is never bought again, and under Play First =
    /// Downloads what a download covers.
    func excluded(forVoiceAt index: Int) -> RangeSet<Int> {
        var result = voices[index].excluded.union(nothingToSay).union(playsFromDownloads)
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
