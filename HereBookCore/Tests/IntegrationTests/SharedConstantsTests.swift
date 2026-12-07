import CoreModel
import Foundation
import Testing
import TTSConfig
import TTSControl
import TTSPlanning

/// One concept, one meaning: the numbers several modules use are the plan's, and the modules
/// agree on them.
@Suite struct SharedConstantsTests {
    @Test func requestSizeIsThePlansEverywhere() {
        // Decision 96: Azure's setting goes up to 2,000; the planners take up to 4,096 (an
        // OpenAI-compatible server's input limit).
        #expect(RequestSize.range == 50...2000)
        #expect(RequestSize.largestRange == 50...4096)
        #expect(RequestSize.step == 50)
        // design-2 §2.1: "Later Requests" defaults to 1,000 (build 1: 300).
        #expect(RequestSize.defaultCharacters == 1000)
        #expect(PiecePlanner.requestSizeRange == RequestSize.largestRange)
        #expect(PiecePlanner.defaultRequestSize == AzureVoiceConfig.defaultMaxRequestCharacters)

        // The planner's clamp is an OpenAI-compatible config's; an Azure config's stops at
        // its own ceiling and agrees below it.
        for size in [-5, 0, 49, 50, 300, 700, 1000, 1001, 2000, 2001, 4096, 50_000] {
            let azure = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural", maxRequestCharacters: size)
            let server = OpenAICompatibleVoiceConfig(
                baseURL: "http://h/v1", model: "m", voice: "v", maxRequestCharacters: size)
            let planned = PiecePlanner(sentences: [], requestSize: size).requestSize
            #expect(planned == server.maxRequestCharacters)
            #expect(min(planned, RequestSize.range.upperBound) == azure.maxRequestCharacters)
        }
    }

    /// design-2 §2.1 and requests-6 decision 50: the first request size and the ladder after
    /// a change (the lazy cut's lead and margin are gone).
    @Test func firstRequestSizeAndRetuneLadderAreTheDesigns() {
        #expect(FirstRequestSize.range == 50...500)
        #expect(FirstRequestSize.step == 10)
        #expect(FirstRequestSize.defaultCharacters == 100)
        #expect(FirstRequestSize.range.contains(FirstRequestSize.defaultCharacters))
        #expect(FirstRequestSize.range.upperBound <= RequestSize.range.upperBound)
        #expect(FirstRequestSize.clamped(10) == 50)
        #expect(FirstRequestSize.clamped(501) == 500)
        #expect(RetuneDefaults.firstStepCharacters == 20)
        #expect(RetuneDefaults.firstStepCharacters < FirstRequestSize.range.lowerBound)
    }

    @Test func smallPieceSizeIsThePlansEverywhere() {
        #expect(RequestSize.smallPieceCharacters == 80)
        #expect(ProviderHealth.Configuration().smallPieceCharacters == 80)
        #expect(WasteGovernor.Configuration().strictPieceCharacters == 80)
        #expect(CloudGate<String>.Policy().smallPieceCharacters == 80)
        #expect(RetryDefaults.recoveryLadder.first == 80)
        #expect(RetryDefaults.sizeCeiling(afterLosing: 100) == 80)
        #expect(PiecePlanner.smallPieceCharacters == 80)
        #expect(HandoffPlanner(requestSize: 700).maxCharacters == 80)
    }

    @Test func bufferThresholdsAreThePlansEverywhere() {
        #expect(BufferThresholds.lowWaterSeconds == 60)
        #expect(BufferThresholds.urgentSeconds == 30)
        #expect(BufferPolicy.lowWater == RateLimiterConfiguration().lowWaterSeconds)
        #expect(BufferPolicy.refillDeficit == RateLimiterConfiguration().refillDeficitSeconds)
        #expect(BufferThresholds.urgentSeconds == ProviderHealth.Configuration().probeLeadSeconds)
        #expect(LocalFallbackPolicy.pauseAfterSilenceSeconds == 60)
    }

    /// The planning module and the limiter both state the in-flight rule of PLAN 6.3.
    @Test func inFlightRuleAgreesBetweenPlannerAndLimiter() {
        let limiter = RateLimiterConfiguration()
        for aheadMinutes in BufferSettings.aheadMinuteOptions {
            let policy = BufferPolicy(settings: BufferSettings(aheadMinutes: aheadMinutes))
            for run: TimeInterval in [0, 59, 60, 600] {
                for buffered: TimeInterval in stride(from: 0, through: 3700, by: 7.5) {
                    let deficit = policy.wantedAheadSeconds(playbackRunSeconds: run) - buffered
                    let fromLimiter = limiter.maxInFlightPlayback(bufferedSeconds: buffered, deficitSeconds: deficit)
                    #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: buffered, playbackRunSeconds: run) == fromLimiter)
                    #expect(policy.maxPlaybackRequestsInFlight(
                        bufferedSeconds: buffered, playbackRunSeconds: run, hasInteractiveRequest: true
                    ) == fromLimiter + limiter.maxInFlightInteractive)
                }
            }
        }
    }

    @Test func limiterUsesEighteenOfTheConfigsTwenty() {
        let limits = AzureVoiceConfig.Limits()
        #expect(limits.requestsPerMinute == 20)
        #expect(limits.monthlyAllowance == 500_000)
        #expect(ProviderLimitDefaults.monthlyAllowance == limits.monthlyAllowance)

        let fromConfig = RateLimiterConfiguration(requestsPerMinute: limits.requestsPerMinute)
        #expect(fromConfig == RateLimiterConfiguration())
        #expect(fromConfig.maxStartsPerWindow == 18)
        #expect(fromConfig.downloadMaxStartsPerWindow == 12)
        #expect(fromConfig.windowSeconds == 60)
        // The Download sheet's estimate uses the limiter's share for downloads.
        #expect(DownloadEstimate.maxStartsPerMinute == fromConfig.downloadMaxStartsPerWindow)
        #expect(RetryDefaults.downloadMaxStartsPerMinute == 12)

        // An edited limit keeps the margin of 2 and never drops to zero.
        #expect(RateLimiterConfiguration(requestsPerMinute: 200).maxStartsPerWindow == 198)
        #expect(RateLimiterConfiguration(requestsPerMinute: 200).downloadMaxStartsPerWindow == 132)
        #expect(RateLimiterConfiguration(requestsPerMinute: 1).maxStartsPerWindow == 1)
        #expect(RateLimiterConfiguration(requestsPerMinute: 0).maxStartsPerWindow == 1)
    }

    /// PLAN 6.7 rule 6 (draft 6). Replaces `wasteGovernorThresholdUsesTheConfigsAllowanceAndTheCounter`,
    /// which pinned draft 5's "1% of the monthly allowance": the thresholds are absolute now,
    /// 1,500 and 3,000 counted characters in a rolling hour, as the counter counts them (each
    /// character once, decision 98: the same text as 3,000 and 6,000 counted twice before).
    @Test func wasteGovernorThresholdsAreAbsoluteCountedCharacters() {
        let config = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural")
        let lost = BillableCounter.count(text: String(repeating: "字", count: 1500), config: config)
        #expect(lost == 1500)
        #expect(RetryDefaults.carefulAboveLostCounted == 1500)
        #expect(RetryDefaults.strictAboveLostCounted == 3000)

        var governor = WasteGovernor()
        governor.recordLoss(counted: lost, now: 0)
        #expect(governor.mode(now: 0) == .normal)                     // "above 1,500"
        governor.recordLoss(counted: 2, now: 1)
        #expect(governor.mode(now: 1) == .careful)
        #expect(governor.maxPieceCharacters(config.maxRequestCharacters, now: 1) == 150)
        #expect(governor.nextTextTime(now: 1) == nil)                 // careful mode has no gap
        governor.recordLoss(counted: lost, now: 2)
        #expect(governor.mode(now: 2) == .strict)
        #expect(governor.maxPieceCharacters(config.maxRequestCharacters, now: 2) == RequestSize.smallPieceCharacters)
        #expect(governor.nextTextTime(now: 2) == 2 + RetryDefaults.strictGapAfterLossSeconds)
        // The losses leave the window after an hour.
        #expect(governor.mode(now: 3 + RetryDefaults.wasteWindowSeconds) == .normal)
    }

    /// PLAN 5.4, 6.7 (draft 6). Replaces `healthSizesFeedThePlanner`, which pinned draft 5:
    /// a transport failure shrank a config's own health and the retry was half the size.
    /// Now a transport loss is not a state of a config; the gate's link state hands the
    /// planner the size (80, then the ladder under the ceiling of max(80, S / 2)), and the
    /// planner plans exactly under what the permit says.
    @Test func sizesAfterALossComeFromTheGatesPermitAndThePlannerObeys() throws {
        let host = HostKey("westus.tts.speech.microsoft.com")
        let userSize = 700
        var gate = CloudGate<String>()
        gate.register("a", host: host)
        gate.pathChanged(to: .available(NetworkIdentity(primary: NetworkInterface(kind: .wifi, name: "en0"))), now: 0)
        let clock = ManualTimeSource()
        let limiter = SlidingWindowRateLimiter(clock: clock)
        let sentences = SimulatedBook.sentences(count: 400, seed: 5)
        // About a minute is stored and playback has long settled, so that the planner wants
        // a full playback piece and only the permit limits its size.
        let head = try #require(PiecePlanner(sentences: sentences, requestSize: 300).plan(hole: 0..<40).first)
        let coverage = CoverageMap(chapterIndex: 0, fingerprint: SimulatedBook.voice, sentences: sentences, pieces: [
            StoredPiece(
                bookID: "book", chapterIndex: 0, utf16Range: head.utf16Range, sentences: head.sentences,
                fingerprint: SimulatedBook.voice, duration: Double(head.characterCount) * 0.2, byteCount: 1,
                createdAt: Date(timeIntervalSince1970: 0)),
        ])
        let planner = AheadPlanner(requestSize: userSize)
        let demand = AudioDemand(isPlaying: true, bufferedSeconds: 30)
        var now: TimeInterval = 0

        /// One check if asked for, then one request planned under the permit's caps and
        /// answered with `result`. Returns the permit and the planned piece.
        func send(_ result: TextResult) throws -> (permit: TextPermit<String>, piece: PlannedPiece) {
            clock.advance(by: now - clock.now())
            if case .runReachabilityCheck(let check) = gate.nextAction(for: "a", now: now, demand: demand, userSize: userSize) {
                let begun = gate.beginCheck(check, now: now)
                gate.finishCheck(try #require(begun), result: .answered(status: 401, roundTripSeconds: 0.085), now: now)
            }
            guard case .sendText(let permit) = gate.nextAction(for: "a", now: now, demand: demand, userSize: userSize) else {
                throw GateRefused()
            }
            let piece = try #require(planner.next(
                coverage: coverage, demand: AheadPlanner.Demand(playheadSentence: 0), caps: permit.planningCaps).piece)
            guard case .granted(let ticket) = limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 0) else {
                throw GateRefused()
            }
            let begun = gate.beginText(
                permit, characters: piece.characterCount, counted: 2 * piece.characterCount + 40, ticket: ticket, now: now)
            let finished = gate.finishText(try #require(begun), result: result, now: now)
            let settlement = try #require(finished)
            limiter.settle(settlement.ticket, refund: settlement.refundLimiterSlot)
            return (permit, piece)
        }

        // Healthy: the user's size, no ceiling, the in-flight numbers of 6.3.
        let first = try send(.complete())
        #expect(first.permit.planningCaps == PlanningCaps(maxPieceCharacters: userSize))
        #expect(first.piece.characterCount > 600 && first.piece.characterCount <= userSize)

        // The next 700-character piece is lost in transport.
        now += 2
        let lostPiece = try send(.possiblySent())
        #expect(lostPiece.piece.characterCount > 600)
        // Not a state of the config: its own health is untouched, so the list is not walked.
        #expect(gate.health(for: "a")?.state == .healthy)
        #expect(gate.state(for: "a", now: now) == .degraded)
        #expect(gate.selection(current: "a", now: now, bufferedSeconds: 0) == .use("a"))

        // The first text after it is no larger than what the lost response delivered
        // (rule 3). Nothing came back, so it is one sentence: the permit says so and the
        // planner makes one sentence of it.
        let ceiling = RetryDefaults.sizeCeiling(afterLosing: lostPiece.piece.characterCount)
        now += 2
        let sentence = try send(.complete())
        #expect(sentence.permit.planningCaps.lastDeliveredCharacters == 0)
        #expect(sentence.permit.planningCaps.sizeCeiling == ceiling)
        #expect(sentence.permit.planningCaps.maxRequestsInFlight == 1)
        #expect(sentence.permit.planningCaps.pieceLimit(userSize) == 1)
        #expect(sentence.piece.sentences.count == 1)
        #expect(sentence.piece.characterCount <= RequestSize.longestSentenceCharacters)

        // Then at most 80, one in flight, no far-ahead downloads, and the ladder, under
        // the ceiling of half the lost size.
        var sizes: [Int] = []
        for _ in 0..<5 {
            now += 2
            let next = try send(.complete())
            sizes.append(next.permit.maxCharacters)
            #expect(next.permit.planningCaps.maxPieceCharacters == next.permit.maxCharacters)
            #expect(next.permit.planningCaps.sizeCeiling == ceiling)
            #expect(next.permit.planningCaps.maxRequestsInFlight == 1)
            #expect(!next.permit.planningCaps.allowsDownloads)
            #expect(next.piece.characterCount <= next.permit.maxCharacters)
            // The planner fills what it is given, to within one sentence or back to the
            // last paragraph end that left it at least 40% full.
            #expect(next.piece.characterCount >= min(next.permit.maxCharacters - 45, next.permit.maxCharacters * 2 / 5))
        }
        #expect(sizes == [80, 150, 300, ceiling, ceiling])
        #expect((300...350).contains(ceiling))
    }

    struct GateRefused: Error {}
}
