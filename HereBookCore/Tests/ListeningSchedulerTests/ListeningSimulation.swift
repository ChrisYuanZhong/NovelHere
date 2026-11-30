import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

/// The listener and the scripted link of `Tests/IntegrationTests/ListeningRig.swift`, around
/// the real scheduler: a clock that moves in steps, responses that arrive after a latency
/// the script decides, and a listener that plays what `chapterAudio(for:)` says is there,
/// waits for the network when nothing is, and switches to the on-device voice after the
/// grace. Every request is checked against PLAN 12's invariants as it is sent.
///
/// The audio of every response is the fixture's real Azure answer, repeated to about the
/// length the text would have (0.2 s per character at 1×, divided by the speed the request
/// names: the voice makes the speed, design-2 §1.7), so the real analysis runs on every
/// piece. Playback plays it at 1×. The words do not match the text except in the fixture's own paragraph: sentence
/// offsets inside a piece are the aligner's guesses, so only whole pieces and their total
/// length mean anything here (enough for buffer levels, never for highlight).
final class ListeningSimulation {
    enum Mode: Equatable { case waiting, cloud, local }

    /// What the link does with one request.
    enum Answer {
        /// A whole 200 with audio of about the text's length, after the latency.
        case whole
        /// A 200 cut after this share of its audio.
        case cut(share: Double)
        case status(Int)
        /// The body left and nothing came back: possibly sent, after the 10 s idle timeout.
        case noAnswer
    }

    struct SentRecord {
        let index: Int
        let time: TimeInterval
        let configID: String
        let characters: Int
        let counted: Int
        let range: Range<Int>?
        let chapter: Int
    }

    let harness: SchedulerHarness
    var rate: Double
    var graceSeconds: TimeInterval = 4
    var voice: VoicePreference = .automatic
    /// The coordinator's request ramp (design-2 §2.3), sent with every demand.
    var ramp: Ramp?
    /// The coordinator's config revision (design-2 §8.3).
    var configRevision: UInt64 = 0
    /// Seconds from sending to the whole answer (PLAN 6: 0.5 s + 10 ms per character).
    var latency: (Int) -> TimeInterval = { 0.5 + 0.01 * Double($0) }
    var answer: (Int, SynthesisRequest, TimeInterval) -> Answer = { _, _, _ in .whole }

    private(set) var mode = Mode.waiting
    private(set) var playhead: SentencePosition
    private var offset: TimeInterval = 0
    private(set) var stayed: TimeInterval = 0
    private var stalled: TimeInterval = 0
    private(set) var generation: UInt64 = 1
    private var waitingSince: TimeInterval
    private var pending: [(at: TimeInterval, index: Int, events: [SynthesisEvent])] = []
    private var seen = 0

    private(set) var sent: [SentRecord] = []
    private(set) var violations: [String] = []
    private(set) var underruns: [TimeInterval] = []
    private(set) var localVoiceSeconds: TimeInterval = 0
    /// The most timers the scheduler had armed at the end of any step.
    private(set) var mostTimersArmed = 0

    init(harness: SchedulerHarness, rate: Double = 1, start: SentencePosition = SentencePosition(chapterIndex: 0, sentenceIndex: 0)) {
        self.harness = harness
        self.rate = rate
        playhead = start
        waitingSince = harness.clock.now()
        seen = harness.requests.count       // requests made before are the test's to answer
    }

    var now: TimeInterval { harness.clock.now() }

    // MARK: - The listener

    /// Cold start at the playhead: a playback command and the first demand. With `ramp`,
    /// the start ladder of design-2 §2.2 anchored at the playhead.
    func press(ramp: Bool = false) async {
        if ramp { self.ramp = .start(anchor: playhead) }
        await harness.scheduler.trigger(.playbackCommand(startsPlayback: true))
        await sendDemand()
    }

    /// A speed commit while playing, as the coordinator makes it (design-2 §1.4): the
    /// retune ladder anchored at `anchor`, the cut not yet made. Nothing played changes.
    func release(rate: Double, anchor: SentencePosition) async {
        self.rate = rate
        ramp = .retune(anchor: anchor, cutDone: false)
        await sendDemand()
    }

    /// The coordinator's cut to the new audio: the ramp's cut is done and the stay starts
    /// again.
    func cut() async {
        ramp = ramp?.afterCut
        stayed = 0
        await sendDemand()
    }

    /// The playhead, as the coordinator would anchor a retune: the next sentence.
    var nextSentence: SentencePosition {
        SentencePosition(chapterIndex: playhead.chapterIndex, sentenceIndex: playhead.sentenceIndex + 1)
    }

    /// A seek or skip to `target`: a playback command for the gate, a new seek generation.
    func seek(to target: SentencePosition) async {
        playhead = target
        offset = 0
        stayed = 0
        stalled = 0
        generation += 1
        mode = .waiting
        waitingSince = now
        await harness.scheduler.trigger(.playbackCommand(startsPlayback: false))
        await sendDemand()
    }

    func run(until end: TimeInterval, step: TimeInterval = 0.5) async {
        while now + step <= end + 1e-9 {
            harness.clock.advance(by: step)
            await collectRequests()
            await deliverDue()
            await play(step)
            await sendDemand()
            await harness.scheduler.runDueWork()
            await harness.settle()
            await collectRequests()
            mostTimersArmed = max(mostTimersArmed, harness.clock.sleeperCount)
        }
    }

    func run(for seconds: TimeInterval, step: TimeInterval = 0.5) async {
        await run(until: now + seconds, step: step)
    }

    var activity: ListeningActivity {
        switch mode {
        case .waiting: .waitingForNetwork(since: waitingSince)
        case .cloud: .playing
        case .local: .localVoice(LocalVoicePlayhead(
            sentence: playhead, remainingSeconds: 1, secondsPerCharacter: SynthesisSeeds.audioSecondsPerCharacter / rate))
        }
    }

    private func sendDemand() async {
        await harness.scheduler.update(ListeningDemand(
            bookID: TestBook.id, playhead: playhead, playedSecondsInSentence: mode == .cloud ? offset : 0,
            activity: activity, rate: rate, stayedSeconds: stayed, seekGeneration: generation, voice: voice,
            ramp: ramp, configRevision: configRevision))
    }

    private func play(_ step: TimeInterval) async {
        guard let audio = await harness.scheduler.chapterAudio(
            for: ChapterKey(bookID: TestBook.id, chapterIndex: playhead.chapterIndex)) else { return }
        let sentences = audio.sentences
        switch mode {
        case .waiting:
            switch audio.source(forSentence: playhead.sentenceIndex) {
            case .stored, .arriving, .skipped: mode = .cloud
            case .localOnly: mode = .local
            case .missing:
                stalled += step
                if stalled >= graceSeconds { mode = .local }
            }
        case .cloud, .local:
            stayed += step
            if mode == .local { localVoiceSeconds += step }
            // Cloud audio is made at the speed; the on-device voice speaks at it.
            var budget = mode == .local ? step * rate : step
            while budget > 1e-9, playhead.sentenceIndex < sentences.count {
                let source = audio.source(forSentence: playhead.sentenceIndex)
                if mode == .cloud, case .missing = source {
                    mode = .waiting
                    waitingSince = now
                    stalled = 0
                    underruns.append(now)
                    return
                }
                if mode == .cloud, case .localOnly = source { mode = .local }
                let length = duration(of: playhead.sentenceIndex, in: audio, source: source)
                if length - offset > budget {
                    offset += budget
                    budget = 0
                } else {
                    budget -= max(0, length - offset)
                    offset = 0
                    playhead.sentenceIndex += 1
                    if mode == .local, playhead.sentenceIndex < sentences.count,
                       isCloud(audio.source(forSentence: playhead.sentenceIndex)) {
                        mode = .cloud
                    }
                }
            }
            if playhead.sentenceIndex >= sentences.count {
                playhead = SentencePosition(chapterIndex: playhead.chapterIndex + 1, sentenceIndex: 0)
                offset = 0
            }
        }
    }

    private func isCloud(_ source: SentenceAudioSource) -> Bool {
        switch source {
        case .stored, .arriving: true
        case .skipped, .localOnly, .missing: false
        }
    }

    private func duration(of sentence: Int, in audio: ChapterAudio, source: SentenceAudioSource) -> TimeInterval {
        if case .stored(let voice, _) = source, let stored = audio.voices[voice].coverage.duration(ofSentence: sentence) {
            return stored
        }
        let estimate = Double(audio.sentences[sentence].characterCount) * SynthesisSeeds.audioSecondsPerCharacter
        if case .localOnly = source { return estimate }
        return estimate / PlaybackRate.clamped(rate)
    }

    // MARK: - The link

    private func collectRequests() async {
        let requests = harness.requests
        while seen < requests.count {
            let sentRequest = requests[seen]
            let index = seen
            seen += 1
            await check(sentRequest, index: index)
            let start = sentRequest.at
            let finish = start + latency(sentRequest.request.text.count)
            let events: [SynthesisEvent] = switch answer(index, sentRequest.request, start) {
            case .whole: Responses.whole(audio(for: sentRequest.request), chunks: 3, start: start, end: finish)
            case .cut(let share):
                Responses.cut(cutAudio(audio(for: sentRequest.request), share: share), start: start, end: finish)
            case .status(let status): Responses.status(status, start: start)
            case .noAnswer: Responses.noAnswer(start: start, end: start + RetryDefaults.idleTimeoutSeconds)
            }
            let delay: TimeInterval = switch answer(index, sentRequest.request, start) {
            case .noAnswer: RetryDefaults.idleTimeoutSeconds
            case .status: 0.2
            default: finish - start
            }
            pending.append((start + delay, index, events))
        }
    }

    private func deliverDue() async {
        let due = pending.filter { $0.at <= now + 1e-9 }
        pending.removeAll { $0.at <= now + 1e-9 }
        for entry in due {
            harness.provider.deliver(entry.events, to: entry.index)
        }
        if !due.isEmpty { await harness.settle() }
    }

    private func audio(for request: SynthesisRequest) -> Data {
        let speed = request.config.serverRate.flatMap(Double.init) ?? 1
        let seconds = Double(request.text.count) * SynthesisSeeds.audioSecondsPerCharacter / speed
        return Fixture.audio(copies: Int((seconds / Fixture.audioSeconds).rounded()))
    }

    private func cutAudio(_ audio: Data, share: Double) -> Data {
        audio.prefix(Int(Double(audio.count) * min(max(share, 0), 1)))
    }

    /// PLAN 12's invariants on every text request, from the scheduler's own state as it was
    /// sent: a path, a passed check in the previous 5 s outside `healthy`, one request in
    /// flight outside `healthy`.
    private func check(_ sentRequest: ScriptedProvider.Sent, index: Int) async {
        let request = sentRequest.request
        let gate = await harness.scheduler.gate
        let configID = harness.configID(forHost: request.session.host)
        let state = configID.flatMap { gate.state(for: $0, now: sentRequest.at) }
        if harness.monitor.currentPath == NetworkPath.none {
            violations.append("text \(index) with no path at \(sentRequest.at)")
        }
        if let state, state != .healthy {
            let passed = harness.checks.contains { check in
                check.passed && check.at <= sentRequest.at
                    && sentRequest.at - check.at <= RetryDefaults.checkValiditySeconds + 1e-9
            }
            if !passed { violations.append("text \(index) in \(state) at \(sentRequest.at) without a passed check") }
            let inFlight = gate.textsInFlight.filter { $0.host == request.session.host }.count
            if inFlight > 1 { violations.append("\(inFlight) requests in flight in \(state) at \(sentRequest.at)") }
        }
        let piece = await harness.piece(of: index)
        sent.append(SentRecord(
            index: index, time: sentRequest.at, configID: configID ?? "?", characters: request.text.count,
            counted: BillableCounter.count(text: request.text, config: request.config), range: piece?.range,
            chapter: piece?.chapter ?? playhead.chapterIndex))
    }

    // MARK: - Figures

    /// The most request starts in any rolling 60 s (PLAN 6.5: at most 18 per key).
    var mostStartsInAnyMinute: Int {
        sent.indices.map { first in sent[first...].prefix { $0.time - sent[first].time < 60 }.count }.max() ?? 0
    }

    func sent(from start: TimeInterval, to end: TimeInterval) -> [SentRecord] {
        sent.filter { $0.time >= start && $0.time < end }
    }

    func checks(from start: TimeInterval, to end: TimeInterval) -> Int {
        harness.checks.count { $0.at >= start && $0.at < end }
    }

    /// Stored audio ahead of the playhead, as the scheduler last told it.
    func bufferedSeconds() async -> TimeInterval {
        await harness.scheduler.lastBuffer.storedAheadSeconds
    }
}
