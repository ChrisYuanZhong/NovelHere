import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSControl
import TTSPlanning

/// One decision of the scheduler for one config: what playback needs, what the gate allows,
/// and with a text permit the piece to send (the loop of
/// `Tests/IntegrationTests/ListeningRig.swift` `scheduleOnce`, on real inputs):
///
///     handoff.step (on the on-device voice) -> planner.wantedPriority / backfill
///     gate.nextAction(for:purpose:demand:userSize:)
///     .sendText(permit) -> handoff.limited(by: caps) / planner.next(caps: permit.planningCaps)
///
/// Pure and synchronous: `SynthesisScheduler` builds one from what it has loaded, asks
/// `decide`, and sends what comes back without a suspension point in between, so nothing
/// can change between the gate's answer and `beginText`.
struct PlanningPass: Sendable {
    /// What playback is doing, from `ListeningDemand` and the debouncer.
    struct Listener: Sendable {
        var activity: ListeningActivity
        var playhead: SentencePosition
        var playedSecondsInSentence: TimeInterval
        var stayedSeconds: TimeInterval
        var previousSentenceRequested: Bool
        /// `SeekDebouncer.target`: where the latest seek went.
        var seekTarget: SentencePosition?
        var seeksKeepComing: Bool
        /// Round trip of the last check that passed (the hand-off lead, PLAN 6.7).
        var lastCheckRoundTrip: TimeInterval
        /// A hand-off target the on-device voice has reached before its audio arrived:
        /// re-set once with doubled lead (PLAN 6.7 hand-off step 3).
        var passedHandoff: HandoffPlanner.Target?
        /// The coordinator's request ramp (design-2 §2.2, §2.3), nil in steady state.
        var ramp: Ramp?
    }

    /// A chapter as one config plans in it.
    struct Chapter: Sendable {
        let view: ChapterView
        /// Index of the config's voice in `view.voices`.
        let voiceIndex: Int
        let excluded: [Range<Int>]
        let inFlight: [Range<Int>]

        var coverage: CoverageMap { view.voices[voiceIndex].coverage }
    }

    /// What is wanted before the gate is asked.
    enum Want: Sendable, Equatable {
        /// The hand-off piece ahead of the on-device voice.
        case handoff
        /// `AheadPlanner.next` in `chapters[chapter]` from `demand`.
        case ahead(chapter: Int, demand: AheadPlanner.Demand)
        /// `AheadPlanner.backfill` before the seek target; `pressed` for "上一句".
        case backfill(pressed: Bool)
    }

    enum Decision: Sendable {
        /// Nothing now; ask again at `wakeAt`, or when something happens. `hold`: the gate's
        /// reason, when the gate held text back (for the startup trace).
        case nothing(wakeAt: TimeInterval?, hold: HoldReason? = nil)
        case check(CheckPermit)
        case text(TextPlan)
    }

    /// A text request ready to be started.
    struct TextPlan: Sendable {
        let permit: TextPermit<String>
        let piece: PlannedPiece
        let priority: PlanningPriority
        let chapter: ChapterView
        /// Set for a hand-off piece.
        let handoff: HandoffPlanner.Target?
        let network: NetworkAllowance
        /// For `SlidingWindowRateLimiter.tryAcquire`.
        let isPlaying: Bool
        let bufferedSeconds: TimeInterval
        let deficitSeconds: TimeInterval
        /// A step of the ramp's ladder (design-2 §2.3): a retune's steps share the seek
        /// budget.
        let isLadderStep: Bool

        var requestClass: RequestClass {
            switch priority {
            case .interactive: .interactive
            case .playback: .playback
            case .download: .download
            }
        }
    }

    let config: ConfigRoster.Usable
    let planner: AheadPlanner
    let handoff: HandoffPlanner
    let listener: Listener
    /// From the playhead's chapter on, as far as they were loaded (`BookOutline.chapterToListen`).
    let chapters: [Chapter]
    let playbackRequestsInFlight: Int
    let downloadRequestsInFlight: Int
    /// What buffering-purpose requests may use ("downloads default to Wi-Fi only").
    let bufferingAllowance: NetworkAllowance

    // MARK: - Levels

    /// The planner's demand for `chapters[index]`.
    ///
    /// Before a retune's cut (design-2 §1.4) the new fingerprint is planned from the
    /// anchor, never from the sentence still playing old audio: the chapters before the
    /// anchor's have nothing to plan, and once the playhead has reached the anchor without
    /// a cut, planning starts at the sentence after the playhead's.
    func demand(chapter index: Int, anchor: Int? = nil, aheadSecondsBefore: TimeInterval = 0) -> AheadPlanner.Demand {
        let chapter = chapters[index]
        let chapterIndex = chapter.view.chapter.chapterIndex
        let isPlayheadChapter = index == 0 && chapterIndex == listener.playhead.chapterIndex
        var start = anchor ?? (isPlayheadChapter ? listener.playhead.sentenceIndex : 0)
        var played = anchor == nil && isPlayheadChapter && listener.activity == .playing
            ? listener.playedSecondsInSentence : 0
        if anchor == nil, let retuneStart = retuneStart(in: chapter, isPlayheadChapter: isPlayheadChapter) {
            start = retuneStart
            played = 0
        }
        return AheadPlanner.Demand(
            playheadSentence: start,
            playheadAudioOffset: played,
            stayedSeconds: listener.stayedSeconds,
            inFlight: chapter.inFlight,
            playbackRequestsInFlight: playbackRequestsInFlight,
            downloadRequestsInFlight: downloadRequestsInFlight,
            isAudioPlaying: listener.activity.isAudible,
            aheadSecondsBefore: aheadSecondsBefore,
            excluded: chapter.excluded,
            seeksKeepComing: listener.seeksKeepComing,
            ladder: ladder(in: chapter, start: start))
    }

    /// Where the new fingerprint is planned from in `chapter` while a retune is in force;
    /// nil when planning starts as usual. Nothing before the anchor is ever planned: the
    /// sentences before it play old audio, also after the cut was made (the coordinator cuts
    /// at a boundary ahead of the playhead, so the old item finishes the sentence playing).
    /// Before the cut, once the playhead has reached the anchor (no cut yet), planning
    /// starts at the sentence after the playhead's, which is the next one the new audio can
    /// enter at. After the cut, from the playhead once it has reached the anchor.
    private func retuneStart(in chapter: Chapter, isPlayheadChapter: Bool) -> Int? {
        guard let ramp = listener.ramp, ramp.isRetune else { return nil }
        let chapterIndex = chapter.view.chapter.chapterIndex
        let count = chapter.view.sentences.count
        if chapterIndex < ramp.anchor.chapterIndex { return count }
        let playhead = isPlayheadChapter ? listener.playhead.sentenceIndex : 0
        let anchor = chapterIndex == ramp.anchor.chapterIndex ? ramp.anchor.sentenceIndex : 0
        if ramp.cutDone {
            return playhead >= anchor ? nil : min(anchor, count)
        }
        let afterPlayhead = isPlayheadChapter ? playhead + 1 : 0
        return min(max(anchor, afterPlayhead), count)
    }

    /// The ramp's ladder in `chapter`, in its sentence indices: only in the anchor's
    /// chapter. Before a retune's cut it counts from where planning starts.
    private func ladder(in chapter: Chapter, start: Int) -> AheadPlanner.Ladder? {
        guard let ramp = listener.ramp, ramp.anchor.chapterIndex == chapter.view.chapter.chapterIndex else {
            return nil
        }
        let kind: AheadPlanner.Ladder.Kind = switch ramp.kind {
        case .start: .start
        case .seek: .seek
        case .retune(let cutDone): .retune(cutDone: cutDone)
        }
        let anchor = ramp.isRetune && !ramp.cutDone ? max(start, ramp.anchor.sentenceIndex) : ramp.anchor.sentenceIndex
        return AheadPlanner.Ladder(kind: kind, anchorSentence: anchor)
    }

    /// Audio ahead of the playhead across the chapters loaded: each chapter that is covered
    /// to its end hands its planned seconds on to the next.
    func levels() -> AheadPlanner.Levels? {
        var before: TimeInterval = 0
        var last: AheadPlanner.Levels?
        for index in chapters.indices {
            let levels = planner.levels(coverage: chapters[index].coverage, demand: demand(chapter: index, aheadSecondsBefore: before))
            if levels.frontier != nil { return levels }
            before = levels.plannedAheadSeconds
            last = levels
        }
        return last
    }

    /// The buffer bar's figures (`SchedulerEvent.buffer`).
    func bufferLevel(maxAheadSeconds: TimeInterval? = nil) -> BufferLevel {
        let levels = levels()
        return BufferLevel(
            storedAheadSeconds: levels?.storedAheadSeconds ?? 0, plannedAheadSeconds: levels?.plannedAheadSeconds ?? 0,
            targetAheadSeconds: planner.policy.wantedAheadSeconds(
                playbackRunSeconds: listener.stayedSeconds, maxAheadSeconds: maxAheadSeconds),
            settingAheadSeconds: planner.policy.aheadTargetSeconds)
    }

    // MARK: - What is wanted

    /// The request that would be made if the gate allowed it, and its class; nil when
    /// nothing is wanted now.
    func want() -> (want: Want, priority: PlanningPriority)? {
        guard let first = chapters.first else { return nil }
        var anchor: Int?
        if let local = listener.activity.localVoice, local.sentence.chapterIndex == first.view.chapter.chapterIndex {
            if listener.passedHandoff != nil, retargeted(caps: .none) != nil { return (.handoff, .interactive) }
            switch handoff.step(
                coverage: first.coverage, local: local.handoffPlayhead, lastCheckRoundTrip: listener.lastCheckRoundTrip,
                inFlight: first.inFlight, excluded: first.excluded) {
            case .handOff: return (.handoff, .interactive)
            case .continueFrom(let sentence): anchor = sentence
            case .nothing: return nil
            }
        }
        if listener.previousSentenceRequested, case .request = backfill(pressed: true, caps: .none) {
            return (.backfill(pressed: true), .interactive)
        }
        var before: TimeInterval = 0
        for index in chapters.indices {
            let demand = demand(chapter: index, anchor: index == 0 ? anchor : nil, aheadSecondsBefore: before)
            let coverage = chapters[index].coverage
            let levels = planner.levels(coverage: coverage, demand: demand)
            guard levels.frontier != nil else {
                before = levels.plannedAheadSeconds
                continue
            }
            if let priority = planner.wantedPriority(coverage: coverage, demand: demand) {
                return (.ahead(chapter: index, demand: demand), priority)
            }
            break
        }
        if case .request(_, let priority) = backfill(pressed: false, caps: .none) {
            return (.backfill(pressed: false), priority)
        }
        return nil
    }

    // MARK: - The decision

    /// Asks the gate for this config and, with a text permit, plans the piece under the
    /// permit's caps. A buffering-purpose request is not asked for while the latest path
    /// report does not satisfy its allowance.
    func decide(gate: CloudGate<String>, now: TimeInterval, report: NetworkPathReport?) -> Decision {
        guard let (want, priority) = want() else { return .nothing(wakeAt: nil) }
        let purpose: TextPurpose = switch priority {
        case .interactive: .interactive
        case .playback: .playback
        case .download: .buffering
        }
        let network = purpose == .buffering ? bufferingAllowance : .unrestricted
        if let report, !network.isSatisfied(by: report) { return .nothing(wakeAt: nil) }

        let stored = levels()?.storedAheadSeconds ?? 0
        let buffered = listener.activity == .playing ? stored : 0
        let action = gate.nextAction(
            for: config.id, purpose: purpose, now: now, demand: audioDemand(bufferedSeconds: buffered, priority: priority),
            userSize: config.config.requestSize)
        switch action {
        case .sendNothing(let hold, let wakeAt):
            return .nothing(wakeAt: wakeAt, hold: hold)
        case .runReachabilityCheck(let permit):
            return .check(permit)
        case .sendText(let permit):
            guard let planned = plan(want, caps: permit.planningCaps),
                  (planned.priority == .download) == (permit.purpose == .buffering) else { return .nothing(wakeAt: nil) }
            let wantedAhead = planner.policy.wantedAheadSeconds(
                playbackRunSeconds: listener.stayedSeconds, maxAheadSeconds: permit.planningCaps.maxAheadSeconds)
            return .text(TextPlan(
                permit: permit, piece: planned.piece, priority: planned.priority, chapter: planned.chapter,
                handoff: planned.handoff, network: network, isPlaying: listener.activity.isAudible,
                bufferedSeconds: buffered, deficitSeconds: max(0, wantedAhead - buffered),
                isLadderStep: planned.isLadderStep))
        }
    }

    /// PLAN 6.7 rule 2 "when checks run at all": what the gate is told about playback.
    func audioDemand(bufferedSeconds: TimeInterval, priority: PlanningPriority) -> AudioDemand {
        // The far part of the ahead buffer is the only buffering there is before M6's jobs:
        // it is what a buffering-purpose permit is asked for.
        let farAheadOnly = priority == .download
        switch listener.activity {
        case .idle, .paused:
            return .paused
        case .playing:
            return AudioDemand(
                isPlaying: true, bufferedSeconds: bufferedSeconds, bufferAtTarget: farAheadOnly,
                hasUnfinishedBufferingJob: farAheadOnly)
        case .waitingForNetwork:
            return AudioDemand(isPlaying: false, isWaitingForNetwork: true, bufferedSeconds: 0)
        case .localVoice:
            return AudioDemand(isPlaying: true, localVoiceActive: true, bufferedSeconds: 0)
        }
    }

    private struct Planned {
        let piece: PlannedPiece
        let priority: PlanningPriority
        let chapter: ChapterView
        let handoff: HandoffPlanner.Target?
        var isLadderStep = false
    }

    /// The piece for `want` under the permit's caps, handed over unchanged.
    private func plan(_ want: Want, caps: PlanningCaps) -> Planned? {
        guard let first = chapters.first else { return nil }
        switch want {
        case .handoff:
            guard let local = listener.activity.localVoice else { return nil }
            if let target = retargeted(caps: caps) {
                return Planned(piece: target.piece, priority: .interactive, chapter: first.view, handoff: target)
            }
            switch handoff.limited(by: caps).step(
                coverage: first.coverage, local: local.handoffPlayhead, lastCheckRoundTrip: listener.lastCheckRoundTrip,
                lastDeliveredCharacters: caps.lastDeliveredCharacters, inFlight: first.inFlight, excluded: first.excluded) {
            case .handOff(let target):
                return Planned(piece: target.piece, priority: .interactive, chapter: first.view, handoff: target)
            case .continueFrom(let sentence):
                return ahead(chapter: 0, demand: demand(chapter: 0, anchor: sentence), caps: caps)
            case .nothing:
                return nil
            }
        case .ahead(let chapter, let demand):
            return ahead(chapter: chapter, demand: demand, caps: caps)
        case .backfill(let pressed):
            guard case .request(let piece, let priority) = backfill(pressed: pressed, caps: caps) else { return nil }
            return Planned(piece: piece, priority: priority, chapter: first.view, handoff: nil)
        }
    }

    private func ahead(chapter index: Int, demand: AheadPlanner.Demand, caps: PlanningCaps) -> Planned? {
        let chapter = chapters[index]
        guard case .request(let piece, let priority) = planner.next(coverage: chapter.coverage, demand: demand, caps: caps)
        else { return nil }
        let isLadderStep = planner.ladderProgress(coverage: chapter.coverage, demand: demand)?.nextStep != nil
        return Planned(piece: piece, priority: priority, chapter: chapter.view, handoff: nil, isLadderStep: isLadderStep)
    }

    /// PLAN 6.2 back-fill: the run before the seek target, on "上一句" or, with a behind
    /// setting that keeps the chapter, at download priority after 3 s.
    private func backfill(pressed: Bool, caps: PlanningCaps) -> AheadPlanner.Decision {
        guard let first = chapters.first, let target = listener.seekTarget,
              target.chapterIndex == first.view.chapter.chapterIndex else { return .wait(.notWanted) }
        return planner.backfill(
            coverage: first.coverage, before: target.sentenceIndex, previousSentencePressed: pressed,
            stayedSeconds: listener.stayedSeconds, inFlight: first.inFlight + first.excluded, caps: caps)
    }

    /// The re-set hand-off target after the on-device voice passed the last one.
    private func retargeted(caps: PlanningCaps) -> HandoffPlanner.Target? {
        guard let passed = listener.passedHandoff, let local = listener.activity.localVoice,
              let first = chapters.first else { return nil }
        return handoff.limited(by: caps).retarget(
            after: passed, coverage: first.coverage, local: local.handoffPlayhead,
            lastCheckRoundTrip: listener.lastCheckRoundTrip, lastDeliveredCharacters: caps.lastDeliveredCharacters,
            inFlight: first.inFlight + first.excluded)
    }
}
