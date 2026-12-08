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
        /// What this voice gave nothing usable for (`StoredVoiceAudio.excluded`): handed on
        /// to the next voice.
        let excluded: RangeSet<Int>
        /// What this voice is not asked for again in this process
        /// (`ChapterPlans.onDeviceOnly`): the on-device voice reads it, no lower voice.
        let onDeviceOnly: RangeSet<Int>

        init(
            configID: String, fingerprint: VoiceFingerprint, coverage: CoverageMap, excluded: RangeSet<Int>,
            onDeviceOnly: RangeSet<Int> = RangeSet()
        ) {
            self.configID = configID
            self.fingerprint = fingerprint
            self.coverage = coverage
            self.excluded = excluded
            self.onDeviceOnly = onDeviceOnly
        }
    }

    let chapter: ChapterKey
    let sentences: [TTSSentence]
    /// In `ChapterAudio.voices` order.
    let voices: [Voice]
    /// Sinks that are open or were left unsettled (`AudioStore.unsettledSentenceRanges`),
    /// per fingerprint of `voices`.
    let unsettledByFingerprint: [VoiceFingerprint: RangeSet<Int>]
    /// Requests sent and not settled, per fingerprint, the superseded ones included
    /// (design-2 §1.5; design-3 reads in flight per fingerprint too).
    let inFlightByFingerprint: [VoiceFingerprint: RangeSet<Int>]
    /// `LocalRequestFailure.nothingToSay`: no cloud voice is asked for these.
    let nothingToSay: RangeSet<Int>
    /// No cloud voice will be asked for anything: none is usable, or the on-device voice
    /// was chosen.
    let isLocalOnly: Bool
    /// What a source ranked above Current covers here (requests-6 decision 51: a Short-term
    /// Buffer or Downloads first): it plays there, online too, so no voice is asked for it.
    /// Empty under the default order, where those sources play only when the cloud can't.
    let playsFromAbove: RangeSet<Int>

    init(
        chapter: ChapterKey, sentences: [TTSSentence], voices: [Voice],
        unsettledByFingerprint: [VoiceFingerprint: RangeSet<Int>] = [:],
        inFlightByFingerprint: [VoiceFingerprint: RangeSet<Int>] = [:], nothingToSay: RangeSet<Int> = RangeSet(),
        isLocalOnly: Bool = false, playsFromAbove: RangeSet<Int> = RangeSet()
    ) {
        self.chapter = chapter
        self.sentences = sentences
        self.voices = voices
        self.unsettledByFingerprint = unsettledByFingerprint
        self.inFlightByFingerprint = inFlightByFingerprint
        self.nothingToSay = nothingToSay
        self.isLocalOnly = isLocalOnly
        self.playsFromAbove = playsFromAbove
    }

    /// On its way for voice `index` alone: its unsettled sinks and its requests in flight,
    /// which count as covered for every planner (PLAN 6.7 rule 5). Another voice's request,
    /// or one of a superseded speed or voice settings (design-2 §1.5), is not Current audio
    /// for this one (requests-6 §3.2), so it leaves the text a hole here; it finishes and is
    /// stored under its own fingerprint, as the Short-term Buffer.
    func inFlight(forVoiceAt index: Int) -> RangeSet<Int> {
        let fingerprint = voices[index].fingerprint
        var result = unsettledByFingerprint[fingerprint] ?? RangeSet()
        if let ranges = inFlightByFingerprint[fingerprint] { result.formUnion(ranges) }
        return result
    }

    var everything: RangeSet<Int> { RangeSet(0..<sentences.count) }

    /// What the config of voice `index` must not be asked for (`AheadPlanner.Demand.excluded`):
    /// its own exclusions and what it is not asked for again (`Voice.onDeviceOnly`), the
    /// nothing-to-say ranges, and what a source ranked above Current covers
    /// (`playsFromAbove`). Not what another voice has stored (requests-6 §3.2): that
    /// is the Short-term Buffer, not Current, so the current voice at its speed is bought
    /// there (a voice with the same fingerprint is the same entry, decision 52).
    func excluded(forVoiceAt index: Int) -> RangeSet<Int> {
        voices[index].excluded.union(voices[index].onDeviceOnly).union(nothingToSay).union(playsFromAbove)
    }

    /// Where voice `index` is Current (`VoiceCoverage.servesOnly`): every sentence for the
    /// first voice (nil), the ranges handed on to it for the others.
    func servesOnly(forVoiceAt index: Int) -> [Range<Int>]? {
        index == 0 ? nil : Array(handedOn(toVoiceAt: index).ranges)
    }

    /// The ranges every voice before `index` gave nothing usable for and this one did not:
    /// they go to this voice (PLAN 6.7: "the range goes to the next config"). A range an
    /// earlier voice is only not asked for again (`Voice.onDeviceOnly`) is not handed on:
    /// the on-device voice reads it (`localOnly`).
    func handedOn(toVoiceAt index: Int) -> RangeSet<Int> {
        guard index > 0 else { return RangeSet() }
        var result = everything
        for earlier in 0..<index { result.formIntersection(voices[earlier].excluded) }
        return result.subtracting(voices[index].excluded).subtracting(voices[index].onDeviceOnly).subtracting(nothingToSay)
    }

    /// `ChapterAudio.localOnly`: what no cloud voice will be asked for. Down the voices in
    /// order, a range goes on past each voice that gave nothing usable for it; the first
    /// voice that did not and is not asked for it again (`Voice.onDeviceOnly`) leaves it to
    /// the on-device voice, and so does the end of the list.
    var localOnly: RangeSet<Int> {
        guard !isLocalOnly, !voices.isEmpty else { return everything }
        var remaining = everything
        var result = nothingToSay
        for voice in voices {
            result.formUnion(remaining.subtracting(voice.excluded).intersection(voice.onDeviceOnly))
            remaining.formIntersection(voice.excluded)
        }
        return result.union(remaining)
    }
}
