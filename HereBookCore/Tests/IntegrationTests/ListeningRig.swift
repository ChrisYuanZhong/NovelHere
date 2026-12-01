import CoreModel
import Foundation
import Testing
import TTSConfig
import TTSControl
import TTSPlanning

// A scripted network, a scripted listener and the real parts between them: `CloudGate`,
// `AheadPlanner` / `HandoffPlanner` / `SeekDebouncer`, `SlidingWindowRateLimiter`,
// `UsageLedger`, `AttemptClassifier` and `BillableCounter`. Deterministic: one injected
// clock, seeded text, no randomness left to the system.
//
// The loop in `ListeningRig.scheduleOnce` is the call sequence the app's scheduler has to
// follow (PLAN 6.12 `SynthesisScheduler`):
//
//   debouncer.mayRequest    -> a seek's debounce and the seek budget   (TTSPlanning)
//   handoff.step            -> on the on-device voice: hand off now, or go on from cloud
//                              audio that is already ahead             (TTSPlanning)
//   planner.wantedPriority  -> what audio is needed            (TTSPlanning)
//   gate.nextAction         -> nothing / the free check / one text permit   (TTSControl)
//   handoff.limited(by: caps).step / planner.next(caps: permit.planningCaps) -> the piece
//   limiter.tryAcquire -> gate.beginText -> ledger.reserve -> debouncer.start
//   ... the request ...
//   AttemptClassifier.classify -> gate.finishText -> limiter.settle, ledger.settle
//   settlement.followUp     -> a silent 200, or a piece rejected twice, is excluded for
//                              this voice (`AheadPlanner.Demand.excluded`) and spoken by
//                              the next config or the on-device voice
//
// Nothing between the permit and the planner is derived by the caller.

/// Seeded generator so every run is the same.
struct SeededGenerator: RandomNumberGenerator {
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

/// Generated text shaped like a Chinese web novel: sentences of 6...45 characters in
/// paragraphs of 1...4 sentences. No text of any real book.
enum SimulatedBook {
    static let voice = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3")
    /// A style adds the markup a real config carries: about 50 counted characters per request.
    static let config = AzureVoiceConfig(
        region: "westus", voice: "zh-CN-XiaoxiaoNeural", style: "gentle", maxRequestCharacters: 700)
    static let host = HostKey(config.host)

    static func sentences(count: Int, seed: UInt64, lengths: ClosedRange<Int> = 6...45) -> [TTSSentence] {
        let alphabet = Array("天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏闰余成岁律吕调阳云腾致雨露结为霜")
        var generator = SeededGenerator(seed: seed)
        var result: [TTSSentence] = []
        var offset = 0
        var paragraph = 0
        while result.count < count {
            for _ in 0..<Int.random(in: 1...4, using: &generator) where result.count < count {
                let length = Int.random(in: lengths, using: &generator)
                var text = ""
                for _ in 0..<(length - 1) { text.append(alphabet.randomElement(using: &generator)!) }
                text.append("。")
                result.append(TTSSentence(
                    sentence: Sentence(range: offset..<offset + length, paragraphIndex: paragraph), ttsText: text))
                offset += length
            }
            offset += 1     // the "\n"
            paragraph += 1
        }
        return result
    }

    /// Counted characters of one request for `text`, as the real counter counts them.
    static func counted(_ text: String) -> Int { BillableCounter.count(text: text, config: config) }
}

extension NetworkPath {
    static let rigWifiInterface = NetworkInterface(kind: .wifi, name: "en0")
    static let rigCellularInterface = NetworkInterface(kind: .cellular, name: "pdp_ip0")
    /// Wi-Fi only: when it goes, its interface is gone from the path.
    static let rigWifi = NetworkPath.available(NetworkIdentity(primary: rigWifiInterface, networkToken: "home"))
    static let rigCellular = NetworkPath.available(NetworkIdentity(primary: rigCellularInterface))
}

/// What the scripted network does. Pure functions of time, so the rig can look ahead for
/// what a connection attempt in progress will meet.
struct LinkScript {
    /// What the path monitor reports.
    var path: (TimeInterval) -> NetworkPath = { _ in .rigWifi }
    /// Whether packets really get through. A "satisfied" path with `works` false is the
    /// Wi-Fi without internet.
    var works: (TimeInterval) -> Bool = { _ in true }
    /// A link on which the check passes but audio does not arrive: a response stalls for
    /// good once this many body bytes were received (0: no response at all).
    var stallAfterBytes: (TimeInterval) -> Int? = { _ in nil }
    /// A piece that holds one of these sentences comes back as a complete 200 with silent
    /// audio: billed in full, never to be sent to this voice again.
    var silentSentences: Set<Int> = []
    /// A piece that holds one of these sentences is answered 400, re-sanitized or not.
    var rejectedSentences: Set<Int> = []
}

final class ListeningRig {
    struct Options {
        var speed = 1.0
        var aheadMinutes = 10
        var userSize = 700
        /// "等待云端，多久后改用本地语音".
        var graceSeconds: TimeInterval = 4
        var step: TimeInterval = 0.25
        var sentenceCount = 1600
        var seed: UInt64 = 1
        /// Seconds after its start at which a connection attempt sends its first packet
        /// again, so that an attempt begun on a dead link still succeeds when the link
        /// returns in time. Empty: an attempt begun on a dead link always fails.
        var connectRetryOffsets: [TimeInterval] = [1, 3, 7]
        /// Round trip of the keyless check: 85-110 ms measured; more on cellular, through
        /// a VPN or to a distant region.
        var checkRoundTrip: TimeInterval = 0.1
        /// The listener plays the rig's book. False: nobody listens (a download alone).
        var listens = true
    }

    /// A buffering job of another book (a download, design-3 §6.1): its own text, coverage
    /// and planner, planned after playback with the buffering purpose and the `.download`
    /// class, at its own request size, through the same gate, limiter and ledger.
    struct Job {
        let sentences: [TTSSentence]
        let range: Range<Int>
        let userSize: Int
        let planner: AheadPlanner
        let piecePlanner: PiecePlanner
        var pieces: [StoredPiece] = []
        var coverage: CoverageMap
        var excluded: [Range<Int>] = []
        let startedAt: TimeInterval
        var coveredAt: TimeInterval?

        var characters: Int { range.reduce(0) { $0 + sentences[$1].characterCount } }
    }

    enum Mode: Equatable { case cloud, waiting, local }

    struct TextStart {
        var time: TimeInterval
        var characters: Int
        var counted: Int
        var state: CloudState
        var priority: PlanningPriority
        var maxCharacters: Int
        /// A request of the buffering job.
        var isJob = false
    }

    private struct Flight {
        let token: TextToken<String>
        let reservation: ReservationID
        let piece: PlannedPiece
        let priority: PlanningPriority
        let interface: NetworkInterface?
        /// Seconds the link has carried this request.
        var progress: TimeInterval = 0
        var lastActivityAt: TimeInterval
        var statusReceived = false
        var deliveredBytes = 0
        var stalledForGood = false
        var cancelAt: TimeInterval?
        /// A request of the buffering job: its piece is of the job's text.
        var isJob = false
    }

    private struct PendingCheck {
        let token: CheckToken
        /// Index into `checks`.
        let record: Int
        var finishAt: TimeInterval
        var result: CheckResult
    }

    static let config = "a"
    /// Measured (docs/spikes/azure-measurements.md): constant bit rate, 6,000 bytes per second.
    static let bytesPerAudioSecond = 6000.0
    /// First audio after 0.13-0.52 s on a warm connection.
    static let firstByteSeconds = 0.3

    let options: Options
    let sentences: [TTSSentence]
    let planner: AheadPlanner
    let piecePlanner: PiecePlanner
    let handoff: HandoffPlanner
    /// Speed is a synthesis setting (design-2 §1.7): the voice makes its audio at the speed
    /// (the seed's figures ÷ the speed) and it plays at 1x.
    let audio: AudioLengthModel
    let latency = LatencyModel.seed
    let clock = ManualTimeSource()
    let limiter: SlidingWindowRateLimiter
    let ledger: UsageLedger
    var gate = CloudGate<String>()
    var link: LinkScript
    var debouncer = SeekDebouncer<Int>()

    // The listener.
    private(set) var mode = Mode.waiting
    private(set) var playhead = 0
    /// Audio seconds (1x) of the playhead sentence already heard.
    private(set) var offset: TimeInterval = 0
    private(set) var stayed: TimeInterval = 0
    private var stalledFor: TimeInterval = 0

    // Storage.
    private var pieces: [StoredPiece] = []
    private(set) var coverage: CoverageMap
    private var flights: [Flight] = []
    private var pendingCheck: PendingCheck?
    /// Sentence ranges that are not requested from this voice again: a silent 200, or a
    /// piece rejected again after it was re-sanitized once (`TextSettlement.followUp`).
    private(set) var excluded: [Range<Int>] = []
    /// Rejections (400 / 415) per first sentence of the rejected piece.
    private var rejections: [Int: Int] = [:]

    // What the app would remember.
    private var lastPath: NetworkPath?
    private var lastPassedCheckAt: TimeInterval?
    private var lastCheckRoundTrip: TimeInterval
    private var connectedSession: SessionGeneration?
    private var generator = SeededGenerator(seed: 42)
    private var events: [(at: TimeInterval, fire: (ListeningRig) -> Void)] = []
    private var tick = 0
    private var lastBuffered: TimeInterval = 0

    // Results.
    private(set) var texts: [TextStart] = []
    private(set) var checks: [(time: TimeInterval, passed: Bool)] = []
    private(set) var losses: [(time: TimeInterval, counted: Int)] = []
    private(set) var receivedCounted = 0
    /// Counted characters of requests that ended with nothing received and nothing lost:
    /// an error status answered them, or they were never sent.
    private(set) var releasedCounted = 0
    /// Requests answered 400 / 415.
    private(set) var rejectedRequests = 0
    /// Seconds of cloud audio (made at the speed) stored, with the time each piece arrived.
    private(set) var deliveries: [(time: TimeInterval, audioSeconds: TimeInterval)] = []
    private(set) var localVoiceSeconds: TimeInterval = 0
    private(set) var waitingSeconds: TimeInterval = 0
    /// Times the buffer ran out while cloud audio was playing.
    private(set) var underruns: [TimeInterval] = []
    /// Times playback went from the on-device voice back to cloud audio.
    private(set) var returnsToCloud: [TimeInterval] = []
    private(set) var localVoiceStarts: [TimeInterval] = []
    private(set) var violations: [String] = []
    /// Fewest request starts the limiter still had free in its window.
    private(set) var leastLimiterRoom = Int.max
    private(set) var gateWakeTimesWhileNoPath = 0
    /// Times a playback or interactive request was held because the limiter's window was full.
    private(set) var windowRefusals: [TimeInterval] = []
    /// When cloud audio for a sentence first arrived.
    private(set) var arrivalTimes: [Int: TimeInterval] = [:]

    // The buffering job.
    private(set) var job: Job?
    /// Seconds of the job's audio stored, with the time each piece arrived.
    private(set) var jobDeliveries: [(time: TimeInterval, audioSeconds: TimeInterval)] = []
    /// The longest stretch in which playback wanted an interactive or playback-class request
    /// and none was sent.
    private(set) var longestPlaybackWait: TimeInterval = 0
    private var playbackWantedSince: TimeInterval?
    /// What playback wanted at its last pass (nil: nothing), for the job's `AudioDemand`.
    private var lastPlaybackWant: PlanningPriority?

    init(options: Options = Options(), link: LinkScript = LinkScript()) {
        self.options = options
        self.link = link
        lastCheckRoundTrip = options.checkRoundTrip
        sentences = SimulatedBook.sentences(count: options.sentenceCount, seed: options.seed)
        audio = AudioLengthModel(
            perCharacter: SynthesisSeeds.audioSecondsPerCharacter / options.speed,
            perRequest: SynthesisSeeds.audioSecondsPerRequest / options.speed)
        let policy = BufferPolicy(
            settings: BufferSettings(aheadMinutes: options.aheadMinutes), synthesisSpeed: options.speed,
            secondsPerCharacter: audio.perCharacter)
        planner = AheadPlanner(policy: policy, requestSize: options.userSize, audio: audio)
        piecePlanner = PiecePlanner(
            sentences: sentences, requestSize: options.userSize, secondsPerCharacter: policy.secondsPerCharacter)
        handoff = HandoffPlanner(requestSize: options.userSize)
        limiter = SlidingWindowRateLimiter(clock: clock)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        ledger = UsageLedger(
            keyFingerprint: "rig", store: InMemoryUsageStore(), clock: clock,
            currentDate: { [clock] in start.addingTimeInterval(clock.now()) })
        coverage = CoverageMap(chapterIndex: 0, fingerprint: SimulatedBook.voice, sentences: sentences, pieces: [])
        var health = ProviderHealth.Configuration()
        health.cooldownJitterFraction = 0
        gate.register(Self.config, host: SimulatedBook.host, tier: .f0, healthConfiguration: health)
        // The listener presses play at time 0, at the start of the book.
        debouncer.seek(to: 0, at: 0)
        gate.playbackCommand(now: 0)
    }

    var now: TimeInterval { TimeInterval(tick) * options.step }

    // MARK: - Script

    func at(_ time: TimeInterval, _ fire: @escaping (ListeningRig) -> Void) {
        events.append((time, fire))
    }

    /// A seek (or skip) to `sentence`: a playback command for the gate, a new target for
    /// the debouncer.
    func seek(to sentence: Int) {
        playhead = sentence
        offset = 0
        stayed = 0
        stalledFor = 0
        mode = coverage.duration(ofSentence: sentence) != nil ? .cloud : .waiting
        debouncer.seek(to: sentence, at: now)
        gate.playbackCommand(now: now, startsPlayback: false)
    }

    /// Starts a buffering job of another book: `characters` of generated text (a 15 h
    /// download is about 270,000), bought at `userSize` per request.
    func startJob(characters: Int, userSize: Int = 1000, seed: UInt64 = 7) {
        let all = SimulatedBook.sentences(count: characters / 20 + 10, seed: seed)
        var total = 0
        let count = all.prefix { sentence in
            defer { total += sentence.characterCount }
            return total < characters
        }.count
        let policy = BufferPolicy(
            settings: BufferSettings(aheadMinutes: options.aheadMinutes), synthesisSpeed: options.speed,
            secondsPerCharacter: audio.perCharacter)
        job = Job(
            sentences: all, range: 0..<count, userSize: userSize,
            planner: AheadPlanner(policy: policy, requestSize: userSize, audio: audio),
            piecePlanner: PiecePlanner(sentences: all, requestSize: userSize, secondsPerCharacter: policy.secondsPerCharacter),
            coverage: CoverageMap(chapterIndex: 0, fingerprint: SimulatedBook.voice, sentences: all, pieces: []),
            startedAt: now)
    }

    func run(until end: TimeInterval) async {
        while now <= end + 1e-9 {
            clock.advance(by: now - clock.now())
            reportPath()
            for index in events.indices.reversed() where events[index].at <= now + 1e-9 {
                let event = events.remove(at: index)
                event.fire(self)
            }
            finishCheckIfDue()
            await advanceFlights()
            if tick > 0, options.listens { play() }
            var rounds = 0
            while rounds < 3, await scheduleOnce() { rounds += 1 }
            var jobRounds = 0
            while jobRounds < 2, await scheduleJob() { jobRounds += 1 }
            let usage = limiter.usage()
            leastLimiterRoom = min(leastLimiterRoom, usage.maxStartsPerWindow - usage.startsInWindow)
            if gate.selection(current: Self.config, now: now, bufferedSeconds: lastBuffered) != .use(Self.config) {
                violations.append("network trouble moved playback off its config at \(now)")
            }
            tick += 1
        }
    }

    // MARK: - Figures

    var storedAheadSeconds: TimeInterval {
        mode == .cloud ? planner.levels(coverage: coverage, demand: planningDemand()).storedAheadSeconds : 0
    }

    var lostCounted: Int { losses.reduce(0) { $0 + $1.counted } }
    var boughtCounted: Int { texts.reduce(0) { $0 + $1.counted } }
    var cloudAudioSeconds: TimeInterval { deliveries.reduce(0) { $0 + $1.audioSeconds } }
    var textsInFlight: Int { flights.count }
    var state: CloudState? { gate.state(for: Self.config, now: now) }

    func texts(from start: TimeInterval, to end: TimeInterval) -> [TextStart] {
        texts.filter { $0.time >= start && $0.time < end }
    }

    func checks(from start: TimeInterval, to end: TimeInterval) -> Int {
        checks.count { $0.time >= start && $0.time < end }
    }

    func lost(from start: TimeInterval, to end: TimeInterval) -> Int {
        losses.reduce(0) { $1.time >= start && $1.time < end ? $0 + $1.counted : $0 }
    }

    func lossCount(from start: TimeInterval, to end: TimeInterval) -> Int {
        losses.count { $0.time >= start && $0.time < end }
    }

    func cloudAudio(from start: TimeInterval, to end: TimeInterval) -> TimeInterval {
        deliveries.reduce(0) { $1.time >= start && $1.time < end ? $0 + $1.audioSeconds : $0 }
    }

    /// The most request starts in any rolling 60 s (PLAN 6.5: at most 18 per key).
    var mostStartsInAnyMinute: Int {
        texts.indices.map { first in texts[first...].prefix { $0.time - texts[first].time < 60 }.count }.max() ?? 0
    }

    /// The ledger's own totals, to compare with what the rig saw.
    func ledgerTotals() async -> UsageTotals { await ledger.totals() }

    // MARK: - Network

    private func reportPath() {
        let reported = link.path(now)
        guard reported != lastPath else { return }
        lastPath = reported
        let running = gate.pathChanged(to: reported, now: now)
        // Rule 5: a running request is canceled only if its interface is gone from the
        // path and it has been silent for 3 s. The gate says which and when.
        for token in running {
            guard let index = flights.firstIndex(where: { $0.token == token }) else { continue }
            switch gate.cancellationAdvice(for: token, now: now) {
            case .leaveRunning: flights[index].cancelAt = nil
            case .recheck(let time): flights[index].cancelAt = time
            case .mayCancel: flights[index].cancelAt = now
            }
        }
        // A check that was on its way fails with the connection it was using.
        if pendingCheck != nil {
            pendingCheck?.finishAt = now
            pendingCheck?.result = .noAnswer
        }
    }

    private var hasPath: Bool { lastPath != NetworkPath.none }

    private func startCheck(_ permit: CheckPermit) {
        guard let token = gate.beginCheck(permit, now: now) else {
            violations.append("a fresh check permit was refused at \(now)")
            return
        }
        checks.append((now, false))
        var pending = PendingCheck(token: token, record: checks.count - 1, finishAt: now, result: .noPath)
        if hasPath {
            let fresh = connectedSession != permit.session
            let timeout = fresh ? permit.connectTimeoutSeconds : permit.answerTimeoutSeconds
            // The first packet goes now and again at the retry offsets.
            let attempt = ([0] + options.connectRetryOffsets).first { $0 < timeout && link.works(now + $0) }
            if let attempt {
                // The round trip is the answer time on the open connection (request start
                // to response start in the task metrics), not the wait for the connection.
                pending.finishAt = now + attempt + options.checkRoundTrip
                pending.result = .answered(status: 401, roundTripSeconds: options.checkRoundTrip)
            } else {
                pending.finishAt = now + timeout
                pending.result = .noAnswer
            }
        }
        pendingCheck = pending
    }

    private func finishCheckIfDue() {
        guard let pending = pendingCheck, pending.finishAt <= now + 1e-9 else { return }
        pendingCheck = nil
        let verdict = gate.finishCheck(pending.token, result: pending.result, now: now)
        if case .passed(let roundTrip) = verdict {
            checks[pending.record].passed = true
            lastPassedCheckAt = now
            lastCheckRoundTrip = roundTrip
            connectedSession = pending.token.session
        }
    }

    private func advanceFlights() async {
        var finished: [(flight: Flight, report: AttemptReport, networkWentAway: Bool)] = []
        for index in flights.indices {
            var flight = flights[index]
            let onPath = flight.interface.map { lastPath?.contains($0) ?? true } ?? true
            if link.works(now), onPath, !flight.stalledForGood {
                flight.progress += options.step
                let total = latency.expectedFinish(characters: flight.piece.characterCount)
                if flight.progress >= Self.firstByteSeconds,
                   flight.piece.sentenceRange.contains(where: link.rejectedSentences.contains) {
                    // The service answers at once with an error status and no audio.
                    finished.append((flight, AttemptReport(
                        requestStarted: true, bodyFullySent: true, httpStatus: 400, bytesReceived: 0), false))
                    flights[index] = flight
                    continue
                }
                if flight.progress >= Self.firstByteSeconds {
                    let allBytes = Int(audio.expectedDuration(characters: flight.piece.characterCount) * Self.bytesPerAudioSecond)
                    let share = min(max((flight.progress - Self.firstByteSeconds) / max(total - Self.firstByteSeconds, 0.01), 0), 1)
                    var bytes = Int(Double(allBytes) * share)
                    let limit = link.stallAfterBytes(now)
                    if limit == 0 {
                        // The request left and no response comes back at all.
                        flight.stalledForGood = true
                    } else {
                        if let limit, bytes >= limit {
                            bytes = limit
                            flight.stalledForGood = true
                        }
                        flight.statusReceived = true
                        flight.deliveredBytes = max(flight.deliveredBytes, bytes)
                        flight.lastActivityAt = now
                        gate.noteBytesReceived(flight.token, now: now)
                    }
                }
                if flight.progress >= total - 1e-9, !flight.stalledForGood {
                    finished.append((flight, AttemptReport(
                        requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: allBytes(flight),
                        audioIsSilentOrTooShort: flight.piece.sentenceRange.contains(where: link.silentSentences.contains)), false))
                    flights[index] = flight
                    continue
                }
            }
            if let cancelAt = flight.cancelAt, now >= cancelAt - 1e-9 {
                switch gate.cancellationAdvice(for: flight.token, now: now) {
                case .leaveRunning:
                    flight.cancelAt = nil
                case .recheck(let time):
                    flight.cancelAt = time
                case .mayCancel:
                    finished.append((flight, AttemptReport(
                        urlErrorCode: -999, requestStarted: true, bodyFullySent: true,
                        httpStatus: flight.statusReceived ? 200 : nil, bytesReceived: flight.deliveredBytes,
                        canceledByUs: true), true))
                    flights[index] = flight
                    continue
                }
            }
            if now - flight.lastActivityAt >= RetryDefaults.idleTimeoutSeconds - 1e-9 {
                // No fixed total timeout; only silence ends a request.
                finished.append((flight, AttemptReport(
                    urlErrorCode: -1001, requestStarted: true, bodyFullySent: true,
                    httpStatus: flight.statusReceived ? 200 : nil, bytesReceived: flight.deliveredBytes), false))
            }
            flights[index] = flight
        }
        guard !finished.isEmpty else { return }
        let done = Set(finished.map(\.flight.token))
        flights.removeAll { done.contains($0.token) }
        for entry in finished {
            await settle(entry.flight, report: entry.report, networkWentAway: entry.networkWentAway)
        }
        coverage = CoverageMap(chapterIndex: 0, fingerprint: SimulatedBook.voice, sentences: sentences, pieces: pieces)
        if let job {
            self.job?.coverage = CoverageMap(
                chapterIndex: 0, fingerprint: SimulatedBook.voice, sentences: job.sentences, pieces: job.pieces)
        }
    }

    private func allBytes(_ flight: Flight) -> Int {
        Int(audio.expectedDuration(characters: flight.piece.characterCount) * Self.bytesPerAudioSecond)
    }

    private func settle(_ flight: Flight, report: AttemptReport, networkWentAway: Bool) async {
        let sentences = flight.isJob ? (job?.sentences ?? self.sentences) : self.sentences
        let piecePlanner = flight.isJob ? (job?.piecePlanner ?? self.piecePlanner) : self.piecePlanner
        let outcome = AttemptClassifier.classify(report)
        var result = TextResult(outcome: outcome, canceledBecauseNetworkWentAway: networkWentAway)
        var stored: StoredPiece?
        switch outcome {
        case .complete:
            let duration = audio.expectedDuration(characters: flight.piece.characterCount)
            // "Clean" = the whole response arrived faster than it plays.
            result.deliveredFasterThanPlayback = now - flight.token.startedAt < duration
            stored = StoredPiece(
                bookID: "book", chapterIndex: 0, utf16Range: flight.piece.utf16Range, sentences: flight.piece.sentences,
                fingerprint: SimulatedBook.voice, duration: duration, byteCount: report.bytesReceived,
                createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        case .startedThenDropped:
            // Rule 5: keep the received part up to its last sentence boundary that is
            // surely inside it (the pause after the sentence was received too).
            let receivedAudio = Double(report.bytesReceived) / Self.bytesPerAudioSecond
            var end: TimeInterval = 0
            var kept = 0
            for index in flight.piece.sentenceRange where !sentences[index].isSkipped {
                end += Double(sentences[index].characterCount) * audio.perCharacter
                guard end + 0.3 <= receivedAudio else { break }
                kept += 1
            }
            let salvage = piecePlanner.salvage(flight.piece, lastConfirmedEntry: kept > 0 ? kept - 1 : nil)
            result.keptCounted = salvage.keptBillable(SimulatedBook.counted)
            result.deliveredCharacters = min(Int(receivedAudio / audio.perCharacter), flight.piece.characterCount)
            if let keptPiece = salvage.kept {
                stored = salvage.storedPiece(
                    bookID: "book", chapterIndex: 0, fingerprint: SimulatedBook.voice,
                    duration: Double(keptPiece.characterCount) * audio.perCharacter,
                    byteCount: report.bytesReceived, createdAt: Date(timeIntervalSince1970: 1_800_000_000))
            }
        default:
            break
        }
        guard let settlement = gate.finishText(
            flight.token, result: result, limiterUsage: limiter.usage(), now: now, using: &generator
        ) else {
            violations.append("a token was not accepted back at \(now)")
            return
        }
        limiter.settle(settlement.ticket, refund: settlement.refundLimiterSlot)
        if settlement.wasRateLimited { limiter.noteRateLimited() }
        let booked = await ledger.settle(flight.reservation, received: settlement.usage.received, lost: settlement.usage.lost)
        if booked != settlement.usage {
            violations.append("the ledger booked \(String(describing: booked)), the gate said \(settlement.usage)")
        }
        if settlement.usage.lost > 0 { losses.append((now, settlement.usage.lost)) }
        receivedCounted += settlement.usage.received
        releasedCounted += settlement.usage.reserved - settlement.usage.received - settlement.usage.lost
        if settlement.followUp == .resanitizeThenHandOn { rejectedRequests += 1 }
        // What happens to the text of the request.
        switch settlement.followUp {
        case .stored, .requestAgainThroughGate:
            break
        case .neverResendToThisVoice:
            if flight.isJob { job?.excluded.append(flight.piece.sentenceRange) } else { excluded.append(flight.piece.sentenceRange) }
        case .resanitizeThenHandOn:
            // Re-sanitize and retry once; then hand the range on so the queue is not blocked.
            let first = flight.piece.sentenceRange.lowerBound
            rejections[first, default: 0] += 1
            if PieceErrorPolicy.decision(rejections: rejections[first] ?? 1) == .handToNextConfig {
                if flight.isJob { job?.excluded.append(flight.piece.sentenceRange) } else { excluded.append(flight.piece.sentenceRange) }
            }
        }
        if let stored, flight.isJob {
            job?.pieces.append(stored)
            jobDeliveries.append((now, stored.duration))
            if outcome == .complete { connectedSession = flight.token.session }
        } else if let stored {
            let first = sentences.firstIndex { $0.sentence.range.lowerBound == stored.utf16Range.lowerBound }
            if let first, arrivalTimes[first] == nil { arrivalTimes[first] = now }
            pieces.append(stored)
            deliveries.append((now, stored.duration))
            if outcome == .complete { connectedSession = flight.token.session }
        }
    }

    // MARK: - The listener

    private func isCovered(_ sentence: Int) -> Bool {
        sentence < sentences.count && coverage.duration(ofSentence: sentence) != nil
    }

    private func isExcluded(_ sentence: Int) -> Bool {
        excluded.contains { $0.contains(sentence) }
    }

    private func play() {
        let step = options.step
        switch mode {
        case .cloud:
            var budget = step
            while budget > 1e-12 {
                guard playhead < sentences.count else { return }
                guard let duration = coverage.duration(ofSentence: playhead) else {
                    if isExcluded(playhead) {
                        // Handed on: the on-device voice (the only other voice here)
                        // speaks it at once; there is nothing to wait for.
                        mode = .local
                        localVoiceStarts.append(now)
                        return
                    }
                    mode = .waiting
                    stalledFor = 0
                    underruns.append(now)
                    return
                }
                let left = duration - offset
                if left > budget {
                    offset += budget
                    budget = 0
                } else {
                    budget -= left
                    playhead += 1
                    offset = 0
                }
            }
            stayed += step

        case .waiting:
            if isCovered(playhead) {
                mode = .cloud
                return
            }
            if isExcluded(playhead) {
                mode = .local
                localVoiceStarts.append(now)
                return
            }
            stalledFor += step
            waitingSeconds += step
            if stalledFor >= options.graceSeconds {
                mode = .local
                localVoiceStarts.append(now)
            }

        case .local:
            // The on-device voice speaks sentence by sentence at the same pace, and playback
            // switches back at the first sentence boundary covered by cloud audio.
            localVoiceSeconds += step
            stayed += step
            var budget = step
            while budget > 1e-12, playhead < sentences.count {
                let left = Double(sentences[playhead].characterCount) * audio.perCharacter - offset
                if left > budget {
                    offset += budget
                    budget = 0
                } else {
                    budget -= left
                    playhead += 1
                    offset = 0
                    if isCovered(playhead) {
                        mode = .cloud
                        returnsToCloud.append(now)
                        return
                    }
                }
            }
        }
    }

    // MARK: - The scheduler

    /// Playback's requests in flight (the job's are of another book).
    private var flightRanges: [Range<Int>] { flights.filter { !$0.isJob }.map(\.piece.sentenceRange) }

    /// Where the on-device voice is, for the hand-off.
    private var localPlayhead: HandoffPlanner.LocalPlayhead {
        HandoffPlanner.LocalPlayhead(
            sentence: playhead,
            remainingSeconds: Double(sentences[playhead].characterCount) * audio.perCharacter - offset,
            secondsPerCharacter: audio.perCharacter)
    }

    private func planningDemand(from anchor: Int? = nil) -> AheadPlanner.Demand {
        AheadPlanner.Demand(
            playheadSentence: anchor ?? playhead,
            playheadAudioOffset: anchor == nil && mode == .cloud ? offset : 0,
            stayedSeconds: stayed,
            inFlight: flightRanges,
            playbackRequestsInFlight: flights.count { $0.priority != .download },
            downloadRequestsInFlight: flights.count { $0.priority == .download },
            isAudioPlaying: mode != .waiting,
            excluded: excluded,
            seeksKeepComing: debouncer.seeksKeepComing(now: now))
    }

    /// One pass of the scheduler. True when a text request was started and another may follow.
    private func scheduleOnce() async -> Bool {
        guard options.listens, playhead < sentences.count, debouncer.mayRequest(now: now + 1e-9) else { return false }

        // 1. What audio is needed (the planners' view, no permit yet). On the on-device
        //    voice the hand-off planner decides: a hand-off piece, or on from cloud audio
        //    that is stored or in flight where its lead points.
        var anchor: Int?
        var needsHandoff = false
        if mode == .local {
            switch handoff.step(
                coverage: coverage, local: localPlayhead, lastCheckRoundTrip: lastCheckRoundTrip,
                inFlight: flightRanges, excluded: excluded) {
            case .handOff: needsHandoff = true
            case .continueFrom(let sentence): anchor = sentence
            case .nothing: return false
            }
        }
        let demand = planningDemand(from: anchor)
        let wanted: PlanningPriority? = needsHandoff ? .interactive : planner.wantedPriority(coverage: coverage, demand: demand)
        lastPlaybackWant = wanted
        if let wanted, wanted != .download {
            if playbackWantedSince == nil { playbackWantedSince = now }
        } else {
            playbackWantedSince = nil
        }
        guard let wanted else { return false }
        let levels = planner.levels(coverage: coverage, demand: demand)
        let buffered = mode == .cloud ? levels.storedAheadSeconds : 0
        lastBuffered = buffered
        let audioDemand = AudioDemand(
            isPlaying: mode != .waiting, isWaitingForNetwork: mode == .waiting, localVoiceActive: mode == .local,
            bufferedSeconds: buffered, bufferAtTarget: wanted == .download, hasUnfinishedBufferingJob: wanted == .download)
        let purpose: TextPurpose = switch wanted {
        case .interactive: .interactive
        case .playback: .playback
        case .download: .buffering
        }

        // 2. What the gate allows.
        let action = gate.nextAction(
            for: Self.config, purpose: purpose, now: now, demand: audioDemand, userSize: options.userSize)
        switch action {
        case .sendNothing(let reason, let wakeAt):
            if !hasPath {
                if reason != .offline { violations.append("with no path the gate answered \(reason) at \(now)") }
                if wakeAt != nil { gateWakeTimesWhileNoPath += 1 }
            }
            if let wakeAt, wakeAt <= now { violations.append("wake time \(wakeAt) is not after \(now)") }
            return false

        case .runReachabilityCheck(let permit):
            if !hasPath, !permit.isForced { violations.append("a check was allowed with no path at \(now)") }
            startCheck(permit)
            return false

        case .sendText(let permit):
            // 3. What to send: the planner under the permit's caps, handed over unchanged.
            var decision: (piece: PlannedPiece, priority: PlanningPriority)?
            var planFrom: AheadPlanner.Demand? = demand
            if mode == .local {
                // The same question under the permit's caps (a smaller piece has a
                // shorter lead, so the answer can differ from step 1).
                switch handoff.limited(by: permit.planningCaps).step(
                    coverage: coverage, local: localPlayhead, lastCheckRoundTrip: lastCheckRoundTrip,
                    inFlight: flightRanges, excluded: excluded) {
                case .handOff(let target):
                    decision = (target.piece, .interactive)
                    planFrom = nil
                case .continueFrom(let sentence):
                    planFrom = planningDemand(from: sentence)
                case .nothing:
                    planFrom = nil
                }
            }
            if let planFrom, case .request(let piece, let priority) = planner.next(
                coverage: coverage, demand: planFrom, caps: permit.planningCaps) {
                decision = (piece, priority)
            }
            // A download-class piece goes out on a buffering permit and nothing else does.
            guard let decision, (decision.priority == .download) == (permit.purpose == .buffering) else { return false }
            let requestClass: RequestClass = switch decision.priority {
            case .interactive: .interactive
            case .playback: .playback
            case .download: .download
            }

            // 4. A limiter slot, the gate's token, the ledger's reservation.
            let wantedAhead = planner.policy.wantedAheadSeconds(
                playbackRunSeconds: stayed, maxAheadSeconds: permit.planningCaps.maxAheadSeconds)
            let acquired = limiter.tryAcquire(
                requestClass, isPlaying: mode != .waiting, bufferedSeconds: buffered,
                deficitSeconds: wantedAhead - buffered)
            guard case .granted(let ticket) = acquired else {
                // Held for longer than the 1 s spacing: the 18 starts of the window are used up.
                if case .retry(let at) = acquired, requestClass != .download,
                   at - now > limiter.configuration.minSpacingSeconds + 1e-9 {
                    windowRefusals.append(now)
                }
                return false
            }
            let counted = SimulatedBook.counted(decision.piece.ttsText)
            let state = gate.state(for: Self.config, now: now) ?? .configError
            let spoken = decision.piece.sentenceRange.count { !sentences[$0].isSkipped }
            guard let token = gate.beginText(
                permit, characters: decision.piece.characterCount, isSingleSentence: spoken == 1,
                counted: counted, ticket: ticket, now: now
            ) else {
                limiter.refund(ticket)
                violations.append("a fresh text permit was refused at \(now)")
                return false
            }
            let reservation = await ledger.reserve(billable: counted)
            _ = debouncer.start(now: now + 1e-9)

            // The invariants of PLAN 12, on every text request.
            if !hasPath { violations.append("text was sent with no path at \(now)") }
            if state != .healthy, lastPassedCheckAt.map({ now - $0 > RetryDefaults.checkValiditySeconds }) ?? true {
                violations.append("text in \(state) at \(now) without a passed check in the previous 5 s")
            }
            if state != .healthy, !flights.isEmpty {
                violations.append("a second request in flight in \(state) at \(now)")
            }
            let longestSentence = decision.piece.sentenceRange.map { sentences[$0].characterCount }.max() ?? 0
            if decision.piece.characterCount > max(permit.maxCharacters, longestSentence) {
                violations.append("a piece of \(decision.piece.characterCount) under a cap of \(permit.maxCharacters) at \(now)")
            }
            texts.append(TextStart(
                time: now, characters: decision.piece.characterCount, counted: counted, state: state,
                priority: decision.priority, maxCharacters: permit.maxCharacters))
            flights.append(Flight(
                token: token, reservation: reservation, piece: decision.piece, priority: decision.priority,
                interface: lastPath?.identity?.primary, lastActivityAt: now))
            if decision.priority != .download, let since = playbackWantedSince {
                longestPlaybackWait = max(longestPlaybackWait, now - since)
                playbackWantedSince = nil
            }
            return true
        }
    }

    /// One pass of the buffering job (design-3 §6.1, the scheduler's download pass): after
    /// playback's, with the buffering purpose; `AheadPlanner.nextBufferingPiece` at the job's
    /// request size under the permit's caps; a `.download` limiter slot. True when a
    /// request was started and another may follow.
    private func scheduleJob() async -> Bool {
        guard let job, job.coveredAt == nil else { return false }
        let jobFlights = flights.filter(\.isJob)
        let inFlight = jobFlights.map(\.piece.sentenceRange)
        guard job.coverage.firstHole(in: job.range, inFlight: inFlight + job.excluded) != nil else {
            if jobFlights.isEmpty { self.job?.coveredAt = now }
            return false
        }
        let listening = options.listens && playhead < sentences.count
        let audible = listening && mode != .waiting
        let playbackNeeds = listening && lastPlaybackWant != nil && lastPlaybackWant != .download
        let audioDemand = AudioDemand(
            isPlaying: audible, isWaitingForNetwork: listening && mode == .waiting,
            localVoiceActive: listening && mode == .local, bufferedSeconds: audible ? lastBuffered : .infinity,
            bufferAtTarget: !playbackNeeds, hasUnfinishedBufferingJob: true)
        let action = gate.nextAction(
            for: Self.config, purpose: .buffering, now: now, demand: audioDemand, userSize: job.userSize)
        switch action {
        case .sendNothing(let reason, let wakeAt):
            if !hasPath {
                if reason != .offline { violations.append("with no path the gate answered the job \(reason) at \(now)") }
                if wakeAt != nil { gateWakeTimesWhileNoPath += 1 }
            }
            return false
        case .runReachabilityCheck(let permit):
            if !hasPath, !permit.isForced { violations.append("a check was allowed for the job with no path at \(now)") }
            startCheck(permit)
            return false
        case .sendText(let permit):
            guard case .request(let piece, _) = job.planner.nextBufferingPiece(
                coverage: job.coverage, range: job.range, inFlight: inFlight, excluded: job.excluded,
                downloadRequestsInFlight: flights.count { $0.priority == .download },
                otherRequestsInFlight: flights.count { $0.priority != .download }, isAudioPlaying: audible,
                caps: permit.planningCaps) else { return false }
            guard case .granted(let ticket) = limiter.tryAcquire(.download, isPlaying: audible) else { return false }
            let counted = SimulatedBook.counted(piece.ttsText)
            let state = gate.state(for: Self.config, now: now) ?? .configError
            let spoken = piece.sentenceRange.count { !job.sentences[$0].isSkipped }
            guard let token = gate.beginText(
                permit, characters: piece.characterCount, isSingleSentence: spoken == 1, counted: counted,
                ticket: ticket, now: now
            ) else {
                limiter.refund(ticket)
                violations.append("a fresh job permit was refused at \(now)")
                return false
            }
            let reservation = await ledger.reserve(billable: counted)
            if !hasPath { violations.append("job text was sent with no path at \(now)") }
            if state != .healthy, lastPassedCheckAt.map({ now - $0 > RetryDefaults.checkValiditySeconds }) ?? true {
                violations.append("job text in \(state) at \(now) without a passed check in the previous 5 s")
            }
            if state != .healthy, !flights.isEmpty {
                violations.append("a second request in flight (the job's) in \(state) at \(now)")
            }
            texts.append(TextStart(
                time: now, characters: piece.characterCount, counted: counted, state: state, priority: .download,
                maxCharacters: permit.maxCharacters, isJob: true))
            flights.append(Flight(
                token: token, reservation: reservation, piece: piece, priority: .download,
                interface: lastPath?.identity?.primary, lastActivityAt: now, isJob: true))
            return true
        }
    }
}
