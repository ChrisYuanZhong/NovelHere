import CoreModel
import Foundation

/// Plans the cloud request that brings playback back from a lower source: the on-device
/// voice (PLAN 6.7, "Hand-off when the local voice is used", step 1 and step 3), or a
/// source ranked below Current in Play First (the Short-term Buffer or a download, decision
/// 51) playing because the cloud was slow or could not play (design-3 §7.3 rule 6,
/// "generalized from on-device to any lower source"). Pure.
///
/// The coordinator reports such a source playing exactly like the on-device voice
/// (`LocalPlayhead`: the sentence playing, its time left and the source's pace), so the
/// first cloud piece is aimed ahead of it and the return comes at the first covered
/// boundary. A source ranked above Current is the first choice, not a lower source, and no
/// hand-off piece is planned for it.
///
/// The request is a rule-3 piece: at most 80 characters, whole sentences, no larger than what
/// the last response delivered. It starts at a sentence **ahead** of the local playhead, far
/// enough that the cloud audio is there when the on-device voice reaches it:
///
///     lead = last check round trip + expected latency for that size + 2 s
///
/// The target is the first sentence the on-device voice will start at least `lead` from now.
/// With ordinary sentences that is 2 sentences ahead, and 1 when the sentence being spoken
/// leaves enough time. Sentences that are skipped, already stored for the cloud voice or in
/// flight are not requested: playback switches back at the first sentence boundary covered by
/// cloud audio anyway.
///
/// The piece ends at a paragraph end only if that is within the 80 characters; otherwise at
/// the last sentence end that fits. It never runs into the next paragraph.
public struct HandoffPlanner: Sendable, Hashable {
    /// "每次请求字数", clamped to its range.
    public var requestSize: Int
    /// Expected synthesis latency; estimated from successful requests only (failed ones are
    /// ignored, PLAN 6.7).
    public var latency: LatencyModel
    /// The rule-3 cap, at most 80.
    public var maxCharacters: Int

    public init(
        requestSize: Int = PiecePlanner.defaultRequestSize,
        latency: LatencyModel = .seed,
        maxCharacters: Int = PiecePlanner.smallPieceCharacters
    ) {
        self.requestSize = RequestSize.clamped(requestSize, to: RequestSize.largestRange)
        self.latency = latency
        self.maxCharacters = min(max(maxCharacters, 1), PiecePlanner.smallPieceCharacters)
    }

    /// Where the lower source (the on-device voice, or a download) is.
    public struct LocalPlayhead: Sendable, Hashable {
        /// The sentence being spoken.
        public var sentence: Int
        /// Wall-clock seconds until the lower source finishes that sentence.
        public var remainingSeconds: TimeInterval
        /// Wall-clock seconds the lower source needs per character: the on-device voice at
        /// the current speed for the sentences it has not rendered yet, or a download's
        /// audio at the speed it was made at.
        public var secondsPerCharacter: TimeInterval

        public init(sentence: Int, remainingSeconds: TimeInterval, secondsPerCharacter: TimeInterval) {
            self.sentence = sentence
            self.remainingSeconds = max(remainingSeconds, 0)
            self.secondsPerCharacter = max(secondsPerCharacter, 0)
        }
    }

    public struct Target: Sendable, Hashable {
        /// The request to send.
        public let piece: PlannedPiece
        /// Its first sentence: where playback is to switch to the cloud voice.
        public var startSentence: Int { piece.sentenceRange.lowerBound }
        /// Spoken sentences between the one being spoken and the target, plus one: 1 = the
        /// very next sentence.
        public let leadSentences: Int
        /// The lead that was asked for.
        public let leadSeconds: TimeInterval
        /// Wall-clock seconds until the on-device voice reaches the target.
        public let secondsUntilStart: TimeInterval
        /// How often the target has been re-set because the cloud piece was late: 0 or 1.
        public let retargets: Int
    }

    /// Characters the hand-off piece may have: the cap, the request size, and what the last
    /// response delivered when known (at least one sentence is always sent).
    public func pieceLimit(lastDeliveredCharacters: Int? = nil) -> Int {
        var limit = min(maxCharacters, requestSize)
        if let delivered = lastDeliveredCharacters { limit = min(limit, delivered) }
        return max(limit, 1)
    }

    /// lead = last check round trip + expected latency for a piece of the allowed size + 2 s.
    public func leadSeconds(lastCheckRoundTrip: TimeInterval, lastDeliveredCharacters: Int? = nil) -> TimeInterval {
        max(lastCheckRoundTrip, 0)
            + latency.expectedFinish(characters: pieceLimit(lastDeliveredCharacters: lastDeliveredCharacters))
            + HandoffDefaults.leadMarginSeconds
    }

    /// What the scheduler does next while the on-device voice plays.
    public enum Step: Sendable, Hashable {
        /// Send this hand-off piece (step 1 of PLAN 6.7's hand-off).
        case handOff(Target)
        /// Cloud audio is stored or on its way at the sentence the lead points at: no
        /// hand-off piece is needed. The buffer is planned on from that sentence
        /// (`AheadPlanner.next` with it as `playheadSentence`).
        case continueFrom(sentence: Int)
        /// The chapter ends before the lead is over.
        case nothing
    }

    /// Hand off now, or go on from cloud audio that is already ahead?
    ///
    /// The rule is the lead and nothing else: if the sentence the on-device voice will
    /// start `lead` from now is neither stored nor in flight for the cloud voice, a
    /// hand-off piece is sent for it, however much cloud audio lies further ahead. The
    /// piece stays inside the hole. (Waiting for stored audio that begins 40 sentences
    /// on would leave the on-device voice reading for minutes on a working link; PLAN 6.7
    /// "Returning to the cloud voice": the first passed check is followed at once by the
    /// piece from step 1.) Ranges in `excluded` are never requested from this voice
    /// (`AheadPlanner.Demand.excluded`); the on-device voice reads through them.
    public func step(
        coverage: CoverageMap,
        local: LocalPlayhead,
        lastCheckRoundTrip: TimeInterval,
        lastDeliveredCharacters: Int? = nil,
        inFlight: [Range<Int>] = [],
        excluded: [Range<Int>] = []
    ) -> Step {
        let lead = leadSeconds(lastCheckRoundTrip: lastCheckRoundTrip, lastDeliveredCharacters: lastDeliveredCharacters)
        guard let found = leadSentence(coverage: coverage, local: local, lead: lead) else { return .nothing }
        let target = target(
            at: found, coverage: coverage, lead: lead,
            lastDeliveredCharacters: lastDeliveredCharacters, inFlight: inFlight + excluded, retargets: 0)
        return target.map(Step.handOff) ?? .continueFrom(sentence: found.index)
    }

    /// The first hand-off target after a passed check.
    ///
    /// Nil when no request is needed or possible: the chapter ends before the lead is over,
    /// or the sentence the lead points at is already stored or in flight for the cloud voice.
    public func target(
        coverage: CoverageMap,
        local: LocalPlayhead,
        lastCheckRoundTrip: TimeInterval,
        lastDeliveredCharacters: Int? = nil,
        inFlight: [Range<Int>] = []
    ) -> Target? {
        let lead = leadSeconds(lastCheckRoundTrip: lastCheckRoundTrip, lastDeliveredCharacters: lastDeliveredCharacters)
        guard let found = leadSentence(coverage: coverage, local: local, lead: lead) else { return nil }
        return target(
            at: found, coverage: coverage, lead: lead,
            lastDeliveredCharacters: lastDeliveredCharacters, inFlight: inFlight, retargets: 0)
    }

    /// Step 3: the cloud piece of `late` arrived after the on-device voice had passed every
    /// boundary at which it could be entered. It stays stored, and the target is re-set
    /// **once**, with doubled lead, from where the on-device voice is now. Nil when `late`
    /// was already a re-set target, or when no request is needed or possible.
    public func retarget(
        after late: Target,
        coverage: CoverageMap,
        local: LocalPlayhead,
        lastCheckRoundTrip: TimeInterval,
        lastDeliveredCharacters: Int? = nil,
        inFlight: [Range<Int>] = []
    ) -> Target? {
        guard late.retargets < HandoffDefaults.maxRetargets else { return nil }
        let lead = HandoffDefaults.lateLeadMultiplier
            * leadSeconds(lastCheckRoundTrip: lastCheckRoundTrip, lastDeliveredCharacters: lastDeliveredCharacters)
        guard let found = leadSentence(coverage: coverage, local: local, lead: lead) else { return nil }
        return target(
            at: found, coverage: coverage, lead: lead,
            lastDeliveredCharacters: lastDeliveredCharacters, inFlight: inFlight, retargets: late.retargets + 1)
    }

    /// The same planner under the caps of a `TextPermit` (`TextPermit.planningCaps`): its
    /// size cap, size ceiling and last delivered size limit the hand-off piece, and with it
    /// the lead. Use it for `target` and `retarget` so that the caller derives nothing.
    public func limited(by caps: PlanningCaps) -> HandoffPlanner {
        var planner = self
        planner.maxCharacters = caps.pieceLimit(maxCharacters)
        return planner
    }

    /// A sentence the on-device voice starts at least the lead from now.
    private struct LeadSentence {
        var index: Int
        /// Spoken sentences from the one after the playhead's up to and including it.
        var leadSentences: Int
        var secondsUntilStart: TimeInterval
    }

    /// The first spoken sentence the on-device voice starts at least `lead` from now.
    private func leadSentence(coverage: CoverageMap, local: LocalPlayhead, lead: TimeInterval) -> LeadSentence? {
        let sentences = coverage.sentences
        var untilStart = local.remainingSeconds
        var leadSentences = 0
        var index = max(local.sentence, -1) + 1
        while index < sentences.count {
            defer { index += 1 }
            let sentence = sentences[index]
            if sentence.isSkipped { continue }
            leadSentences += 1
            if untilStart >= lead {
                return LeadSentence(index: index, leadSentences: leadSentences, secondsUntilStart: untilStart)
            }
            untilStart += Double(sentence.characterCount) * local.secondsPerCharacter
        }
        return nil
    }

    /// The hand-off piece from `found`, the sentence the lead points at; nil when it is
    /// already stored or in flight.
    private func target(
        at found: LeadSentence,
        coverage: CoverageMap,
        lead: TimeInterval,
        lastDeliveredCharacters: Int?,
        inFlight: [Range<Int>],
        retargets: Int
    ) -> Target? {
        let sentences = coverage.sentences
        guard coverage.needsRequest(found.index, inFlight: inFlight) else { return nil }
        let start = found.index

        // Whole sentences from the target, inside its paragraph and inside the hole.
        let paragraph = sentences[start].sentence.paragraphIndex
        var end = start + 1
        while end < sentences.count {
            let sentence = sentences[end]
            if !sentence.isSkipped {
                guard sentence.sentence.paragraphIndex == paragraph,
                      coverage.needsRequest(end, inFlight: inFlight) else { break }
            }
            end += 1
        }
        let planner = PiecePlanner(sentences: sentences, requestSize: requestSize)
        guard let piece = planner.firstPiece(
            in: start..<end, maxCharacters: pieceLimit(lastDeliveredCharacters: lastDeliveredCharacters)
        ) else { return nil }
        return Target(
            piece: piece, leadSentences: found.leadSentences, leadSeconds: lead,
            secondsUntilStart: found.secondsUntilStart, retargets: retargets)
    }
}
