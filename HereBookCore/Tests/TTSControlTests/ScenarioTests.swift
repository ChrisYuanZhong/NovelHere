import CoreModel
import Foundation
import Testing
@testable import TTSControl

// Deterministic simulations of PLAN.md §6.7 (draft 6): a scripted link, a listener with a
// buffer, the real gate and the real limiter, stepped in quarter seconds. Each run asserts
// the invariants of §12 on every request it sends; each test then bounds what was sent and
// what was lost. Set HB_SIM_REPORT=1 to print the figures of every run.

/// What the scripted link does with one text request.
private enum Fate {
    case complete
    /// The request left and nothing came back; the 10 s idle timeout ends it `after`
    /// seconds after it was sent.
    case lost(after: TimeInterval)
    /// 200, then the stream stops after `after` seconds with this much audio delivered.
    case cut(after: TimeInterval, deliveredCharacters: Int)
    case status(Int, ServerHints = .none)
    case neverSent
}

private struct Simulation {
    static let host = HostKey("westus.tts.speech.microsoft.com")
    /// Seconds of audio per character at 1x (PLAN §6).
    static let secondsPerCharacter = 0.214
    /// Bytes per character of the measured MP3 (an 80-character piece is 97,056 bytes).
    static let bytesPerCharacter = 1213

    /// Time for a response of `characters` to arrive in full on a good link.
    static func latency(_ characters: Int) -> TimeInterval { 0.5 + 0.010 * TimeInterval(characters) }

    // The script.
    var path: (TimeInterval) -> NetworkPath = { _ in .wifi }
    /// Nil: the check gets no answer (3 s).
    var check: (TimeInterval) -> CheckResult? = { _ in .ok }
    var text: (_ config: String, _ start: TimeInterval, _ duration: TimeInterval, _ characters: Int) -> Fate = { _, _, _, _ in .complete }
    var events: [(at: TimeInterval, fire: (inout CloudGate<String>, TimeInterval) -> Void)] = []

    // The listener and the planner.
    var userSize = 700
    var sentenceCharacters = 25
    var targetSeconds: TimeInterval = 600
    var buffered: TimeInterval
    var isPlaying = true
    /// Characters a buffering job still has to fetch.
    var jobCharacters = 0
    var grace: TimeInterval = 4
    /// How long an error status takes to come back.
    var statusLatency: TimeInterval = 0.1
    let step: TimeInterval = 0.25

    // Results.
    struct TextStart { var time: TimeInterval; var config: String; var characters: Int; var state: CloudState; var isProbe: Bool }
    private(set) var texts: [TextStart] = []
    private(set) var checks: [(time: TimeInterval, passed: Bool)] = []
    private(set) var losses: [(time: TimeInterval, counted: Int)] = []
    private(set) var receivedCounted = 0
    private(set) var deliveredCharacters = 0
    private(set) var localVoiceSeconds: TimeInterval = 0
    private(set) var violations: [String] = []
    private(set) var selections: [(time: TimeInterval, config: String)] = []
    private(set) var maxInFlightOutsideHealthy = 0
    var gate: CloudGate<String>

    private let clock = ManualTimeSource()
    private let limiter: SlidingWindowRateLimiter
    private var generator = SplitMix64(seed: 42)
    private var tick = 0
    private var lastPath: NetworkPath?
    private var lastPassedCheckAt: TimeInterval?
    private var staleReportCleared = false
    private var stalledFor: TimeInterval = 0
    private var localVoice = false
    private var current: String?
    private let configs: [String]

    private struct PendingText {
        var token: TextToken<String>
        var purpose: TextPurpose
        var characters: Int
        var finishAt: TimeInterval
        var result: TextResult
        var keptCharacters: Int
    }
    private var pendingTexts: [PendingText] = []
    private var pendingChecks: [(token: CheckToken, finishAt: TimeInterval, result: CheckResult)] = []

    init(configs: [String] = ["a"], buffered: TimeInterval = 600, tier: ConfigTier = .unknown, policy: CloudGate<String>.Policy = .init()) {
        self.configs = configs
        self.buffered = buffered
        gate = CloudGate(policy: policy)
        limiter = SlidingWindowRateLimiter(clock: clock)
        var health = ProviderHealth.Configuration()
        health.cooldownJitterFraction = 0
        for config in configs {
            gate.register(config, host: Self.host, tier: tier, healthConfiguration: health)
        }
    }

    var now: TimeInterval { TimeInterval(tick) * step }
    var lostCounted: Int { losses.reduce(0) { $0 + $1.counted } }
    func lost(from start: TimeInterval, to end: TimeInterval) -> Int {
        losses.reduce(0) { $1.time >= start && $1.time < end ? $0 + $1.counted : $0 }
    }
    func texts(from start: TimeInterval, to end: TimeInterval) -> [TextStart] { texts.filter { $0.time >= start && $0.time < end } }
    func checks(from start: TimeInterval, to end: TimeInterval) -> [TimeInterval] { checks.filter { $0.time >= start && $0.time < end }.map(\.time) }
    var isOnLocalVoice: Bool { localVoice }

    /// The most checks the gate may ask for (decision 80): one before each text request, and
    /// inside each gap after a loss, while the on-device voice stands in, one at the loss and
    /// then one a minute until the next text request.
    var mostChecksOnTheSchedule: Int {
        let gaps = losses.map { loss in (texts.first { $0.time > loss.time }?.time ?? now) - loss.time }
        return texts.count + gaps.map { Int(($0 / RetryDefaults.gapCheckIntervalSeconds).rounded(.up)) }.reduce(0, +)
    }

    private var pendingAudio: TimeInterval {
        pendingTexts.reduce(0) { $0 + ($1.purpose == .buffering ? 0 : TimeInterval($1.characters) * Self.secondsPerCharacter) }
    }

    private var demand: AudioDemand {
        let pendingJob = pendingTexts.reduce(0) { $0 + ($1.purpose == .buffering ? $1.characters : 0) }
        return AudioDemand(
            isPlaying: isPlaying && (buffered > 0 || localVoice),
            isWaitingForNetwork: isPlaying && buffered <= 0 && !localVoice,
            localVoiceActive: localVoice,
            bufferedSeconds: buffered,
            bufferAtTarget: buffered + pendingAudio >= effectiveTarget,
            hasUnfinishedBufferingJob: jobCharacters - pendingJob > 0)
    }

    /// The ahead target, cut to ~2 minutes while the current config stands in for a higher
    /// one that is only rate-limited (the planner applies the gate's cap to its target).
    private var effectiveTarget: TimeInterval {
        min(targetSeconds, current.flatMap { gate.lowerConfigCap(for: $0)?.aheadSeconds } ?? .infinity)
    }

    /// Whole sentences that fit the cap; a single sentence when none does.
    private func planned(_ cap: Int) -> Int {
        max(sentenceCharacters, cap / sentenceCharacters * sentenceCharacters)
    }

    mutating func run(until end: TimeInterval) {
        while now <= end {
            clock.advance(by: now - clock.now())
            reportPath()
            for event in events where event.at == now { event.fire(&gate, now) }
            noteBytes()
            finishDue()
            listen()
            act()
            tick += 1
        }
    }

    private mutating func reportPath() {
        let reported = path(now)
        guard reported != lastPath else { return }
        lastPath = reported
        staleReportCleared = false
        let running = gate.pathChanged(to: reported, now: now)
        // Rule 5: a request whose interface is gone gets no more bytes; it is canceled
        // after 3 s of silence and reported as canceled because its network went away.
        for token in running {
            guard let index = pendingTexts.firstIndex(where: { $0.token == token }) else { continue }
            let at: TimeInterval
            switch gate.cancellationAdvice(for: token, now: now) {
            case .leaveRunning: continue
            case .recheck(let time): at = time
            case .mayCancel: at = now
            }
            pendingTexts[index].finishAt = at
            pendingTexts[index].result = .possiblySent(canceledBecauseNetworkWentAway: true)
            pendingTexts[index].keptCharacters = 0
        }
        for index in pendingChecks.indices {
            pendingChecks[index].finishAt = now
            pendingChecks[index].result = .noAnswer
        }
    }

    /// A response that is on its way delivers bytes as long as its interface is there.
    private mutating func noteBytes() {
        for pending in pendingTexts where now >= pending.token.startedAt + 0.5 && pending.finishAt > now {
            guard pending.result.outcome == .complete || pending.result.outcome == .startedThenDropped,
                  gate.cancellationAdvice(for: pending.token, now: now) == .leaveRunning else { continue }
            gate.noteBytesReceived(pending.token, now: now)
        }
    }

    private mutating func finishDue() {
        let now = now
        for pending in pendingChecks where pending.finishAt <= now {
            if case .passed = gate.finishCheck(pending.token, result: pending.result, now: now) {
                lastPassedCheckAt = now
                if lastPath == NetworkPath.none { staleReportCleared = true }
            }
        }
        pendingChecks.removeAll { $0.finishAt <= now }

        for pending in pendingTexts.filter({ $0.finishAt <= now }).sorted(by: { $0.finishAt < $1.finishAt }) {
            guard let settlement = gate.finishText(
                pending.token, result: pending.result, limiterUsage: limiter.usage(), now: now, using: &generator
            ) else {
                violations.append("a token was not accepted back")
                continue
            }
            limiter.settle(settlement.ticket, refund: settlement.refundLimiterSlot)
            if settlement.wasRateLimited { limiter.noteRateLimited() }
            if settlement.usage.lost > 0 { losses.append((now, settlement.usage.lost)) }
            receivedCounted += settlement.usage.received
            guard settlement.usage.received > 0 else { continue }
            deliveredCharacters += pending.keptCharacters
            if pending.purpose == .buffering {
                jobCharacters -= pending.keptCharacters
            } else {
                buffered += TimeInterval(pending.keptCharacters) * Self.secondsPerCharacter
            }
        }
        pendingTexts.removeAll { $0.finishAt <= now }
    }

    private mutating func listen() {
        guard isPlaying, tick > 0 else { return }
        if buffered > 0 {
            buffered = max(0, buffered - step)
            stalledFor = 0
            localVoice = false
        } else {
            stalledFor += step
            if stalledFor >= grace {
                localVoice = true
                localVoiceSeconds += step
            }
        }
    }

    private mutating func act() {
        if case .use(let config) = gate.selection(current: current, now: now, bufferedSeconds: buffered), config != current {
            current = config
            selections.append((now, config))
        }
        guard let current, let currentIndex = configs.firstIndex(of: current) else { return }
        // The current config, and every config above it so that it is probed and preferred
        // again once it is usable.
        for config in configs[...currentIndex] {
            var rounds = 0
            while rounds < 4, actOnce(config) { rounds += 1 }
        }
    }

    /// True when a text request was started and another may follow.
    private mutating func actOnce(_ config: String) -> Bool {
        let demand = demand
        let purpose: TextPurpose = demand.playbackNeedsAudio ? .playback : .buffering
        let action = gate.nextAction(for: config, purpose: purpose, now: now, demand: demand, userSize: userSize)
        let noPath = lastPath == NetworkPath.none && !staleReportCleared
        switch action {
        case .sendNothing(let reason, let wakeAt):
            if noPath, demand.needsAudio, action != .sendNothing(.offline, wakeAt: nil) {
                violations.append("with no path the gate answered \(reason) / \(String(describing: wakeAt)) at \(now)")
            }
            if let wakeAt, wakeAt <= now { violations.append("wake time \(wakeAt) is not after \(now)") }
            return false

        case .runReachabilityCheck(let permit):
            if noPath, !permit.isForced { violations.append("a check was allowed with no path at \(now)") }
            guard let token = gate.beginCheck(permit, now: now) else {
                violations.append("a fresh check permit was refused")
                return false
            }
            // A forced check is answered by the real network, whatever the monitor reported.
            let result = noPath && !permit.isForced ? nil : check(now)
            checks.append((now, result.map { ReachabilityCheck.verdict(for: $0) != .failed } ?? false))
            pendingChecks.append((token, now + (result == nil ? 3 : 0.1), result ?? .noAnswer))
            return false

        case .sendText(let permit):
            guard case .granted(let ticket) = limiter.tryAcquire(
                purpose.requestClass, isPlaying: demand.isPlaying, bufferedSeconds: buffered,
                deficitSeconds: targetSeconds - buffered
            ) else { return false }
            var characters = planned(permit.maxCharacters)
            if purpose == .buffering { characters = min(characters, max(sentenceCharacters, jobCharacters)) }
            let state = gate.state(for: config, now: now) ?? .configError
            let inFlightBefore = gate.textsInFlight.count { $0.host == Self.host }
            guard let token = gate.beginText(permit, characters: characters, counted: counted(characters), ticket: ticket, now: now) else {
                violations.append("a fresh text permit was refused at \(now)")
                limiter.refund(ticket)
                return false
            }

            // The invariants of PLAN §12, on every text request.
            if noPath { violations.append("text was sent with no path at \(now)") }
            if state != .healthy {
                if lastPassedCheckAt.map({ now - $0 > RetryDefaults.checkValiditySeconds }) ?? true {
                    violations.append("text in \(state) at \(now) without a passed check in the previous 5 s")
                }
                maxInFlightOutsideHealthy = max(maxInFlightOutsideHealthy, inFlightBefore + 1)
                if characters > max(sentenceCharacters, permit.maxCharacters) { violations.append("piece above its cap") }
            }
            texts.append(TextStart(time: now, config: config, characters: characters, state: state, isProbe: permit.isProbe))

            let duration = Self.latency(characters)
            var pending = PendingText(
                token: token, purpose: purpose, characters: characters, finishAt: now + duration,
                result: .complete(), keptCharacters: characters)
            switch text(config, now, duration, characters) {
            case .complete:
                break
            case .lost(let after):
                pending.finishAt = now + after
                pending.result = .possiblySent()
                pending.keptCharacters = 0
            case .cut(let after, let delivered):
                // A broken transfer keeps nothing (decision 81).
                pending.finishAt = now + after
                pending.result = .dropped(deliveredCharacters: delivered)
                pending.keptCharacters = 0
            case .status(let status, let hints):
                pending.finishAt = now + statusLatency
                pending.result = .http(status, hints: hints)
                pending.keptCharacters = 0
            case .neverSent:
                pending.finishAt = now
                pending.result = .neverSent(.connection)
                pending.keptCharacters = 0
            }
            pendingTexts.append(pending)
            return true
        }
    }

    /// No more than 18 request starts in any rolling 60 s (PLAN 6.5).
    var busiestMinute: Int {
        texts.map { start in texts.count { $0.time <= start.time && $0.time + 60 > start.time } }.max() ?? 0
    }

    func report(_ name: String, hours: [ClosedRange<Int>] = []) {
        guard ProcessInfo.processInfo.environment["HB_SIM_REPORT"] != nil else { return }
        let minutes = now / 60
        print("SIM \(name): \(Int(minutes)) min | text requests \(texts.count) (probes \(texts.count { $0.isProbe })) | checks \(checks.count)"
            + " (passed \(checks.count { $0.passed })) | counted lost \(lostCounted) in \(losses.count) losses | counted received \(receivedCounted)"
            + " | characters delivered \(deliveredCharacters) | on-device voice \(Int(localVoiceSeconds)) s | busiest minute \(busiestMinute)")
        guard ProcessInfo.processInfo.environment["HB_SIM_REPORT"] == "2" else { return }
        print("  texts: " + texts.prefix(ProcessInfo.processInfo.environment["HB_SIM_FULL"] == nil ? 60 : 400).map { "\($0.time):\($0.config)\($0.characters)\($0.isProbe ? "p" : "")[\($0.state)]" }.joined(separator: " "))
        print("  checks: " + checks.prefix(80).map { "\($0.time)\($0.passed ? "+" : "-")" }.joined(separator: " "))
        print("  losses: " + losses.prefix(60).map { "\($0.time):\($0.counted)" }.joined(separator: " "))
        print("  selections: \(selections)  violations: \(violations.prefix(5))")
    }
}

/// Fates of a link that is up for `up` seconds out of every `period`.
private func intermittent(up: TimeInterval, period: TimeInterval) -> (isUp: (TimeInterval) -> Bool, text: (String, TimeInterval, TimeInterval, Int) -> Fate) {
    let isUp: (TimeInterval) -> Bool = { $0.truncatingRemainder(dividingBy: period) < up }
    return (isUp, { _, start, duration, _ in
        let phase = start.truncatingRemainder(dividingBy: period)
        guard phase < up else { return .lost(after: RetryDefaults.idleTimeoutSeconds) }
        // The link dies while the response is on its way: nothing more arrives.
        return phase + duration < up ? .complete : .lost(after: (up - phase) + RetryDefaults.idleTimeoutSeconds)
    })
}

/// A link on which the check passes but every response over ~50 KB is cut.
private func cutAbove50KB(_ config: String, _ start: TimeInterval, _ duration: TimeInterval, _ characters: Int) -> Fate {
    let limit = 50_000
    guard characters * Simulation.bytesPerCharacter > limit else { return .complete }
    let delivered = limit / Simulation.bytesPerCharacter   // 41 characters of audio
    return .cut(after: duration * TimeInterval(delivered) / TimeInterval(characters), deliveredCharacters: delivered)
}

@Suite struct OutageScenarios {
    /// (a) The owner's lift: 3 minutes with no path, a 10-minute buffer.
    @Test func threeMinutesWithNoPathSendNothingOfAnyKind() {
        var sim = Simulation()
        sim.path = { (60..<240).contains($0) ? .none : .wifi }
        sim.run(until: 600)
        sim.report("(a) no path for 3 min")

        #expect(sim.violations.isEmpty, "\(sim.violations)")   // includes "offline, and no wake time" on every tick
        #expect(sim.texts(from: 60, to: 240).isEmpty)
        #expect(sim.checks(from: 60, to: 240).isEmpty)
        #expect(sim.lostCounted == 0)
        // The buffer covered the outage: no fallback voice.
        #expect(sim.localVoiceSeconds == 0)
        // On the path change: one check, then one small piece, then growing sizes.
        #expect(sim.checks(from: 240, to: 241) == [240])
        let after = sim.texts(from: 240, to: 600)
        #expect(after.first?.time == 240.25)
        #expect(after.map(\.characters).prefix(5) == [75, 150, 300, 600, 700])
        #expect(sim.gate.state(for: "a", now: sim.now) == .healthy)
    }

    /// (a') The same with requests in flight when the path goes: only those can be lost.
    /// Below low water two playback requests may be in flight while healthy (§6.3).
    @Test func onlyWhatIsInFlightIsLostWhenThePathGoes() {
        var sim = Simulation(buffered: 0)
        sim.path = { (10..<190).contains($0) ? .none : .wifi }
        sim.run(until: 400)
        sim.report("(a') path lost with requests in flight")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.texts(from: 10, to: 190).isEmpty && sim.checks(from: 10, to: 190).isEmpty)
        #expect(sim.losses.count <= 2)
        #expect(sim.lostCounted <= 2 * counted(700))
        // They were canceled because their network went away: rule 6 counts them, rule 4
        // opens no gap, so the piece follows the path's return at once.
        #expect(sim.checks(from: 190, to: 191) == [190])
        #expect(sim.texts(from: 190, to: 400).first?.time == 190.25)
    }

    /// (b) 30 minutes "satisfied" but dead: Wi-Fi without internet.
    @Test func thirtyMinutesSatisfiedButDeadSendNoTextAndChecksDecay() {
        var sim = Simulation()
        let dead: (TimeInterval) -> Bool = { (60..<1860).contains($0) }
        sim.check = { dead($0) ? nil : .ok }
        sim.text = { _, start, _, _ in dead(start) ? .lost(after: 10) : .complete }   // anything sent into it would be lost
        sim.run(until: 1859.75)
        sim.report("(b) satisfied but dead for 30 min")

        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.texts(from: 60, to: 1860).isEmpty)
        #expect(sim.lostCounted == 0)
        // Checks: none until audio is wanted again, then the decay with a comfortable
        // buffer (30 s apart for the first 10 minutes), then one a minute.
        // (A failed check takes its 3 s timeout here; intervals run from its end.)
        let times = sim.checks(from: 60, to: 1860)
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }
        #expect(gaps.prefix(19).allSatisfy { $0 == 33 })
        #expect(gaps.dropFirst(19).allSatisfy { $0 == 63 })
        #expect(times.count == 37)   // against 360 at a fixed 5 s
        #expect(sim.gate.state(for: "a", now: sim.now) == .degraded)
        // The on-device voice took over when the buffer ran out; nothing was bought for it.
        #expect(sim.localVoiceSeconds > 900)

        // When the internet returns with no path event, the next check finds it.
        sim.text = { _, _, _, _ in .complete }
        sim.run(until: 2100)
        let firstText = sim.texts(from: 1860, to: 2100).first
        #expect(firstText.map { $0.time - 1860 <= 63.25 } == true)
        #expect(firstText?.characters == 75)
        #expect(sim.lostCounted == 0)
    }

    /// (b') The same while the on-device voice plays from the start: the urgent schedule.
    @Test func withTheLocalVoicePlayingChecksFollowFiveTenThirtySixty() {
        var sim = Simulation(buffered: 0)
        sim.check = { _ in nil }
        sim.run(until: 1800)
        sim.report("(b') dead from the start, on-device voice")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.texts.isEmpty)
        // Each failed check takes its 3 s timeout; the next starts 5, 10, 30 or 60 s after
        // it ended, by how long the run has lasted.
        var expected: [TimeInterval] = []
        var start: TimeInterval = 0
        while start <= 1800 {
            expected.append(start)
            let end = start + 3
            start = end + CheckSchedule.interval(elapsed: end, cadence: .urgent)
        }
        #expect(sim.checks.map(\.time) == expected)
        let gaps = zip(expected.dropFirst(), expected).map { $0 - $1 }
        #expect(gaps.prefix(5) == [8, 8, 8, 8, 13])
        #expect(gaps.suffix(3) == [63, 63, 63])
        #expect(sim.checks.count == 45)   // against 360 at a fixed 5 s
    }

    /// (k) Resume after 6 hours on a dead network.
    @Test func resumeAfterSixHoursOnADeadNetworkSendsNoText() {
        var sim = Simulation(buffered: 240)   // the resume reserve
        sim.isPlaying = false
        sim.run(until: 60)                    // paused: nothing at all
        #expect(sim.checks.isEmpty && sim.texts.isEmpty)

        // Six hours later the user presses play; the network is associated but dead.
        sim.check = { _ in nil }
        sim.text = { _, _, _, _ in .lost(after: 10) }
        sim.events = [(21_660, { gate, now in
            gate.resumedFromSuspension(now: now)
            gate.playbackCommand(now: now)
        })]
        sim.run(until: 21_659.75)
        #expect(sim.checks.isEmpty && sim.texts.isEmpty)
        sim.isPlaying = true
        sim.run(until: 21_660 + 600)
        sim.report("(k) resume after 6 h, dead network")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.texts.isEmpty)
        #expect(sim.lostCounted == 0)
        #expect(sim.checks.first?.time == 21_660)
        #expect(sim.checks.count >= 15 && sim.checks.count <= 40)
    }

    /// A stale "no path" report is cleared by a playback command.
    @Test func aStaleNoPathReportIsClearedByAPlaybackCommand() {
        var sim = Simulation(buffered: 30)
        sim.path = { _ in .none }   // the monitor sticks on "no path"; the internet works
        sim.events = [(120, { gate, now in gate.playbackCommand(now: now) })]
        sim.run(until: 119.75)
        #expect(sim.texts.isEmpty && sim.checks.isEmpty)
        #expect(sim.isOnLocalVoice)
        sim.run(until: 300)
        sim.report("stale no-path report")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.checks(from: 120, to: 121) == [120])
        #expect(sim.texts(from: 120, to: 300).first?.time == 120.25)
        #expect(!sim.isOnLocalVoice)
        #expect(sim.lostCounted == 0)
    }
}

@Suite struct LossyLinkScenarios {
    /// (c) The check passes but every response over ~50 KB is cut, and no sentence fits
    /// into it: every text request is lost.
    @Test func whenEveryPieceIsLostTheLossesFollowTheGapLadder() {
        var sim = Simulation(buffered: 0)
        sim.sentenceCharacters = 60          // one sentence is 73 KB: no piece gets through
        sim.text = cutAbove50KB
        sim.run(until: 3 * 3600)
        sim.report("(c) every response over 50 KB cut, long sentences, 3 h")

        #expect(sim.violations.isEmpty, "\(sim.violations)")
        // Cold start: check, then pieces of one sentence (the cap is 80).
        // After the cold-start piece every request is one sentence under the cap of 80, and
        // each waits 15, 60, 300, 900, then 1,800 s after the loss before it.
        let waits = zip(sim.texts.dropFirst(2), sim.losses.dropFirst()).map { ($0.time - $1.time).rounded(.down) }
        #expect(waits.prefix(7) == [15, 60, 300, 900, 1800, 1800, 1800])
        #expect(sim.texts.dropFirst().allSatisfy { $0.characters == 60 && $0.state == .degraded })
        // ~1,200 counted characters in the first hour at most, ~400 an hour afterward.
        #expect(sim.lost(from: 0, to: 3600) <= 1200 + 1300)   // plus the cold-start piece, sent before anything was known
        #expect(sim.lost(from: 60, to: 3660) <= 1200)
        #expect(sim.lost(from: 3600, to: 7200) <= 400)
        #expect(sim.lost(from: 7200, to: 10_800) <= 400)
        #expect(sim.texts(from: 3600, to: 10_800).count <= 4)
        // Every check passed, one before each text request. With the on-device voice
        // standing in, the free check also runs inside the gaps, once a minute (decision
        // 80). Passes with no failure before them grant no early attempt, so the waits above
        // are those of the gap ladder.
        #expect(sim.checks.allSatisfy { $0.passed })
        #expect(sim.checks.count > sim.texts.count)
        #expect(sim.checks.count <= sim.mostChecksOnTheSchedule)
    }

    /// (c) with short sentences: nothing of a cut response is kept (decision 81), and the
    /// piece after it, no larger than what was delivered (rule 3), gets through.
    @Test func whenSmallPiecesGetThroughTheGapLadderStillClimbs() {
        var sim = Simulation(buffered: 0)
        sim.text = cutAbove50KB
        sim.run(until: 3 * 3600)
        sim.report("(c) every response over 50 KB cut, short sentences, 3 h")

        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.lost(from: 60, to: 3660) <= 1200)
        #expect(sim.lost(from: 3600, to: 7200) <= 400)
        #expect(sim.lost(from: 7200, to: 10_800) <= 400)
        #expect(sim.deliveredCharacters > 0)
    }

    /// (h) The on-device voice plays for an hour on link (c).
    @Test func anHourOfLocalVoiceOnACutLinkCostsAFewSmallPieces() {
        var sim = Simulation(buffered: 0)
        sim.sentenceCharacters = 60
        sim.userSize = 80                    // as after trouble: the first piece is small
        sim.text = cutAbove50KB
        sim.run(until: 3600)
        sim.report("(h) on-device voice for an hour on (c)")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.localVoiceSeconds > 3500)
        #expect(sim.texts.count <= 6)
        #expect(sim.lostCounted <= 1200)
        // The free check runs inside the gaps while the on-device voice stands in (decision
        // 80), once a minute; on this link it always passes and grants nothing.
        #expect(sim.checks.allSatisfy { $0.passed })
        #expect(sim.checks.count <= sim.mostChecksOnTheSchedule)
    }

    /// (d) 20 s good / 40 s dead for an hour, the path "satisfied" throughout.
    @Test func twentySecondsUpFortyDownForAnHour() {
        var sim = Simulation()
        let link = intermittent(up: 20, period: 60)
        sim.check = { link.isUp($0) ? .ok : nil }
        sim.text = link.text
        sim.run(until: 3600)
        sim.report("(d) 20 s up / 40 s down, 1 h")

        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.maxInFlightOutsideHealthy <= 1)
        #expect(sim.busiestMinute <= 18)
        // Lost per hour within a set figure, and cloud audio delivered above a set share.
        #expect(sim.lostCounted <= 7500)
        #expect(sim.receivedCounted >= 4 * sim.lostCounted)
        #expect(sim.localVoiceSeconds <= 60)
        // No piece is sent blind into a dead phase: text only ever follows a check that
        // passed, so at most the one request in flight when a good phase ends is caught,
        // and never a full-size one.
        #expect(sim.losses.count <= 60)
        #expect(sim.losses.allSatisfy { $0.counted <= counted(600) })
    }

    /// The governor never holds back a link that has become clean.
    @Test func afterAnIntermittentHalfHourACleanLinkIsNotHeldBack() {
        var sim = Simulation()
        let link = intermittent(up: 20, period: 60)
        sim.check = { $0 >= 1800 || link.isUp($0) ? .ok : nil }
        sim.text = { config, start, duration, characters in start >= 1800 ? .complete : link.text(config, start, duration, characters) }
        sim.run(until: 1800)
        let lostBefore = sim.lostCounted
        let localBefore = sim.localVoiceSeconds
        sim.run(until: 2400)
        sim.report("(d) for 30 min, then a clean link for 10 min")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.lostCounted == lostBefore)
        // Requests flow as soon as a check finds the link (at most 63 s here) ...
        let clean = sim.texts(from: 1800, to: 2400)
        #expect(clean.first.map { $0.time - 1800 <= 64 } == true)
        // ... every piece the buffer asks for is granted, sizes only grow, no gap and no
        // mode is in the way, and the listener never hears the on-device voice.
        #expect(clean.count >= 8)
        #expect(zip(clean.dropFirst(), clean).allSatisfy { $0.characters >= $1.characters })
        #expect(clean.last.map { $0.characters >= 300 } == true)
        #expect(sim.gate.governor.mode(now: sim.now) == .normal)
        #expect(sim.localVoiceSeconds - localBefore == 0)
        #expect(sim.buffered >= 500)
    }

    /// (e) Wi-Fi/cellular flapping every 45 s; both networks work.
    @Test func wifiCellularFlappingEvery45Seconds() {
        for startBuffer: TimeInterval in [600, 0] {
            var sim = Simulation(buffered: startBuffer)
            sim.path = { Int($0 / 45) % 2 == 0 ? .wifi : .cellular }
            sim.run(until: 3600)
            sim.report("(e) Wi-Fi/cellular flap every 45 s, start buffer \(Int(startBuffer)) s")

            #expect(sim.violations.isEmpty, "\(sim.violations)")
            #expect(sim.busiestMinute <= 18)
            // Only a request in flight at a flip can be lost, and such a loss does not open
            // a gap: the new network gets a check and goes on.
            #expect(sim.lostCounted <= 4500)
            #expect(sim.localVoiceSeconds <= 30)
            #expect(sim.receivedCounted >= 10 * max(1, sim.lostCounted))
            // A path change never produced a text request by itself: the first one on each
            // network follows a check on that network.
            for text in sim.texts where text.time >= 45 {
                let flip = (text.time / 45).rounded(.down) * 45
                #expect(sim.checks.contains { $0.passed && $0.time >= flip && $0.time < text.time })
            }
        }
    }

    /// Weak link: one response in five is cut half way. Nothing of a cut response is kept
    /// (decision 81), so each is lost in full: 4,260 counted characters in 4 losses against
    /// 35,550 received in the hour (with the kept part of builds up to 14, more than ten
    /// times as much was received as lost).
    @Test func aWeakLinkWithTwentyPercentLoss() {
        var sim = Simulation()
        var random = SplitMix64(seed: 2026)
        sim.text = { _, _, duration, characters in
            Int.random(in: 0..<5, using: &random) == 0 ? .cut(after: duration / 2, deliveredCharacters: characters / 2) : .complete
        }
        sim.run(until: 3600)
        sim.report("weak link, every fifth response cut half way, 1 h")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.localVoiceSeconds == 0)
        #expect(sim.lostCounted <= 6000)
        #expect(sim.receivedCounted >= 5 * sim.lostCounted)
    }

    /// (i) A buffering job on link (d) with nothing playing.
    ///
    /// Rewritten for rule 6 as it is written: careful mode pauses buffering jobs, also with
    /// nothing playing. (The job used to go on, one size-capped request at a time; on this
    /// link that lost 10,180 counted characters in the hour.) It must not deadlock: the
    /// mode ends when its losses leave the rolling hour, the hold carries that time, and
    /// the job goes on from there through check, small piece, ladder.
    @Test func aBufferingJobOnAnIntermittentLinkPausesInCarefulModeAndGoesOn() {
        var sim = Simulation(buffered: 0)
        sim.isPlaying = false
        sim.jobCharacters = 200_000
        let link = intermittent(up: 20, period: 60)
        sim.check = { link.isUp($0) ? .ok : nil }
        sim.text = link.text
        sim.run(until: 3 * 3600)
        sim.report("(i) buffering job on (d), nothing playing, 3 h")

        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.busiestMinute <= 18)
        // Rule 6 is a cap here: what is lost in an hour stays near the careful threshold
        // (above it by no more than what was in flight when it was passed).
        for hour in 0..<3 {
            let start = TimeInterval(hour) * 3600
            #expect(sim.lost(from: start, to: start + 3600) <= RetryDefaults.carefulAboveLostCounted + counted(700))
        }
        // The two requests in flight when the link first died are the only full-size
        // losses of the first hour, and the third loss stops the job for the rest of it.
        #expect(sim.losses.count { $0.time < 3600 && $0.counted == counted(700) } == 2)
        #expect(sim.gate.governor.mode(now: 100) == .careful)
        #expect(sim.texts(from: 100, to: 3630).isEmpty)
        #expect(sim.checks(from: 100, to: 3630).isEmpty)
        // It goes on when the mode has ended, every time: no state it cannot leave.
        #expect(sim.texts(from: 3630, to: 3700).count >= 5)
        #expect(sim.texts(from: 7200, to: 10_800).count >= 5)
        #expect(sim.deliveredCharacters >= 10_000)
        #expect(sim.jobCharacters <= 200_000 - 10_000)
        #expect(sim.receivedCounted >= 2 * sim.lostCounted)
        // Never more than two in flight, and one outside healthy.
        #expect(sim.maxInFlightOutsideHealthy <= 1)
    }

    /// A buffering job sends nothing while offline.
    @Test func aBufferingJobSendsNothingWithNoPath() {
        var sim = Simulation(buffered: 0)
        sim.isPlaying = false
        sim.jobCharacters = 50_000
        sim.path = { (30..<210).contains($0) ? .none : .wifi }
        sim.run(until: 400)
        sim.report("buffering job, no path for 3 min")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.texts(from: 30, to: 210).isEmpty && sim.checks(from: 30, to: 210).isEmpty)
        #expect(sim.texts(from: 210, to: 400).first?.characters == 75)
        #expect(sim.jobCharacters < 50_000)
    }
}

@Suite struct ServerSideScenarios {
    /// (f) 5xx on synthesis for 20 minutes while the gateway still answers the check.
    @Test func fiveHundredsForTwentyMinutes() {
        var sim = Simulation()
        sim.text = { _, start, _, _ in start < 1200 ? .status(503) : .complete }
        sim.run(until: 1800)
        sim.report("(f) 5xx on text for 20 min")

        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.lostCounted == 0)
        let failed = sim.texts(from: 0, to: 1200)
        #expect(failed.count == 8)
        // Spaced 15, 30, 60, 120, 300, 300, 300 s; pieces of at most 80 after the first.
        let gaps = zip(failed.dropFirst(), failed).map { ($0.time - $1.time).rounded(.down) }
        #expect(gaps == [15, 30, 60, 120, 300, 300, 300])
        #expect(failed.dropFirst().allSatisfy { $0.characters <= 80 && $0.state == .serverTrouble })
        #expect(sim.localVoiceSeconds > 0)   // a 10-minute buffer does not cover 20 minutes
        #expect(sim.gate.state(for: "a", now: sim.now) == .healthy)
    }

    /// (f') 5xx on everything, the check included: no text is spent on it at all.
    @Test func whenTheCheckItselfGets5xxNoTextIsSent() {
        var sim = Simulation()
        sim.check = { $0 < 1200 ? .answered(status: 503, roundTripSeconds: 0.1) : .ok }
        sim.text = { _, start, _, _ in start < 1200 ? .status(503) : .complete }
        sim.run(until: 1199)
        #expect(sim.gate.state(for: "a", now: sim.now) == .serverTrouble)
        sim.run(until: 1800)
        sim.report("(f') 5xx on check and text for 20 min")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.texts(from: 0, to: 1200).isEmpty)
        #expect(sim.lostCounted == 0)
        #expect(sim.checks(from: 0, to: 1200).count == 8)
        #expect(sim.gate.state(for: "a", now: sim.now) == .healthy)
    }

    /// (g) 429 for 10 minutes, one request in flight, a full buffer, no Retry-After.
    @Test func tenMinutesOf429WithAFullBufferAndOneInFlight() {
        var sim = Simulation(tier: .s0)
        sim.text = { _, start, _, _ in start < 600 ? .status(429) : .complete }
        sim.run(until: 900)
        sim.report("(g) 429 for 10 min, one in flight, full buffer")

        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.lostCounted == 0)
        let rejected = sim.texts(from: 0, to: 600)
        // Server capacity: 30, 60, 120, 240 s between probes; then, 30 s before the buffer
        // runs out, the deadline-aware probe.
        let gaps = zip(rejected.dropFirst(), rejected).map { ($0.time - $1.time).rounded(.down) }
        #expect(gaps == [30, 60, 120, 240, 117])
        #expect(rejected.dropFirst().allSatisfy { $0.isProbe && $0.characters <= 80 })
        #expect(sim.localVoiceSeconds <= 5)   // the buffer rode it out
        #expect(sim.gate.state(for: "a", now: sim.now) == .healthy)
    }

    /// (g) with Retry-After: the server's wait wins.
    @Test func tenMinutesOf429WithRetryAfter() {
        var sim = Simulation()
        sim.text = { _, start, _, _ in start < 600 ? .status(429, ServerHints(retryAfter: 100)) : .complete }
        sim.run(until: 900)
        sim.report("(g) 429 for 10 min with Retry-After 100")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.lostCounted == 0)
        let rejected = sim.texts(from: 0, to: 600)
        let gaps = zip(rejected.dropFirst(), rejected).map { ($0.time - $1.time).rounded(.down) }
        #expect(gaps.allSatisfy { $0 == 100 })
        #expect(rejected.count == 6)
    }

    /// (g) with several in flight and an empty buffer: one in flight for 10 minutes, a
    /// retry after 2 s, then - with the on-device voice playing - one probe a minute.
    @Test func tenMinutesOf429WithSeveralInFlightAndAnEmptyBuffer() {
        var sim = Simulation(buffered: 20, tier: .s0)
        sim.statusLatency = 1.5   // slow enough for the second request to be in flight
        sim.text = { _, start, _, _ in start < 600 ? .status(429) : .complete }
        sim.run(until: 900)
        sim.report("(g) 429 for 10 min, several in flight, buffer 20 s")

        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.lostCounted == 0)
        let rejected = sim.texts(from: 0, to: 600)
        // Two went out together (below low water); the retry follows 2 s after their 429.
        #expect(rejected.prefix(3).map { $0.time.rounded(.down) } == [0, 1, 3])
        #expect(rejected.dropFirst(2).allSatisfy { $0.isProbe && $0.characters <= 80 })
        // Then never under 30 s apart, and with the on-device voice playing once per 60 s.
        #expect(rejected.count <= 14)
        let later = rejected.dropFirst(2).map(\.time)
        #expect(zip(later.dropFirst(), later).allSatisfy { $0 - $1 >= 30 })
        let late = rejected.filter { $0.time > 120 }.map(\.time)
        #expect(zip(late.dropFirst(), late).allSatisfy { ($0 - $1).rounded(.down) == 61 })
        // One in flight for 10 minutes after that 429, although the config is healthy again.
        #expect(sim.gate.health(for: "a")?.requiresSingleFlight(now: 601) == true)
        #expect(sim.gate.health(for: "a")?.requiresSingleFlight(now: 602) == false)
        #expect(sim.gate.state(for: "a", now: sim.now) == .healthy)
    }

    /// Persistent 429 on a free-tier key becomes quotaSuspected and probing thins out.
    @Test func persistent429OnAnF0KeyBecomesQuotaSuspected() {
        var sim = Simulation(tier: .f0)
        sim.text = { _, _, _, _ in .status(429) }
        sim.run(until: 3 * 3600)
        sim.report("persistent 429 on F0, 3 h")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.lostCounted == 0)
        #expect(sim.gate.state(for: "a", now: sim.now) == .quotaSuspected)
        // About 12 probes in the first hour after suspicion, 2 an hour later.
        #expect(sim.texts(from: 7200, to: 10_800).count <= 3)
        #expect(sim.texts.count <= 40)

        var paid = Simulation(tier: .s0)
        paid.text = { _, _, _, _ in .status(429) }
        paid.run(until: 3600)
        if case .rateLimited = paid.gate.state(for: "a", now: paid.now) {} else {
            Issue.record("an S0 config must stay rateLimited, got \(String(describing: paid.gate.state(for: "a", now: paid.now)))")
        }
    }
}

@Suite struct OnlineListScenarios {
    /// The primary is rate-limited and the buffer will not last: playback moves down, the
    /// lower config buys little, and playback moves back up when the primary answers.
    @Test func primaryRateLimitedWithAHealthySecondary() {
        var sim = Simulation(configs: ["a", "b"], buffered: 40, tier: .s0)
        sim.text = { config, start, _, _ in config == "a" && start < 300 ? .status(429) : .complete }
        sim.run(until: 600)
        sim.report("primary 429 for 5 min, healthy secondary")

        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.lostCounted == 0)
        #expect(sim.selections.map(\.config) == ["a", "b", "a"])
        #expect(sim.localVoiceSeconds == 0)
        // While "a" was only rate-limited, "b" bought pieces of at most 300 characters and
        // never more than ~2 minutes ahead.
        let lower = sim.texts.filter { $0.config == "b" }
        #expect(!lower.isEmpty && lower.allSatisfy { $0.characters <= 300 })
        let onLower = sim.selections[2].time - sim.selections[1].time
        #expect(TimeInterval(lower.reduce(0) { $0 + $1.characters }) * Simulation.secondsPerCharacter <= onLower + 120 + 65)
        // "a" was probed with small pieces (30, 60, 120, 240 s apart) and took over again
        // after its first 200.
        #expect(sim.texts.filter { $0.config == "a" && $0.isProbe }.allSatisfy { $0.characters <= 80 })
        #expect(sim.selections.last.map { $0.time >= 300 && $0.time <= 540 } == true)
        // No check runs while the lower config has bought its two minutes.
        #expect(sim.checks.count <= 25)
    }

    /// Network trouble with a healthy-looking secondary: the list is not walked.
    @Test func networkTroubleNeverMovesToTheSecondary() {
        var sim = Simulation(configs: ["a", "b"], buffered: 40)
        let link = intermittent(up: 20, period: 60)
        sim.check = { link.isUp($0) ? .ok : nil }
        sim.text = link.text
        sim.path = { (900..<1000).contains($0) ? .none : .wifi }
        sim.run(until: 1800)
        sim.report("intermittent link with two configs")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.selections.map(\.config) == ["a"])
        #expect(sim.texts.allSatisfy { $0.config == "a" })
    }

    /// Quota reported in a body: down at once, back up on the first 200.
    @Test func quotaExhaustedMovesDownAtOnceAndBackUpOnTheFirst200() {
        var sim = Simulation(configs: ["a", "b"], tier: .f0)
        sim.text = { config, start, _, _ in
            config == "a" && start < 1500 ? .status(403, ServerHints(bodyMentionsQuota: true)) : .complete
        }
        sim.run(until: 2400)
        sim.report("quota exhausted (403 with a quota body) for 25 min")
        #expect(sim.violations.isEmpty, "\(sim.violations)")
        #expect(sim.selections.map(\.config) == ["a", "b", "a"])
        #expect(sim.selections[1].time < 2)
        // Probes of "a" at most every 5 minutes, each a small piece that playback needs
        // (so one waits for the buffer to want audio).
        let probes = sim.texts.filter { $0.config == "a" && $0.isProbe }
        #expect(probes.count >= 3 && probes.count <= 5)
        #expect(zip(probes.dropFirst(), probes).allSatisfy { $0.time - $1.time >= 300 })
        #expect(probes.allSatisfy { $0.characters <= 80 })
        #expect(sim.localVoiceSeconds == 0)
    }
}

/// Random event sequences against the gate: whatever happens, no text permit is issued
/// with no path, and outside `healthy` none is issued without a passed check in the
/// previous 5 s or while another request is in flight.
@Suite struct ConstructionInvariants {
    @Test(arguments: Array(1...24) as [UInt64])
    func noSequenceOfEventsGetsTextPastTheGate(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        let h = GateHarness(configs: ["a", "b"], path: nil)
        var reportedPath = NetworkPath.unknown
        var staleCleared = false
        var lastPass: TimeInterval?
        var running: [TextToken<String>] = []
        var checkRunning: CheckToken?
        var kept: TextPermit<String>?
        var issued = 0

        let paths: [NetworkPath] = [.wifi, .cellular, .otherWifi, .none, .none, .wifiWithVPN]
        let results: [TextResult] = [
            .complete(), .complete(), .complete(), .complete(fasterThanPlayback: false), .possiblySent(),
            .dropped(deliveredCharacters: 30), .neverSent(.connection), .neverSent(.noPath), .notFullySent,
            .invalidAudio, .http(429), .http(503), .http(400), .http(401), .http(403, hints: ServerHints(bodyMentionsQuota: true)),
        ]
        let checkResults: [CheckResult] = [
            .ok, .ok, .ok, .noAnswer, .noPath, .answered(status: 503, roundTripSeconds: 0.1),
            .answered(status: 401, roundTripSeconds: 0.7), .certificateFailure,
        ]

        // (12,000 steps, up from 6,000: an early attempt now ends with its failed check,
        // text that is never sent backs off, and a certificate failure on a config that
        // never worked waits for the user, so the same script issues fewer permits.)
        for _ in 0..<12000 {
            h.advance([0, 0, 0.25, 0.5, 1, 3, 6, 20, 120].randomElement(using: &random)!)
            let config = ["a", "a", "b"].randomElement(using: &random)!
            switch Int.random(in: 0..<20, using: &random) {
            case 0:
                let report = paths.randomElement(using: &random)!
                if report != reportedPath { staleCleared = false }   // an identical report changes nothing
                reportedPath = report
                h.gate.pathChanged(to: reportedPath, now: h.now)
            case 1: h.gate.foreground(now: h.now)
            case 2: h.gate.playbackCommand(now: h.now)
            case 3: h.gate.userRetry(now: h.now)
            case 4: h.gate.resumedFromSuspension(now: h.now)
            case 5: h.gate.hostAnswered(GateHarness.host, now: h.now)
            case 6..<10:
                guard !running.isEmpty else { continue }
                let token = running.remove(at: Int.random(in: 0..<running.count, using: &random))
                let result = results.randomElement(using: &random)!
                #expect(h.finish(token, result) != nil)
                // The system itself said "no path": the stale-report override is over.
                if result == .neverSent(.noPath) { staleCleared = false }
            case 10..<12:
                guard let token = checkRunning else { continue }
                checkRunning = nil
                let result = checkResults.randomElement(using: &random)!
                let wasOffline = h.gate.isOffline
                let verdict = h.finishCheck(token, result)
                if case .passed = verdict { lastPass = h.now }
                if result == .noPath { staleCleared = false }
                // Any answer to the forced check shows the report was stale.
                if wasOffline, token.isForced, verdict != .failed { staleCleared = true }
            default:
                let action = h.action(config)
                let noPath = reportedPath == .none && !staleCleared
                switch action {
                case .sendNothing(let reason, let wakeAt):
                    if noPath {
                        // Offline, or waiting for the one forced check: never a timer.
                        #expect(reason == .offline || reason == .checkInFlight)
                        #expect(wakeAt == nil)
                    }
                    if let wakeAt { #expect(wakeAt > h.now) }
                case .runReachabilityCheck(let permit):
                    #expect(!noPath || permit.isForced)
                    #expect(checkRunning == nil)
                    checkRunning = h.beginCheck(permit)
                    #expect(checkRunning != nil)
                case .sendText(let permit):
                    #expect(!noPath)
                    let state = try #require(h.state(config))
                    if state != .healthy {
                        #expect(lastPass.map { h.now - $0 <= 5 } == true, "text in \(state) without a fresh check")
                        #expect(!h.gate.textsInFlight.contains { $0.config == config })
                    }
                    if state == .degraded || state == .serverTrouble { #expect(permit.maxCharacters <= 80) }
                    if permit.isProbe { #expect(permit.maxCharacters <= 80) }
                    #expect(permit.expiresAt >= h.now)
                    // A permit kept from earlier is refused once anything has changed.
                    if let old = kept, old.stamp != permit.stamp {
                        #expect(h.beginText(old, characters: 80, counted: 200) == nil)
                    }
                    kept = permit
                    if Bool.random(using: &random), let started = h.begin(config) {
                        running.append(started.token)
                        issued += 1
                    }
                }
            }
        }
        #expect(issued > 20)
    }
}
