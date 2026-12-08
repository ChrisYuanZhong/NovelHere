import CoreModel
import Foundation
import Testing
import TTSConfig
import TTSControl
import TTSPlanning

// Cross-module scenarios from the three reviews of the draft-6 retry code (quota, return to
// the cloud voice, conformance). Each one failed, or had no test, before the fixes.
// Set HB_SIM_REPORT=1 to print the figures.

private func report(_ name: String, _ figures: @autoclosure () -> String) {
    guard ProcessInfo.processInfo.environment["HB_SIM_REPORT"] != nil else { return }
    print("[review] \(name): \(figures())")
}

@Suite struct LowerConfigScenarios {
    /// PLAN 6.7: "the lower one buys at most ~2 minutes ahead"; PLAN 9: jobs pause on rate
    /// limiting; PLAN 5.4: the list is not a way to multiply quota. Gate, planner and the
    /// real limiter: config "a" (top) is only rate-limited, "b" stands in with its two
    /// minutes full, and a whole-chapter buffering job exists.
    @Test func aJobBuysNothingOnTheLowerConfigWhileTheHigherIsOnlyRateLimited() throws {
        let clock = ManualTimeSource()
        let limiterA = SlidingWindowRateLimiter(clock: clock)
        let limiterB = SlidingWindowRateLimiter(clock: clock)
        var gate = CloudGate<String>()
        var health = ProviderHealth.Configuration()
        health.cooldownJitterFraction = 0
        gate.register("a", host: HostKey("westus.tts.speech.microsoft.com"), tier: .f0, healthConfiguration: health)
        gate.register("b", host: HostKey("eastasia.tts.speech.microsoft.com"), tier: .f0, healthConfiguration: health)
        gate.pathChanged(to: .rigWifi, now: 0)
        let playing = AudioDemand(isPlaying: true, bufferedSeconds: 30)

        // "a": check, one request, answered 429.
        let check = try #require(gate.nextAction(for: "a", now: 0, demand: playing, userSize: 700).checkPermit)
        guard let checkToken = gate.beginCheck(check, now: 0) else {
            Issue.record("the check permit was refused")
            return
        }
        gate.finishCheck(checkToken, result: .answered(status: 401, roundTripSeconds: 0.1), now: 0)
        let permitA = try #require(gate.nextAction(for: "a", now: 0, demand: playing, userSize: 700).textPermit)
        guard case .granted(let ticketA) = limiterA.tryAcquire(.playback, isPlaying: true) else {
            Issue.record("no limiter slot")
            return
        }
        guard let tokenA = gate.beginText(permitA, characters: 700, counted: 1440, ticket: ticketA, now: 0) else {
            Issue.record("the text permit was refused")
            return
        }
        _ = gate.finishText(tokenA, result: .http(429), limiterUsage: limiterA.usage(), now: 0)
        #expect(gate.lowerConfigCap(for: "b") != nil)
        #expect(gate.selection(current: "a", now: 0, bufferedSeconds: 0) == .use("b"))

        // The job on "b", asked every quarter second for ten minutes (the 429 ladder needs
        // at least that long to reach `quotaSuspected`).
        let sentences = SimulatedBook.sentences(count: 1600, seed: 3)
        let coverage = CoverageMap(chapterIndex: 0, fingerprint: SimulatedBook.voice, sentences: sentences, pieces: [])
        let planner = AheadPlanner(policy: BufferPolicy(), requestSize: 700, audio: .seed)
        let demand = AudioDemand(isPlaying: true, bufferedSeconds: 120, bufferAtTarget: true, hasUnfinishedBufferingJob: true)
        var requests = 0
        var holds = Set<String>()
        while clock.now() < 600 {
            let now = clock.now()
            switch gate.nextAction(for: "b", purpose: .buffering, now: now, demand: demand, userSize: 700) {
            case .runReachabilityCheck(let permit):
                if let token = gate.beginCheck(permit, now: now) {
                    gate.finishCheck(token, result: .answered(status: 401, roundTripSeconds: 0.1), now: now)
                }
            case .sendText(let permit):
                if case .request(let piece, _) = planner.nextBufferingPiece(
                    coverage: coverage, range: 0..<sentences.count, isAudioPlaying: true, caps: permit.planningCaps),
                   case .granted(let ticket) = limiterB.tryAcquire(.download, isPlaying: true),
                   gate.beginText(permit, characters: piece.characterCount, counted: SimulatedBook.counted(piece.ttsText), ticket: ticket, now: now) != nil {
                    requests += 1
                }
            case .sendNothing(let reason, let wakeAt):
                holds.insert("\(reason)")
                #expect(wakeAt == nil)
            }
            clock.advance(by: 0.25)
        }
        #expect(requests == 0)
        #expect(holds == ["downloadsPaused"])
        // Playback's own permit on "b" carries the cap, and the planner refuses a job under it.
        let playbackDemand = AudioDemand(isPlaying: true, bufferedSeconds: 30)
        var action = gate.nextAction(for: "b", now: clock.now(), demand: playbackDemand, userSize: 700)
        if let permit = action.checkPermit, let token = gate.beginCheck(permit, now: clock.now()) {
            gate.finishCheck(token, result: .answered(status: 401, roundTripSeconds: 0.1), now: clock.now())
            action = gate.nextAction(for: "b", now: clock.now(), demand: playbackDemand, userSize: 700)
        }
        let caps = try #require(action.textPermit).planningCaps
        #expect(caps.maxAheadSeconds == 120 && caps.maxPieceCharacters == 300 && !caps.allowsDownloads)
        #expect(planner.nextBufferingPiece(coverage: coverage, range: 0..<sentences.count, isAudioPlaying: true, caps: caps)
            == .wait(.downloadsPaused))
    }
}

private extension GateAction {
    var textPermit: TextPermit<ConfigID>? {
        if case .sendText(let permit) = self { permit } else { nil }
    }

    var checkPermit: CheckPermit? {
        if case .runReachabilityCheck(let permit) = self { permit } else { nil }
    }
}

@Suite struct CutLinkScenarios {
    /// PLAN 12: "a link where the check passes but responses are cut ... lost characters per
    /// hour within a set figure for each scripted link". Here the link carries small pieces
    /// and cuts larger ones: an 80-character piece is 97 KB, 150 is 185 KB, 300 is 365 KB,
    /// 600 is 725 KB. Before the hold on the size ceiling (`HostLink.lowerCeiling`) such a
    /// link lost 4,000 to 6,000 counted characters every hour (cut after 110 KB: 6,163 /
    /// 6,027 / 5,993 / 6,058 in hours 1 to 4), because the size that had just failed was
    /// tried again after every three clean pieces.
    ///
    /// The set figures per hour (first hour, later hours), measured with nothing of a cut
    /// response kept (decision 81): 3,465 / 1,938 / 2,331 / 2,636 at 110 KB, 4,838 / 3,038 /
    /// 3,255 / 3,061 at 200 KB and 6,518 / 4,694 / 4,619 / 5,763 at 400 KB. Builds before
    /// it kept the received part up to its last sure sentence end and lost about half as
    /// much (1,892 / 1,565 / 533 / 508, 2,636 / 1,146 / 1,321 / 1,300 and
    /// 3,236 / 2,133 / 2,330 / 2,898): what the rule costs is money, with no on-device voice.
    ///
    /// Every figure here was counted before decision 98, each Chinese character twice (the
    /// rig's book is Chinese); the same runs count about half now, so the bounds below are
    /// about twice as loose as when they were set.
    @Test(arguments: [(110_000, 4_000, 3_000), (200_000, 5_600, 3_800), (400_000, 7_500, 6_600)])
    func aLinkThatCarriesSmallPiecesAndCutsLargerOnes(bytes: Int, firstHour: Int, laterHours: Int) async {
        let start: TimeInterval = 120
        var link = LinkScript()
        link.stallAfterBytes = { $0 >= start ? bytes : nil }
        var options = ListeningRig.Options()
        options.sentenceCount = 3400
        let rig = ListeningRig(options: options, link: link)
        await rig.run(until: start + 4 * 3600)

        var line = ""
        for hour in 0..<4 {
            let from = start + TimeInterval(hour) * 3600
            let lost = rig.lost(from: from, to: from + 3600)
            line += " hour \(hour + 1): \(rig.texts(from: from, to: from + 3600).count) requests, "
                + "\(rig.lossCount(from: from, to: from + 3600)) losses, \(lost) lost, \(Int(rig.cloudAudio(from: from, to: from + 3600))) s audio;"
            // The first hour includes finding out (a full-size piece and the first ladder).
            #expect(lost <= (hour == 0 ? firstHour : laterHours), "hour \(hour + 1): \(lost)")
            // About one loss per ten minutes, the life of a held ceiling (it was 48 to 62
            // an hour at 110 KB).
            #expect(rig.lossCount(from: from, to: from + 3600) <= 10)
            // The link does carry audio, and the listener gets it from the cloud (measured
            // 3,205 s in the first hour at 110 KB, 3,411 s and more otherwise).
            #expect(rig.cloudAudio(from: from, to: from + 3600) >= 0.85 * 3600)
        }
        #expect(rig.localVoiceSeconds <= 120)
        await rig.expectInvariants()
        report("responses cut after \(bytes / 1000) KB, 4 h", line + " on-device voice \(rig.localVoiceSeconds) s, lost in all \(rig.lostCounted), received \(rig.receivedCounted)")
    }
}

@Suite struct SeekBudgetScenarios {
    /// PLAN 12: 20 seeks "never empty the limiter" - at any spacing, not only 3 s. The
    /// second piece and the ramp of each seek count against the seek budget too. Before,
    /// seeks 5, 6 and 8 s apart at 1.0x used all 18 starts of the minute and playback
    /// requests were held for the window (169, 75 and 27 quarter-ticks).
    @Test(arguments: [(1.0, 4.0), (1.0, 5.0), (1.0, 6.0), (1.0, 8.0), (2.0, 5.0), (1.5, 12.0), (3.0, 3.0), (3.0, 5.0)])
    func twentySeeksNeverEmptyTheLimiter(speed: Double, spacing: Double) async {
        var options = ListeningRig.Options()
        options.speed = speed
        options.step = 0.05
        options.sentenceCount = 1700
        let rig = ListeningRig(options: options)
        let firstSeek: TimeInterval = 20
        for index in 0..<20 {
            rig.at(firstSeek + spacing * TimeInterval(index)) { $0.seek(to: 100 + 70 * index) }
        }
        let lastSeek = firstSeek + spacing * 19
        let lastTarget = 100 + 70 * 19
        await rig.run(until: lastSeek + spacing)
        let bought = rig.texts(from: firstSeek, to: lastSeek + spacing)
        let counted = bought.reduce(0) { $0 + $1.counted }
        // PLAN 12's figure for seeks 3 s apart holds at 3x as well (5,355 before).
        if spacing == 3 { #expect(counted <= 4000) }
        // Never empty: no playback request was held for a slot in the window.
        #expect(rig.windowRefusals.isEmpty)
        #expect(rig.leastLimiterRoom >= 1)
        #expect(rig.mostStartsInAnyMinute <= 17)
        #expect(rig.lostCounted == 0)

        // The seek the listener stays at gets its audio and playback goes on with it.
        await rig.run(until: lastSeek + 60)
        let arrival = (rig.arrivalTimes[lastTarget] ?? .infinity) - lastSeek
        #expect(arrival <= SeekBuyingDefaults.rapidSeekStartSpacingSeconds + 2.5)
        #expect(rig.mode == .cloud)
        #expect(rig.playhead > lastTarget)
        #expect(rig.windowRefusals.isEmpty)
        #expect(rig.leastLimiterRoom >= 1)
        #expect(rig.localVoiceSeconds <= 45 * 0.2 / speed)   // one sentence at most
        await rig.expectInvariants()
        report("20 seeks \(spacing) s apart, \(speed)x", "bought \(counted) counted in \(bought.count) requests; "
            + "least limiter room \(rig.leastLimiterRoom); busiest minute \(rig.mostStartsInAnyMinute); "
            + "audio for the last seek after \(arrival) s; on-device voice \(rig.localVoiceSeconds) s")
    }
}

@Suite struct HoleInFrontOfStoredAudioScenarios {
    /// PLAN 6.7 "Returning to the cloud voice": the first passed check is followed at once
    /// by the hand-off piece, and the switch is "typically 5-15 s after the internet really
    /// works". Cloud audio is stored from sentence 800 on. During 10 s without internet
    /// (Wi-Fi still shown) the listener goes back `back` sentences and the on-device voice
    /// starts; the internet returns at 170 s. Before, the scheduler waited for the stored
    /// audio and the on-device voice read the whole hole (191.5 s for 40 sentences).
    @Test(arguments: [10, 25, 40, 55])
    func theCloudVoiceReturnsFromAHoleInFrontOfStoredAudio(back: Int) async {
        var link = LinkScript()
        link.works = { !(160.0..<170.0).contains($0) }
        var options = ListeningRig.Options()
        options.sentenceCount = 3000
        let rig = ListeningRig(options: options, link: link)
        rig.at(100) { $0.seek(to: 800) }
        rig.at(161) { $0.seek(to: 800 - back) }
        await rig.run(until: 420)
        #expect(rig.localVoiceStarts.first == 164.75)
        let returned = (rig.returnsToCloud.first ?? .infinity) - 170
        #expect(returned <= 15, "cloud voice back \(returned) s after the internet")
        // The first text after the internet returned is the hand-off piece: a first piece
        // (design-2 §2.2: the return from the on-device voice gets the first request size,
        // with at most one long sentence taken along), never a later-size piece.
        let handoff = rig.texts(from: 170, to: 420).first
        #expect((handoff?.characters ?? .max) <= FirstRequestSize.defaultCharacters + RequestSize.longestSentenceCharacters)
        #expect((handoff?.time ?? .infinity) <= 176)       // right after the first check that passed
        // And the hole is filled once: nothing in it is bought twice.
        #expect(rig.mode == .cloud)
        #expect(rig.localVoiceSeconds <= 25)
        await rig.expectInvariants()
        report("hole of \(back) sentences in front of stored audio", "cloud voice back \(returned) s after the internet; "
            + "on-device voice \(rig.localVoiceSeconds) s; \(rig.summary(from: 170, to: 420))")
    }
}

@Suite struct SlowCheckScenarios {
    /// A link that works perfectly and whose keyless check takes 0.6 s (cellular, VPN, a
    /// distant region). PLAN 6.7 rule 2's slow-check warning must not keep it at the bottom
    /// of the size ladder: before, the hour took 300 requests instead of 38 and 55,194
    /// counted characters instead of 44,544 for the same audio, with the limiter emptied.
    @Test func anHourOnAWorkingLinkWithSlowChecksCostsWhatAFastOneCosts() async {
        func hour(roundTrip: TimeInterval) async -> ListeningRig {
            var options = ListeningRig.Options()
            options.checkRoundTrip = roundTrip
            let rig = ListeningRig(options: options)
            await rig.run(until: 3600)
            return rig
        }
        let fast = await hour(roundTrip: 0.1)
        let slow = await hour(roundTrip: 0.6)
        #expect(slow.texts.count <= fast.texts.count + 6)
        #expect(Double(slow.boughtCounted) <= Double(fast.boughtCounted) * 1.02)
        #expect(slow.cloudAudioSeconds >= fast.cloudAudioSeconds - 150)
        // After the ladder was climbed once every permit is the user's size again.
        let late = slow.texts(from: 900, to: 3600)
        #expect(!late.isEmpty && late.allSatisfy { $0.maxCharacters == 700 })
        #expect(slow.state == .healthy)
        #expect(slow.leastLimiterRoom >= 8)
        #expect(slow.lostCounted == 0 && slow.localVoiceSeconds == 0)
        await slow.expectInvariants()
        report("an hour on a working link, check round trip 0.1 s / 0.6 s",
               "fast: \(fast.summary), bought \(fast.boughtCounted); slow: \(slow.summary), bought \(slow.boughtCounted)")
    }
}

@Suite struct HandedOnRangeScenarios {
    /// Decision 81: a 200 whose transfer ended clean and whose body is not audio is the
    /// provider's error, handled as a piece error: asked once more, then the range goes to
    /// the next config or the on-device voice. One sentence of the book always comes back
    /// so. Each answer is billed and bought nothing; the link is never in doubt.
    @Test func aPieceThatComesBackAsNoAudioIsRetriedOnceAndThenHandedOn() async {
        var link = LinkScript()
        link.invalidSentences = [300]
        let rig = ListeningRig(link: link)
        await rig.run(until: 2 * 3600)

        let lost = rig.losses
        #expect(lost.count == 2)
        #expect(lost.allSatisfy { $0.counted <= 1_500 })     // one piece each, billed in full
        #expect(rig.rejectedRequests == 2)
        #expect(rig.excluded.count == 1)
        #expect(rig.excluded.first?.contains(300) == true)
        // Playback went on: the on-device voice spoke the excluded range and nothing else,
        // and the cloud voice took over again behind it.
        let handedOn = rig.excluded.first.map { $0.reduce(0.0) { $0 + Double(rig.sentences[$1].characterCount) * 0.2 } } ?? 0
        #expect(rig.localVoiceSeconds > 0 && rig.localVoiceSeconds <= handedOn + 1)
        #expect(rig.returnsToCloud.count == 1)
        #expect(rig.mode == .cloud)
        #expect(rig.playhead > 1000)
        #expect(rig.underruns.isEmpty)
        // The link was never in doubt: the transfer ended clean.
        #expect(rig.state == .healthy)
        await rig.expectInvariants()
        report("one sentence always answered with no audio, 2 h", "\(rig.summary); excluded \(rig.excluded)")
    }

    /// PLAN 6.7 "piece error: 400 / 415 for one piece. Re-sanitize and retry once; then mark
    /// that range for the next config so the queue is never blocked."
    @Test func aPieceThatIsRejectedIsRetriedOnceAndThenHandedOn() async {
        var link = LinkScript()
        link.rejectedSentences = [300]
        let rig = ListeningRig(link: link)
        await rig.run(until: 2 * 3600)

        let excluded = rig.excluded.first ?? 0..<0
        #expect(rig.excluded.count == 1)
        #expect(excluded.contains(300))
        // Two requests held that sentence: the first and the re-sanitized one.
        #expect(rig.rejectedRequests == 2)
        // A rejected request costs no characters.
        #expect(rig.lostCounted == 0)
        let handedOn = excluded.reduce(0.0) { $0 + Double(rig.sentences[$1].characterCount) * 0.2 }
        #expect(rig.localVoiceSeconds > 0 && rig.localVoiceSeconds <= handedOn + 1)
        #expect(rig.mode == .cloud)
        #expect(rig.playhead > 1000)
        #expect(rig.underruns.isEmpty)
        #expect(rig.state == .healthy)
        await rig.expectInvariants()
        report("one sentence always rejected, 2 h", "\(rig.summary); excluded \(rig.excluded)")
    }
}
