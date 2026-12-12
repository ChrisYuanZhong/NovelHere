import CoreModel
import Foundation
import Synchronization
import Testing
@testable import TTSControl

/// Seeded generator so randomized tests are reproducible.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A wall clock the test sets by hand.
final class ManualDate: Sendable {
    private let current: Mutex<Date>

    init(_ date: Date) { current = Mutex(date) }

    var now: Date { current.withLock { $0 } }

    func set(_ date: Date) { current.withLock { $0 = date } }
}

func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

extension ProviderHealth {
    /// Default rules with the 429 jitter switched off, so times in tests are exact.
    static func withoutJitter(tier: ConfigTier = .unknown, _ adjust: (inout Configuration) -> Void = { _ in }) -> ProviderHealth {
        var configuration = Configuration()
        configuration.cooldownJitterFraction = 0
        adjust(&configuration)
        return ProviderHealth(tier: tier, configuration: configuration)
    }

    /// A copy after a 429 at `time` (server capacity, no jitter from the generator's point of view).
    func rateLimited(at time: TimeInterval, retryAfter: TimeInterval? = nil, context: RateLimitContext = .none, startedAt: TimeInterval? = nil) -> ProviderHealth {
        var copy = self
        var generator = SplitMix64(seed: 7)
        copy.recordRateLimited(retryAfter: retryAfter, requestStartedAt: startedAt, context: context, now: time, using: &generator)
        return copy
    }

    func quotaExhausted(at time: TimeInterval, replenishAfter: TimeInterval? = nil) -> ProviderHealth {
        var copy = self
        copy.recordQuotaExhausted(replenishAfter: replenishAfter, now: time)
        return copy
    }

    func unauthorized(at time: TimeInterval) -> ProviderHealth {
        var copy = self
        copy.recordUnauthorized()
        return copy
    }

    func misconfigured(at time: TimeInterval) -> ProviderHealth {
        var copy = self
        copy.recordConfigError()
        return copy
    }

    func succeeded(at time: TimeInterval) -> ProviderHealth {
        var copy = self
        copy.recordSuccess(now: time)
        return copy
    }

    /// The probe time, or nil when requests flow or the config waits for the user.
    func probeTime(now: TimeInterval, bufferedSeconds: TimeInterval, localVoice: Bool = false) -> TimeInterval? {
        if case .probe(let at) = probeSchedule(now: now, bufferedSeconds: bufferedSeconds, localVoicePlayingForThis: localVoice) { at } else { nil }
    }
}

extension NetworkPath {
    static let wifi = NetworkPath.available(NetworkIdentity(primary: NetworkInterface(kind: .wifi, name: "en0"), networkToken: "home"))
    static let otherWifi = NetworkPath.available(NetworkIdentity(primary: NetworkInterface(kind: .wifi, name: "en0"), networkToken: "cafe"))
    static let cellular = NetworkPath.available(NetworkIdentity(primary: NetworkInterface(kind: .cellular, name: "pdp_ip0")))
    static let wifiWithVPN = NetworkPath.available(NetworkIdentity(primary: NetworkInterface(kind: .wifi, name: "en0"), networkToken: "home", vpnActive: true))
}

extension CheckResult {
    /// The expected answer: 401 in about 85 ms.
    static let ok = CheckResult.answered(status: 401, roundTripSeconds: 0.085)
}

extension GateAction {
    var textPermit: TextPermit<ConfigID>? {
        if case .sendText(let permit) = self { permit } else { nil }
    }

    var checkPermit: CheckPermit? {
        if case .runReachabilityCheck(let permit) = self { permit } else { nil }
    }

    var hold: HoldReason? {
        if case .sendNothing(let reason, _) = self { reason } else { nil }
    }

    var wakeAt: TimeInterval? {
        if case .sendNothing(_, let wakeAt) = self { wakeAt } else { nil }
    }
}

/// Counted characters of a piece of `characters` Chinese characters: n plus 20 of markup
/// (80 -> 100, 700 -> 720, 1,000 -> 1,020): each character once (decision 98), half of
/// PLAN 6.7's figures from before, when each Chinese character counted twice.
func counted(_ characters: Int) -> Int { characters + 20 }

/// A `CloudGate` with one clock and a limiter that never says no, for rule tests. Pieces
/// are planned exactly at the permit's cap. A class, so that its calls can stand inside
/// `#expect`.
final class GateHarness {
    static let host = HostKey("westus.tts.speech.microsoft.com")

    var gate: CloudGate<String>
    let clock = ManualTimeSource()
    let limiter: SlidingWindowRateLimiter
    var generator = SplitMix64(seed: 1)
    var userSize = 700
    /// Playing with 30 s buffered: audio is needed and checks are urgent.
    var demand = AudioDemand(isPlaying: true, bufferedSeconds: 30)
    /// What requests are for unless a call says otherwise.
    var purpose = TextPurpose.playback
    /// Times of every check and text request started, for assertions.
    var checkTimes: [TimeInterval] = []
    var textTimes: [TimeInterval] = []

    init(configs: [String] = ["a"], path: NetworkPath? = .wifi, _ adjust: (inout CloudGate<String>.Policy) -> Void = { _ in }) {
        var policy = CloudGate<String>.Policy()
        adjust(&policy)
        gate = CloudGate(policy: policy)
        var free = RateLimiterConfiguration()
        free.maxStartsPerWindow = .max
        free.downloadMaxStartsPerWindow = .max
        free.minSpacingSeconds = 0
        free.maxInFlightPlaybackSteady = .max
        free.maxInFlightPlaybackRefilling = .max
        free.maxInFlightInteractive = .max
        free.maxInFlightDownload = .max
        free.maxInFlightDownloadWhilePlaying = .max
        limiter = SlidingWindowRateLimiter(configuration: free, clock: clock)
        for config in configs {
            var health = ProviderHealth.Configuration()
            health.cooldownJitterFraction = 0
            gate.register(config, host: Self.host, healthConfiguration: health)
        }
        if let path { gate.pathChanged(to: path, now: 0) }
    }

    var now: TimeInterval { clock.now() }

    func advance(_ seconds: TimeInterval) { clock.advance(by: seconds) }

    func advance(to time: TimeInterval) { clock.advance(by: time - clock.now()) }

    func action(_ config: String = "a", _ purpose: TextPurpose? = nil) -> GateAction<String> {
        gate.nextAction(for: config, purpose: purpose ?? self.purpose, now: now, demand: demand, userSize: userSize)
    }

    func ticket(_ purpose: TextPurpose = .playback) -> RateLimitTicket? {
        if case .granted(let ticket) = limiter.tryAcquire(purpose.requestClass, isPlaying: demand.isPlaying, bufferedSeconds: 0) { ticket } else { nil }
    }

    func state(_ config: String = "a") -> CloudState? { gate.state(for: config, now: now) }

    // Mutating gate calls, wrapped so that they can stand inside `#expect` and `#require`.

    func beginCheck(_ permit: CheckPermit) -> CheckToken? {
        gate.beginCheck(permit, now: now)
    }

    @discardableResult
    func finishCheck(_ token: CheckToken, _ result: CheckResult) -> CheckVerdict? {
        gate.finishCheck(token, result: result, now: now)
    }

    /// Takes a limiter slot and starts the request; nil when the gate refuses the permit.
    func beginText(_ permit: TextPermit<String>, characters: Int, counted: Int) -> TextToken<String>? {
        guard let ticket = ticket(permit.purpose) else { return nil }
        guard let token = gate.beginText(permit, characters: characters, counted: counted, ticket: ticket, now: now) else {
            limiter.refund(ticket)
            return nil
        }
        return token
    }

    @discardableResult
    func pathChanged(_ path: NetworkPath) -> [TextToken<String>] {
        gate.pathChanged(to: path, now: now)
    }

    /// Runs the check the gate asks for. False when it did not ask for one.
    @discardableResult
    func check(_ config: String = "a", _ result: CheckResult = .ok) -> Bool {
        guard let permit = action(config).checkPermit, let token = gate.beginCheck(permit, now: now) else { return false }
        checkTimes.append(now)
        gate.finishCheck(token, result: result, now: now)
        return true
    }

    /// Starts the text request the gate allows; nil when it allows none.
    func begin(_ config: String = "a", _ purpose: TextPurpose? = nil) -> (token: TextToken<String>, permit: TextPermit<String>)? {
        guard let permit = action(config, purpose).textPermit, let ticket = ticket(purpose ?? self.purpose),
              let token = gate.beginText(permit, characters: permit.maxCharacters, counted: counted(permit.maxCharacters), ticket: ticket, now: now)
        else { return nil }
        textTimes.append(now)
        return (token, permit)
    }

    @discardableResult
    func finish(_ token: TextToken<String>, _ result: TextResult, repeatsPieceError: Bool = false) -> TextSettlement? {
        let settlement = gate.finishText(
            token, result: result, limiterUsage: limiter.usage(), repeatsPieceError: repeatsPieceError, now: now,
            using: &generator)
        if let settlement { limiter.settle(settlement.ticket, refund: settlement.refundLimiterSlot) }
        return settlement
    }

    /// Check if one is asked for, then one text request answered at once with `result`.
    /// Returns the size sent, or nil if the gate allowed no text.
    @discardableResult
    func send(_ config: String = "a", _ result: TextResult = .complete(), check checkResult: CheckResult = .ok) -> Int? {
        check(config, checkResult)
        guard let started = begin(config) else { return nil }
        finish(started.token, result)
        return started.permit.maxCharacters
    }

    /// Cold start to `healthy` with bytes just received.
    func warmUp(_ config: String = "a") {
        _ = send(config)
    }

    /// Cold start to `degraded` with nothing lost (a failed check), at the moment the next
    /// check is due.
    func startDegraded(_ config: String = "a") {
        check(config, .noAnswer)
        advance(5)
    }

    /// Text requests in flight are answered as lost one by one; the harness then waits out
    /// each gap. Returns the gaps the gate asked for after `count` losses at the smallest size.
    func loseSmallPieces(_ count: Int, _ config: String = "a") -> [TimeInterval] {
        var gaps: [TimeInterval] = []
        for _ in 0..<count {
            if let end = lossGapEnd(), end > now {
                advance(to: end)
            } else if let wake = action(config).wakeAt, wake > now {
                advance(to: wake)
            }
            guard send(config, .possiblySent()) != nil else { break }
            if let end = lossGapEnd() { gaps.append(end - now) }
        }
        return gaps
    }

    /// When rule 4's gap lets the next text request go (what `linkMemory` keeps of it); nil
    /// while no gap is open. Read so, because inside the gap the gate may ask for checks
    /// (decision 80) and its wake time is then the next check's.
    func lossGapEnd() -> TimeInterval? {
        gate.linkMemory(now: now).first { $0.host == Self.host.host }?.gateOpensInSeconds.map { now + $0 }
    }
}

@Test func fixturesDirectoryIsBundled() throws {
    let url = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("placeholder.txt").path))
}
